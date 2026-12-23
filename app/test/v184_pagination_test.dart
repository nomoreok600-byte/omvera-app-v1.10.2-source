import 'package:flutter_test/flutter_test.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/sources/manga_source.dart';

class _FakeSource implements SourceClient {
  _FakeSource(this._key,
      {required this.adult,
      this.latestPages = const {},
      this.genrePages = const {},
      this.failLatestPages = const {},
      this.failGenrePages = const {}});
  final String _key;
  final bool adult;
  final Map<int, List<ListItem>> latestPages;
  final Map<int, List<ListItem>> genrePages;
  final Set<int> failLatestPages;
  final Set<int> failGenrePages;
  final List<int> latestCalls = [];
  final List<int> genreCalls = [];
  final Map<int, int> _latestAttempts = {};
  final Map<int, int> _genreAttempts = {};
  @override
  String get key => _key;
  @override
  String get origin => 'https://fake-$_key.invalid';
  @override
  bool get isAdult => adult;
  @override
  String get defaultType => adult ? 'Gallery' : 'Manga';
  @override
  Future<List<ListItem>> latest({int page = 1}) async {
    latestCalls.add(page);
    final attempt = (_latestAttempts[page] ?? 0) + 1;
    _latestAttempts[page] = attempt;
    if (failLatestPages.contains(page) && attempt == 1) {
      throw StateError('temporary latest failure');
    }
    return latestPages[page] ?? const [];
  }

  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async {
    genreCalls.add(page);
    final attempt = (_genreAttempts[page] ?? 0) + 1;
    _genreAttempts[page] = attempt;
    if (failGenrePages.contains(page) && attempt == 1) {
      throw StateError('temporary genre failure');
    }
    return genrePages[page] ?? const [];
  }

  @override
  Future<List<ListItem>> popular() async => const [];
  @override
  Future<List<ListItem>> completed({int page = 1}) async => const [];
  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async => const [];
  @override
  Future<List<Genre>> genreList() async => [
        Genre(
            id: '$_key--action',
            name: 'Action',
            slug: 'action',
            partition: adult ? 'adult' : 'safe',
            isAdult: adult)
      ];
  List<SourceFilter> getFilterList() => const [];
  @override
  Future<MangaDetail> detail(String detailUrl) async => MangaDetail(
      manga: makeManga(source: key, sourceUrl: detailUrl, title: 'One'),
      genres: const [],
      chapters: const [],
      author: '',
      synopsis: '',
      ratingCount: 0);
  @override
  Future<List<String>> chapterPages(String chapterUrl, String mangaUrl) async =>
      const [];
}

List<ListItem> _items(String source, int page, int count) => [
      for (var i = 0; i < count; i++)
        ListItem(
            url: 'https://fake-$source.invalid/title/$source-$page-$i',
            title: '$source $page $i')
    ];

