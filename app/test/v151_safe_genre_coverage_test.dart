// v1.5.1 — SAFE-MODE genre-filter coverage verification (Agent C).
//
// The adult genre filter was reported to return only ONE site's titles
// and only a FEW, and the coordinator measured the same shape live
// (2026-11-11): for 'anal', HentaiFox and nhentai each serve ~24/page
// while HentaiDB 403s and Buddy 404s (no such genre); for 'harem',
// Buddy has 726 results and HentaiFox 4875. The adult flow and the
// safe flow share the same union logic — CatalogService.browsePage()
// + _merge + browse.dart _fetchPage — so this file verifies whether
// SAFE mode is broken in the SAME way, with fake SAFE sources
// (hermetic: no network, no real sources).
//
// LANDED CONTRACT (Agent A, lib/catalog.dart — read 2026-11-11):
// - browsePage() returns (items, total, hasMore); browse() keeps its
//   legacy 2-field record and delegates to browsePage(). Tests here
//   use browsePage() for every hasMore assertion.
// - Per-source slugs travel on Genre.slugsBySource (models.dart),
//   passed as browsePage(genreObj:) or resolved from the cached
//   genres() lists; a source with no slug for the genre is skipped,
//   an unresolvable genre falls back to the verbatim slug.
// - Fill-up fetches successive source pages until the merged page is
//   full (48) or every source is exhausted, with per-source cursors
//   kept across pages; a failed source is retried once
//   (_guardedWithRetry, 1 s backoff) and then fail-skipped.
//
// Run with:
//   TMPDIR=~/workspace/.tmp-flutter flutter test test/v151_safe_genre_coverage_test.dart
//
// RESULTS ON THE CURRENT TREE (v1.5.1, Agent A's code as of
// 2026-11-11 ~11:39 +06 — see the per-test EXPECTED notes):
// - (a) multi-source merge: PASS — 48 items from katana + manganato.
// - (b) fill-up: PASS — 48 items, page-2 titles present.
// - (b-min) accumulation: PASS — 35 items, nothing lost across rounds.
// - (c) hasMore true / false: PASS in both directions.
// - (d) fail-skip: PASS — the failing source loses nothing.
// - exhaustion: PASS — 15 items, hasMore false, next page empty.
//
// HISTORY (why the accumulation test exists): an intermediate version
// of Agent A's fill-up loop (catalog.dart as of ~11:35 +06) reassigned
// `merged` on every round instead of accumulating, so any genre whose
// fill-up needed more than one fetch round AND whose last round came
// back short returned EMPTY — safe (a)/(b)/(d) and exhaustion all
// returned 0 items on that tree. Agent A fixed it at ~11:37 +06
// (`collected` accumulation, capped at the remaining page size).
// These tests pin the fixed behaviour: if the accumulation regresses,
// (b), (b-min) and exhaustion go red first.
//
// CONCLUSION: safe mode is NOT broken in a safe-specific way — the
// shared browsePage() path now fills, maps, retries and reports
// hasMore correctly for safe sources too. The only safe-mode risks
// left are live ones (real source page sizes / 403s), covered by the
// live spot-check in the Agent C report, not by these hermetic tests.
import 'package:flutter_test/flutter_test.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/sources/common.dart';

/// Fake SAFE source with a genre index, per-genre pages, and
/// configurable failures.
///
/// [genreEntries]: this source's genre index (returned by
/// genreList()); the catalog merges these by NAME into Genre objects
/// carrying each source's own slug in slugsBySource.
/// [slugMap]: filter slug -> this source's own slug, or null when this
/// source has no such genre. [pagesBySlug]: own slug -> its pages.
/// [failFirst]: own slug -> number of leading browseGenre calls that
/// throw before succeeding (99 = always fails).
class _FakeSafeSource implements SourceClient {
  final String _key;
  final List<Genre> genreEntries;
  final Map<String, String?> slugMap;
  final Map<String, List<List<ListItem>>> pagesBySlug;
  final Map<String, int> failFirst;

