// v1.5.0 — QA-gate catalog changes (applied by the QA agent, not the
// fix agents, who were forbidden from editing catalog.dart).
//
// 1. Buddy branch in `adultDetailUrlFor` (Agent C's report): a Buddy
//    history/library entry has no sourceUrl (HistoryEntry carries no
//    source_url; pushHistory/addToLibrary never send one) and the
//    source's title search for the full long title returns HTTP 500,
//    so the entry could never resolve. The slug carries the detail
//    path segment, so the URL is rebuilt as
//    `https://manhwabuddy.com/manhwa/<slug>` — /manhwa/ covers this
//    title and the large majority of Buddy titles; the title search
//    remains the fallback if the rebuilt URL 404s.
// 2. Type carry in `_merge` (Agent B's report, option (a)): Browse
//    filters LISTING items, whose `type` was always the source
//    `defaultType`, so the new Manhwa (safe) and Manga/Manhua (adult)
//    Type options could never match anything. Listing cards carry
//    per-card genres (Katana via parseListItems, Buddy via its genre
//    block) and those genres include the type label itself, so _merge
//    now derives the type from the card genres when one names a Type
//    option, falling back to defaultType otherwise.
//
// Run with: flutter test test/v150_catalog_changes_test.dart
import 'package:flutter_test/flutter_test.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/browse.dart';
import 'package:xcomix/sources/common.dart';

/// Fake source with configurable listing items (per-card genres).
class _ListingSource implements SourceClient {
  final String _key;
  final bool _adult;
  final String _defaultType;
  final List<ListItem> items;

  _ListingSource(
    this._key, {
    required bool adult,
    required String defaultType,
    required this.items,
  })  : _adult = adult,
        _defaultType = defaultType;

  @override
  String get key => _key;
  @override
  String get origin => 'https://listing-fake-$_key.invalid';
  @override
  bool get isAdult => _adult;
  @override
  String get defaultType => _defaultType;

  @override
  Future<List<ListItem>> latest({int page = 1}) async => items;
  @override
  Future<List<ListItem>> popular() async => items;
  @override
  Future<List<ListItem>> completed({int page = 1}) async => [];
  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async => items;
  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async =>
      items;
  @override
  Future<List<Genre>> genreList() async => [];
  @override
  Future<MangaDetail> detail(String detailUrl) async => MangaDetail(
        manga: makeManga(source: key, sourceUrl: detailUrl, title: 'One'),
        genres: [],
        chapters: [],
        author: '',
        synopsis: '',
        ratingCount: 0,
      );
  @override
  Future<List<String>> chapterPages(String chapterUrl, String mangaUrl) async =>
      ['$origin/pages/1.jpg'];
}

/// A stored Buddy history entry: no source, no sourceUrl — exactly
/// what the server history row produces (see Agent C's root cause).
Manga _buddyHistoryEntry({String slug = 'harem-king', String id = 'buddy--harem-king'}) =>
    Manga(
      id: id,
      slug: slug,
      title: 'Harem King: The Ultimate Harem King\'s Rebirth and Conquest '
          'of the Fantasy World (Long Stored Title)',
      coverUrl: '',
      status: 'Ongoing',
      type: 'Manhwa',
      isAdult: true,
    );