void main() {
  late Duration savedBackoff;
  setUp(() {
    savedBackoff = catalogBrowseRetryBackoff;
    catalogBrowseRetryBackoff = Duration.zero;
  });
  tearDown(() => catalogBrowseRetryBackoff = savedBackoff);

  test('adult latest fills from short source pages and continues fresh',
      () async {
    final a = _FakeSource('adult-a', adult: true, latestPages: {
      1: _items('adult-a', 1, 3),
      2: _items('adult-a', 2, 3),
      3: _items('adult-a', 3, 3),
    });
    final b = _FakeSource('adult-b', adult: true, latestPages: {
      1: _items('adult-b', 1, 2),
      2: _items('adult-b', 2, 2),
      3: _items('adult-b', 3, 2),
    });
    final catalog = CatalogService(adultSources: [a, b]);
    final p0 = await catalog.browsePage(
        page: 0,
        limit: 12,
        adult: true,
        adultOnly: true,
        cursorScope: 'home-adult');
    final p1 = await catalog.browsePage(
        page: 1,
        limit: 12,
        adult: true,
        adultOnly: true,
        cursorScope: 'home-adult');
    expect(p0.items, hasLength(12));
    expect(p0.hasMore, isTrue);
    expect(p1.items, hasLength(3));
    expect(p1.hasMore, isFalse);
    expect(
        p0.items
            .map((m) => m.id)
            .toSet()
            .intersection(p1.items.map((m) => m.id).toSet()),
        isEmpty);
  });

  test('safe latest uses the same fill-up guarantees', () async {
    final a = _FakeSource('safe-a', adult: false, failLatestPages: {
      1
    }, latestPages: {
      1: _items('safe-a', 1, 4),
      2: _items('safe-a', 2, 4),
    });
    final catalog = CatalogService(safeSources: [a]);
    final p0 = await catalog.browsePage(
        page: 0,
        limit: 6,
        adult: false,
        adultOnly: false,
        cursorScope: 'home-safe');
    expect(p0.items, hasLength(6));
    expect(p0.hasMore, isTrue);
  });

  test('adult genre duplicate-heavy pages advance without repeats', () async {
    final repeated = _items('adult-a', 1, 6);
    final a = _FakeSource('adult-a', adult: true, genrePages: {
      1: repeated,
      2: repeated,
      3: _items('adult-a', 3, 6),
      4: _items('adult-a', 4, 6),
    });
    final catalog = CatalogService(adultSources: [a]);
    final p0 = await catalog.browsePage(
        page: 0,
        limit: 10,
        genre: 'action',
        adult: true,
        adultOnly: true,
        cursorScope: 'browse-adult-action');
    final p1 = await catalog.browsePage(
        page: 1,
        limit: 10,
        genre: 'action',
        adult: true,
        adultOnly: true,
        cursorScope: 'browse-adult-action');
    expect(p0.items, hasLength(10));
    expect(p0.items.map((m) => m.id).toSet(), hasLength(10));
    expect(p1.items, hasLength(8));
    expect(p1.hasMore, isFalse);
    expect(
        p0.items
            .map((m) => m.id)
            .toSet()
            .intersection(p1.items.map((m) => m.id).toSet()),
        isEmpty);
  });

  test('a source repeating the same page forever reaches a real end', () async {
    final repeated = _items('adult-a', 1, 4);
    final a = _FakeSource('adult-a',
        adult: true, genrePages: {for (var p = 1; p <= 20; p++) p: repeated});
    final catalog = CatalogService(adultSources: [a]);
    final r = await catalog.browsePage(
        page: 0,
        limit: 12,
        genre: 'action',
        adult: true,
        adultOnly: true,
        cursorScope: 'repeat-end');
    expect(r.items, hasLength(4));
    expect(r.hasMore, isFalse);
    expect(a.genreCalls.length, lessThanOrEqualTo(4));
  });

  test('one exhausted and one flaky source do not stop healthy source',
      () async {
    final exhausted = _FakeSource('adult-a', adult: true, genrePages: {
      1: _items('adult-a', 1, 2),
    });
    final flaky = _FakeSource('adult-b', adult: true, failGenrePages: {
      1
    }, genrePages: {
      1: _items('adult-b', 1, 4),
      2: _items('adult-b', 2, 4),
    });
    final healthy = _FakeSource('adult-c', adult: true, genrePages: {
      1: _items('adult-c', 1, 4),
      2: _items('adult-c', 2, 4),
      3: _items('adult-c', 3, 4),
    });
    final catalog = CatalogService(adultSources: [exhausted, flaky, healthy]);
    final r = await catalog.browsePage(
        page: 0,
        limit: 12,
        genre: 'action',
        adult: true,
        adultOnly: true,
        cursorScope: 'mixed-health');
    expect(r.items, hasLength(12));
    expect(r.hasMore, isTrue);
  });

  test('cursor scopes isolate browse from similar-series page zero', () async {
    final a = _FakeSource('adult-a', adult: true, genrePages: {
      1: _items('adult-a', 1, 6),
      2: _items('adult-a', 2, 6),
      3: _items('adult-a', 3, 6),
    });
    final catalog = CatalogService(adultSources: [a]);
    final browse0 = await catalog.browsePage(
        page: 0,
        limit: 6,
        genre: 'action',
        adult: true,
        adultOnly: true,
        cursorScope: 'browse-session');
    final similar = await catalog.browsePage(
        page: 0,
        limit: 6,
        genre: 'action',
        adult: true,
        adultOnly: true,
        cursorScope: 'similar-detail');
    final browse1 = await catalog.browsePage(
        page: 1,
        limit: 6,
        genre: 'action',
        adult: true,
        adultOnly: true,
        cursorScope: 'browse-session');
    expect(similar.items.map((m) => m.id), browse0.items.map((m) => m.id));
    expect(
        browse0.items
            .map((m) => m.id)
            .toSet()
            .intersection(browse1.items.map((m) => m.id).toSet()),
        isEmpty);
  });
}