  /// Slugs exactly as the catalog passed them to browseGenre.
  final receivedSlugs = <String>[];

  /// Effective slugs actually served (after this source's own mapping).
  final effectiveSlugs = <String>[];
  int browseGenreCalls = 0;

  final Map<String, int> _remainingFailures;

  _FakeSafeSource(
    this._key, {
    this.genreEntries = const [],
    required this.slugMap,
    required this.pagesBySlug,
    this.failFirst = const {},
  }) : _remainingFailures = Map.of(failFirst);

  @override
  String get key => _key;
  @override
  String get origin => 'https://fake-safe-$_key.invalid';
  @override
  bool get isAdult => false;
  @override
  String get defaultType => 'Manga';

  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async {
    browseGenreCalls += 1;
    receivedSlugs.add(genre);
    // Resolve the effective slug: the catalog may already have mapped
    // it (Genre.slugsBySource via genreObj / cached resolution), or
    // it may have passed the filter slug verbatim (unknown genre) —
    // in that case map it here, exactly as a real source serves its
    // own taxonomy. A null mapping means "no such genre": the fetch
    // fails, which is what the catalog sees for a source it should
    // have skipped.
    String? effective;
    if (slugMap.containsKey(genre)) {
      effective = slugMap[genre];
    } else if (slugMap.values.contains(genre)) {
      effective = genre;
    } else {
      effective = genre;
    }
    if (effective == null) {
      throw StateError('no genre $genre on $key');
    }
    effectiveSlugs.add(effective);
    final remaining = _remainingFailures[effective] ?? 0;
    if (remaining > 0) {
      _remainingFailures[effective] = remaining - 1;
      throw StateError('transient failure on $key $effective p$page');
    }
    final pages = pagesBySlug[effective] ?? const [];
    if (page < 1 || page > pages.length) return const [];
    return pages[page - 1];
  }