void main() {
  group('adultDetailUrlFor — Buddy branch (item 5 follow-up)', () {
    test('Buddy history entry with slug harem-king resolves to the Buddy detail URL',
        () {
      expect(
        CatalogService.adultDetailUrlFor(_buddyHistoryEntry()),
        'https://manhwabuddy.com/manhwa/harem-king',
      );
    });

    test('Buddy entry with empty slug resolves from the id suffix', () {
      expect(
        CatalogService.adultDetailUrlFor(
          _buddyHistoryEntry(slug: '', id: 'buddy--harem-king'),
        ),
        'https://manhwabuddy.com/manhwa/harem-king',
      );
    });

    test('Buddy entry with an explicit source field resolves the same way',
        () {
      final entry = _buddyHistoryEntry();
      final withSource = Manga(
        id: entry.id,
        slug: entry.slug,
        title: entry.title,
        coverUrl: '',
        status: 'Ongoing',
        type: 'Manhwa',
        isAdult: true,
        source: 'buddy',
      );
      expect(
        CatalogService.adultDetailUrlFor(withSource),
        'https://manhwabuddy.com/manhwa/harem-king',
      );
    });

    test('safe sources still return null (no rebuild for title-searchable titles)',
        () {
      final safe = Manga(
        id: 'katana--one-piece',
        slug: 'one-piece',
        title: 'One Piece',
        coverUrl: '',
        status: 'Ongoing',
        type: 'Manga',
        isAdult: false,
      );
      expect(CatalogService.adultDetailUrlFor(safe), isNull);
    });

    test('nhentai g-slug rebuild is unchanged', () {
      final gallery = Manga(
        id: 'nhentai-to--g-694949',
        slug: 'g-694949',
        title: 'Gallery',
        coverUrl: '',
        status: 'Ongoing',
        type: 'Gallery',
        isAdult: true,
      );
      expect(
        CatalogService.adultDetailUrlFor(gallery),
        'https://nhentai.to/g/694949/',
      );
    });
  });

  group('_merge type carry from card genres (item 6 follow-up)', () {
    test('safe: Katana card genres Manhwa / Manhua override defaultType Manga',
        () async {
      final catalog = CatalogService(
        safeSources: [
          _ListingSource(
            'katana',
            adult: false,
            defaultType: 'Manga',
            items: [
              const ListItem(
                url: 'https://listing-fake-katana.invalid/manga/regressed-mercenary',
                title: 'The Regressed Mercenary',
                genres: ['Manhwa', 'Action', 'Webtoon'],
              ),
              const ListItem(
                url: 'https://listing-fake-katana.invalid/manga/one-piece',
                title: 'One Piece',
                genres: ['Action', 'Adventure'],
              ),
              const ListItem(
                url: 'https://listing-fake-katana.invalid/manga/solo-leveling',
                title: 'Solo Leveling',
                genres: [],
              ),
              const ListItem(
                url: 'https://listing-fake-katana.invalid/manga/case-test',
                title: 'Case Test',
                genres: ['MANHUA', 'Romance'],
              ),
              const ListItem(
                url: 'https://listing-fake-katana.invalid/manga/webtoon-only',
                title: 'Webtoon Only',
                genres: ['Webtoon', 'Action'],
              ),
            ],
          ),
        ],
      );
      final res = await catalog.recent(adult: false);
      final byTitle = {for (final m in res.items) m.title: m};
      expect(byTitle['The Regressed Mercenary']!.type, 'Manhwa');
      expect(byTitle['One Piece']!.type, 'Manga');
      expect(byTitle['Solo Leveling']!.type, 'Manga');
      // Case-insensitive match on the genre label.
      expect(byTitle['Case Test']!.type, 'Manhua');
      // 'Webtoon' is a format label, not a Type option: default stands.
      expect(byTitle['Webtoon Only']!.type, 'Manga');
    });

    test('safe: the carried type actually matches the Manhwa Type filter',
        () async {
      final catalog = CatalogService(
        safeSources: [
          _ListingSource(
            'katana',
            adult: false,
            defaultType: 'Manga',
            items: [
              const ListItem(
                url: 'https://listing-fake-katana.invalid/manga/regressed-mercenary',
                title: 'The Regressed Mercenary',
                genres: ['Manhwa', 'Action'],
              ),
              const ListItem(
                url: 'https://listing-fake-katana.invalid/manga/one-piece',
                title: 'One Piece',
                genres: ['Action'],
              ),
            ],
          ),
        ],
      );
      final res = await catalog.recent(adult: false);
      final manhwa = res.items.firstWhere((m) => m.title == 'The Regressed Mercenary');
      final manga = res.items.firstWhere((m) => m.title == 'One Piece');
      expect(browseFilterMatches(manhwa, type: 'Manhwa'), isTrue);
      expect(browseFilterMatches(manhwa, type: 'Manga'), isFalse);
      expect(browseFilterMatches(manga, type: 'Manga'), isTrue);
      expect(browseFilterMatches(manga, type: 'Manhwa'), isFalse);
    });

    test('adult: Buddy card genres Manga / Manhua override defaultType Manhwa',
        () async {
      final catalog = CatalogService(
        adultSources: [
          _ListingSource(
            'buddy',
            adult: true,
            defaultType: 'Manhwa',
            items: [
              const ListItem(
                url: 'https://listing-fake-buddy.invalid/manga/some-title',
                title: 'Some Manga Title',
                genres: ['Manga', 'Romance'],
              ),
              const ListItem(
                url: 'https://listing-fake-buddy.invalid/manhua/other-title',
                title: 'Other Manhua Title',
                genres: ['Manhua', 'Action'],
              ),
              const ListItem(
                url: 'https://listing-fake-buddy.invalid/manhwa/plain-title',
                title: 'Plain Manhwa Title',
                genres: ['Action'],
              ),
            ],
          ),
        ],
      );
      final res = await catalog.recent(adult: true);
      final byTitle = {for (final m in res.items) m.title: m};
      expect(byTitle['Some Manga Title']!.type, 'Manga');
      expect(byTitle['Other Manhua Title']!.type, 'Manhua');
      expect(byTitle['Plain Manhwa Title']!.type, 'Manhwa');
      expect(
        browseFilterMatches(byTitle['Some Manga Title']!, type: 'Manga'),
        isTrue,
      );
      expect(
        browseFilterMatches(byTitle['Other Manhua Title']!, type: 'Manhua'),
        isTrue,
      );
      expect(
        browseFilterMatches(byTitle['Plain Manhwa Title']!, type: 'Manhwa'),
        isTrue,
      );
    });
  });
}