  @override
  Future<List<ListItem>> latest({int page = 1}) async => [];
  @override
  Future<List<ListItem>> popular() async => [];
  @override
  Future<List<ListItem>> completed({int page = 1}) async => [];
  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async => [];
  @override
  Future<List<Genre>> genreList() async => genreEntries;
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

ListItem _item(String sourceKey, String slug, int page, int i) => ListItem(
      url: 'https://fake-safe-$sourceKey.invalid/title/$slug-p${page}i$i',
      title: '$sourceKey $slug p${page}i$i',
    );

List<ListItem> _page(String sourceKey, String slug, int page, int count) =>
    List.generate(count, (i) => _item(sourceKey, slug, page, i + 1));

Genre _romanceEntry(String sourceKey) => Genre(
      id: '$sourceKey--romance',
      name: 'Romance',
      slug: 'romance',
      partition: 'safe',
      isAdult: false,
    );

/// Three fake safe sources for 'romance': katana 10/20/20 (50 total),
/// manganato 5/20/20 (45 total), manhuahot always failing. 95 titles
/// exist; a correct page 0 (limit 48) is full.
CatalogService _romanceCatalog() => CatalogService(
      safeSources: [
        _FakeSafeSource(
          'katana',
          genreEntries: [_romanceEntry('katana')],
          slugMap: {'romance': 'romance'},
          pagesBySlug: {
            'romance': [
              _page('katana', 'romance', 1, 10),
              _page('katana', 'romance', 2, 20),
              _page('katana', 'romance', 3, 20),
            ],
          },
        ),
        _FakeSafeSource(
          'manganato',
          genreEntries: [_romanceEntry('manganato')],
          slugMap: {'romance': 'romance'},
          pagesBySlug: {
            'romance': [
              _page('manganato', 'romance', 1, 5),
              _page('manganato', 'romance', 2, 20),
              _page('manganato', 'romance', 3, 20),
            ],
          },
        ),
        _FakeSafeSource(
          'manhuahot',
          genreEntries: [_romanceEntry('manhuahot')],
          slugMap: {'romance': 'romance'},
          pagesBySlug: const {},
          failFirst: {'romance': 99},
        ),
      ],
    );

void main() {
  group('safe genre filter — multi-source coverage (v1.5.1)', () {
    test(
        '(a) a safe genre filter returns titles from MULTIPLE safe sources',
        () async {
      // Single-round setup (24 + 24 first pages) so the merge is
      // isolated from fill-up: the union itself must span sources.
      // EXPECTED ON CURRENT TREE: PASS.
      final catalog = CatalogService(
        safeSources: [
          _FakeSafeSource(
            'katana',
            genreEntries: [_romanceEntry('katana')],
            slugMap: {'romance': 'romance'},
            pagesBySlug: {
              'romance': [_page('katana', 'romance', 1, 24)],
            },
          ),
          _FakeSafeSource(
            'manganato',
            genreEntries: [_romanceEntry('manganato')],
            slugMap: {'romance': 'romance'},
            pagesBySlug: {
              'romance': [_page('manganato', 'romance', 1, 24)],
            },
          ),
          _FakeSafeSource(
            'manhuahot',
            genreEntries: [_romanceEntry('manhuahot')],
            slugMap: {'romance': 'romance'},
            pagesBySlug: const {},
            failFirst: {'romance': 99},
          ),
        ],
      );
      final res =
          await catalog.browsePage(genre: 'romance', adult: false);
      final sources = res.items.map((m) => m.source).toSet();
      expect(sources, containsAll(['katana', 'manganato']));
      expect(res.items.length, 48);
    });

    test(
        '(b) a short first page is filled from subsequent source pages until full',
        () async {
      // First pages are short (10 + 5) but 95 titles exist across
      // source pages 1-3. EXPECTED ON CURRENT TREE: PASS (48 items,
      // page-2 titles present). On the intermediate buggy tree this
      // returned 0 items — see the file header.
      final catalog = _romanceCatalog();
      final res = await catalog.browsePage(
          genre: 'romance', adult: false, limit: 48);
      expect(res.items.length, 48);
      expect(
        res.items.map((m) => m.source).toSet(),
        containsAll(['katana', 'manganato']),
      );
      expect(res.items.any((m) => m.title.contains('p2i')), isTrue,
          reason: 'fill-up must cross into source page 2s');
      expect(res.hasMore, isTrue);
    });

    test('(b-min) fill-up rounds accumulate: earlier rounds are not lost',
        () async {
      // Minimal repro of the intermediate fill-up bug: ONE source,
      // three short pages (10 + 20 + 5 = 35 < 48). The merged page
      // must be all 35 — never just the last round's 5, and never 0.
      // EXPECTED ON CURRENT TREE: PASS. On the intermediate buggy
      // tree this returned 0 items.
      final catalog = CatalogService(
        safeSources: [
          _FakeSafeSource(
            'katana',
            genreEntries: [_romanceEntry('katana')],
            slugMap: {'romance': 'romance'},
            pagesBySlug: {
              'romance': [
                _page('katana', 'romance', 1, 10),
                _page('katana', 'romance', 2, 20),
                _page('katana', 'romance', 3, 5),
              ],
            },
          ),
        ],
      );
      final res = await catalog.browsePage(
          genre: 'romance', adult: false, limit: 48);
      expect(res.items.length, 35);
      expect(res.items.any((m) => m.title.contains('p1i')), isTrue,
          reason: 'page-1 items must survive later fill-up rounds');
      expect(res.items.any((m) => m.title.contains('p2i')), isTrue);
      expect(res.items.any((m) => m.title.contains('p3i')), isTrue);
      expect(res.hasMore, isFalse);
    });

    test('(c) hasMore is true when any source has more pages', () async {
      // Far more titles than one page (katana 100, manganato 90
      // across 6 pages each), so more pages exist under any fill-up
      // design: a full page 0 still leaves titles unfetched.
      // EXPECTED ON CURRENT TREE: PASS.
      final catalog = CatalogService(
        safeSources: [
          _FakeSafeSource(
            'katana',
            genreEntries: [_romanceEntry('katana')],
            slugMap: {'romance': 'romance'},
            pagesBySlug: {
              'romance': [
                _page('katana', 'romance', 1, 10),
                _page('katana', 'romance', 2, 20),
                _page('katana', 'romance', 3, 20),
                _page('katana', 'romance', 4, 20),
                _page('katana', 'romance', 5, 20),
                _page('katana', 'romance', 6, 10),
              ],
            },
          ),
          _FakeSafeSource(
            'manganato',
            genreEntries: [_romanceEntry('manganato')],
            slugMap: {'romance': 'romance'},
            pagesBySlug: {
              'romance': [
                _page('manganato', 'romance', 1, 5),
                _page('manganato', 'romance', 2, 20),
                _page('manganato', 'romance', 3, 20),
                _page('manganato', 'romance', 4, 20),
                _page('manganato', 'romance', 5, 20),
                _page('manganato', 'romance', 6, 5),
              ],
            },
          ),
        ],
      );
      final res = await catalog.browsePage(
          genre: 'romance', adult: false, limit: 48);
      expect(res.items, isNotEmpty);
      expect(res.hasMore, isTrue,
          reason: 'sources hold 190 titles; page 0 cannot be the last');
    });

    test('(c2) hasMore is false when every source is exhausted',
        () async {
      // 15 titles exist in total — the page is short AND finished.
      // EXPECTED ON CURRENT TREE: PASS.
      final catalog = CatalogService(
        safeSources: [
          _FakeSafeSource(
            'katana',
            genreEntries: [_romanceEntry('katana')],
            slugMap: {'romance': 'romance'},
            pagesBySlug: {
              'romance': [_page('katana', 'romance', 1, 10)],
            },
          ),
          _FakeSafeSource(
            'manganato',
            genreEntries: [_romanceEntry('manganato')],
            slugMap: {'romance': 'romance'},
            pagesBySlug: {
              'romance': [_page('manganato', 'romance', 1, 5)],
            },
          ),
        ],
      );
      final res = await catalog.browsePage(
          genre: 'romance', adult: false, limit: 48);
      expect(res.items.length, 15);
      expect(res.hasMore, isFalse);
    });

    test('(d) one failing source does not discard the others\' items',
        () async {
      // EXPECTED ON CURRENT TREE: PASS — _guardedWithRetry fails
      // manhuahot (twice: try + retry) and the other two sources'
      // titles are still returned.
      final catalog = _romanceCatalog();
      final res = await catalog.browsePage(
          genre: 'romance', adult: false, limit: 48);
      expect(res.items.map((m) => m.source).toSet(),
          containsAll(['katana', 'manganato']));
      expect(res.items.map((m) => m.source), isNot(contains('manhuahot')));
    });

    test('exhaustion: a short page is returned whole when nothing is left',
        () async {
      // 15 titles exist in total across two short first pages; the
      // next catalog page is empty. EXPECTED ON CURRENT TREE: PASS.
      // On the intermediate buggy tree this returned 0 items.
      final catalog = CatalogService(
        safeSources: [
          _FakeSafeSource(
            'katana',
            genreEntries: [_romanceEntry('katana')],
            slugMap: {'romance': 'romance'},
            pagesBySlug: {
              'romance': [_page('katana', 'romance', 1, 10)],
            },
          ),
          _FakeSafeSource(
            'manganato',
            genreEntries: [_romanceEntry('manganato')],
            slugMap: {'romance': 'romance'},
            pagesBySlug: {
              'romance': [_page('manganato', 'romance', 1, 5)],
            },
          ),
        ],
      );
      final res = await catalog.browsePage(
          genre: 'romance', adult: false, limit: 48);
      expect(res.items.length, 15);
      expect(res.hasMore, isFalse);
      final next = await catalog.browsePage(
          genre: 'romance', adult: false, page: 1, limit: 48);
      expect(next.items, isEmpty);
      expect(next.hasMore, isFalse);
    });
  });
}
