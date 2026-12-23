// v1.5.1 — genre-coverage integration regression tests (Agent C).
//
// Covers the adult genre-filter coverage fix at the CatalogService
// level, with fake ADULT sources (hermetic: no network, no real
// sources). The same tests with safe fakes live in
// test/v151_safe_genre_coverage_test.dart — the two flows share
// catalog.browsePage() + _merge, so a fix (or regression) in one
// shows in the other. Agent A's own file
// test/v151_catalog_coverage_test.dart covers the same contract with
// its own fixtures (plus live measurements); this file is the
// independent second opinion with different fixtures and the
// safe/adult twin structure.
//
// LANDED CONTRACT (Agent A, lib/catalog.dart — read 2026-11-11):
// - browsePage() returns (items, total, hasMore); browse() keeps its
//   legacy 2-field record and delegates to browsePage(). Tests here
//   use browsePage() for every hasMore assertion, plus one test
//   locking that browse() returns the same items.
// - Per-source slugs travel on Genre.slugsBySource (models.dart):
//   browsePage(genreObj:) is authoritative (the production path —
//   browse.dart holds the Genre from genres()); without genreObj the
//   catalog resolves from the cached genres() lists; a source with no
//   slug for the genre is skipped, never sent a 404 slug; an
//   unresolvable genre falls back to the verbatim slug for all.
// - browsePage() fills a short merged page from successive source
//   pages until full (48) or exhausted, keeping per-source cursors
//   across pages; a failed source is retried once
//   (_guardedWithRetry, 1 s backoff) and then fail-skipped.
// - hasMore is true while ANY source still has unfetched pages —
//   buffered leftovers, a not-yet-exhausted source, or a source that
//   failed this call — never merely `items.length >= limit`.
//
// Run with:
//   TMPDIR=~/workspace/.tmp-flutter flutter test test/v151_genre_coverage_integration_test.dart
//
// RESULTS ON THE CURRENT TREE (v1.5.1, Agent A's code as of
// 2026-11-11 ~11:39 +06): all tests in this file PASS. The history
// matters for the gate: an intermediate version of Agent A's fill-up
// loop (catalog.dart as of ~11:35 +06) reassigned `merged` on every
// round instead of accumulating, so any genre whose fill-up needed
// more than one fetch round AND whose last round came back short
// returned EMPTY — (e2) and (f) returned 0 items on that tree, and
// (d) only passed by luck (its fill-up hit the 48 limit mid-round).
// Agent A fixed it at ~11:37 +06 (`collected` accumulation, capped
// at the remaining page size). Tests (d), (e2) and (f) pin the fixed
// behaviour; if the accumulation regresses, they go red first.
import 'package:flutter_test/flutter_test.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/sources/common.dart';

/// Fake ADULT source with a genre index, per-genre pages, and
/// configurable failures.
///
/// [genreEntries]: this source's genre index (returned by
/// genreList()); the catalog merges these by NAME into Genre objects
/// carrying each source's own slug in slugsBySource.
/// [slugMap]: filter slug -> this source's own slug, or null when this
/// source has no such genre (Buddy: 'anal' -> null).
/// [pagesBySlug]: own slug -> its pages.
/// [failFirst]: own slug -> number of leading browseGenre calls that
/// throw before succeeding (99 = always fails).
class _FakeAdultSource implements SourceClient {
  final String _key;
  final List<Genre> genreEntries;
  final Map<String, String?> slugMap;
  final Map<String, List<List<ListItem>>> pagesBySlug;
  final Map<String, int> failFirst;

  /// Slugs exactly as the catalog passed them to browseGenre, in call order.
  final receivedSlugs = <String>[];

  /// Effective slugs actually served (after this source's own mapping).
  final effectiveSlugs = <String>[];

  /// browseGenre call count, keyed by 'effectiveSlug/page'.
  final callsBySlugPage = <String, int>{};
  int browseGenreCalls = 0;

  final Map<String, int> _remainingFailures;

  _FakeAdultSource(
    this._key, {
    this.genreEntries = const [],
    required this.slugMap,
    required this.pagesBySlug,
    this.failFirst = const {},
  }) : _remainingFailures = Map.of(failFirst);

  @override
  String get key => _key;
  @override
  String get origin => 'https://fake-adult-$_key.invalid';
  @override
  bool get isAdult => true;
  @override
  String get defaultType => 'Gallery';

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
    callsBySlugPage.update('$effective/p$page', (n) => n + 1,
        ifAbsent: () => 1);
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
      url: 'https://fake-adult-$sourceKey.invalid/title/$slug-p${page}i$i',
      title: '$sourceKey $slug p${page}i$i',
    );

List<ListItem> _page(String sourceKey, String slug, int page, int count) =>
    List.generate(count, (i) => _item(sourceKey, slug, page, i + 1));

Genre _genreEntry(String sourceKey, String name, String slug) => Genre(
      id: '$sourceKey--$slug',
      name: name,
      slug: slug,
      partition: 'adult',
      isAdult: true,
    );

/// The 'anal' fixture: fox 10/20/20 (50), nhentai 8/20 (28),
/// hentaidb 12/12 (24, optionally flaky), buddy has NO 'anal' genre
/// (its index lists other genres only). 102 titles exist across the
/// three sources that have the genre; a correct page 0 (limit 48) is
/// full, page 1 is 48, page 2 is 6.
({CatalogService catalog, _FakeAdultSource buddy, _FakeAdultSource hentaidb})
    _analFixture({int hentaidbFailFirst = 0}) {
  final buddy = _FakeAdultSource(
    'buddy',
    genreEntries: [_genreEntry('buddy', 'Harem', 'harem')],
    slugMap: {'anal': null},
    pagesBySlug: const {},
  );
  final hentaidb = _FakeAdultSource(
    'hentaidb',
    genreEntries: [_genreEntry('hentaidb', 'Anal', 'anal')],
    slugMap: {'anal': 'anal'},
    pagesBySlug: {
      'anal': [
        _page('hentaidb', 'anal', 1, 12),
        _page('hentaidb', 'anal', 2, 12),
      ],
    },
    failFirst: {'anal': hentaidbFailFirst},
  );
  final catalog = CatalogService(
    adultSources: [
      _FakeAdultSource(
        'hentaifox',
        genreEntries: [_genreEntry('hentaifox', 'Anal', 'anal')],
        slugMap: {'anal': 'anal'},
        pagesBySlug: {
          'anal': [
            _page('hentaifox', 'anal', 1, 10),
            _page('hentaifox', 'anal', 2, 20),
            _page('hentaifox', 'anal', 3, 20),
          ],
        },
      ),
      _FakeAdultSource(
        'nhentai-to',
        genreEntries: [_genreEntry('nhentai-to', 'Anal', 'anal')],
        slugMap: {'anal': 'anal'},
        pagesBySlug: {
          'anal': [
            _page('nhentai-to', 'anal', 1, 8),
            _page('nhentai-to', 'anal', 2, 20),
          ],
        },
      ),
      hentaidb,
      buddy,
    ],
  );
  return (catalog: catalog, buddy: buddy, hentaidb: hentaidb);
}

/// The 'schoolgirl' fixture: fox serves it as 'schoolgirl', nhentai
/// as 'schoolgirl-uniform' (live: nhentai /tag/schoolgirl/ 404s,
/// /tag/schoolgirl-uniform/ works — verified 2026-11-11), hentaidb as
/// 'schoolgirl', buddy has no such genre. The genre NAME matches
/// across sources ('Schoolgirl'), so genres() merges them into one
/// Genre with slugsBySource {fox, nhentai, hentaidb}.
({CatalogService catalog, _FakeAdultSource fox, _FakeAdultSource nhentai,
    _FakeAdultSource buddy})
    _schoolgirlFixture() {
  final fox = _FakeAdultSource(
    'hentaifox',
    genreEntries: [_genreEntry('hentaifox', 'Schoolgirl', 'schoolgirl')],
    slugMap: {'schoolgirl': 'schoolgirl'},
    pagesBySlug: {
      'schoolgirl': [_page('hentaifox', 'schoolgirl', 1, 10)],
    },
  );
  final nhentai = _FakeAdultSource(
    'nhentai-to',
    genreEntries: [_genreEntry('nhentai-to', 'Schoolgirl', 'schoolgirl-uniform')],
    slugMap: {'schoolgirl': 'schoolgirl-uniform'},
    pagesBySlug: {
      'schoolgirl-uniform': [
        _page('nhentai-to', 'schoolgirl-uniform', 1, 10)
      ],
    },
  );
  final buddy = _FakeAdultSource(
    'buddy',
    genreEntries: [_genreEntry('buddy', 'Harem', 'harem')],
    slugMap: {'schoolgirl': null},
    pagesBySlug: const {},
  );
  final catalog = CatalogService(
    adultSources: [
      fox,
      nhentai,
      _FakeAdultSource(
        'hentaidb',
        genreEntries: [_genreEntry('hentaidb', 'Schoolgirl', 'schoolgirl')],
        slugMap: {'schoolgirl': 'schoolgirl'},
        pagesBySlug: {
          'schoolgirl': [_page('hentaidb', 'schoolgirl', 1, 10)],
        },
      ),
      buddy,
    ],
  );
  return (catalog: catalog, fox: fox, nhentai: nhentai, buddy: buddy);
}

void main() {
  group('adult genre filter — coverage integration (v1.5.1)', () {
    test('(a) one included genre returns titles from MULTIPLE adult sources',
        () async {
      // EXPECTED ON CURRENT TREE: PASS — 48 items from hentaifox +
      // nhentai-to + hentaidb; the merge itself was never the problem.
      final f = _analFixture();
      final res =
          await f.catalog.browsePage(genre: 'anal', adult: true);
      final sources = res.items.map((m) => m.source).toSet();
      expect(sources,
          containsAll(['hentaifox', 'nhentai-to', 'hentaidb']));
      expect(res.items.length, 48);
    });

    test('(b1) each source receives its OWN slug for the same genre (genreObj)',
        () async {
      // Production path: browse.dart passes the Genre it holds from
      // genres(), whose slugsBySource is authoritative — a source
      // missing from it is skipped, never sent a guess.
      // EXPECTED ON CURRENT TREE: PASS.
      final f = _schoolgirlFixture();
      final genreObj = Genre(
        id: 'merged--schoolgirl',
        name: 'Schoolgirl',
        slug: 'schoolgirl',
        partition: 'adult',
        isAdult: true,
        slugsBySource: {
          'hentaifox': 'schoolgirl',
          'nhentai-to': 'schoolgirl-uniform',
          'hentaidb': 'schoolgirl',
        },
      );
      await f.catalog.browsePage(
          genre: 'schoolgirl', adult: true, genreObj: genreObj);
      expect(f.fox.receivedSlugs, isNotEmpty);
      expect(f.fox.receivedSlugs, everyElement('schoolgirl'));
      expect(f.nhentai.receivedSlugs, isNotEmpty);
      expect(f.nhentai.receivedSlugs, everyElement('schoolgirl-uniform'),
          reason: 'nhentai has no schoolgirl tag; its slug is '
              'schoolgirl-uniform');
      expect(f.buddy.receivedSlugs, isEmpty,
          reason: 'buddy has no schoolgirl genre and must not be fetched');
      expect(f.buddy.browseGenreCalls, 0);
    });

    test('(b1b) each source receives its OWN slug for the same genre (resolution)',
        () async {
      // Fallback path: no genreObj — the catalog resolves the slugs
      // from the cached genres() lists (merged by NAME, each source's
      // own slug in slugsBySource). Same assertions as (b1).
      // EXPECTED ON CURRENT TREE: PASS.
      final f = _schoolgirlFixture();
      await f.catalog.browsePage(genre: 'schoolgirl', adult: true);
      expect(f.fox.receivedSlugs, isNotEmpty);
      expect(f.fox.receivedSlugs, everyElement('schoolgirl'));
      expect(f.nhentai.receivedSlugs, isNotEmpty);
      expect(f.nhentai.receivedSlugs, everyElement('schoolgirl-uniform'));
      expect(f.buddy.receivedSlugs, isEmpty);
      expect(f.buddy.browseGenreCalls, 0);
    });

    test('(b2) each source serves its own slug\'s listing', () async {
      // Behavioural half of (b1): the merged result must contain the
      // items from each source's own slug listing.
      // EXPECTED ON CURRENT TREE: PASS.
      final f = _schoolgirlFixture();
      final res = await f.catalog.browsePage(
          genre: 'schoolgirl', adult: true);
      expect(f.nhentai.effectiveSlugs, contains('schoolgirl-uniform'));
      expect(f.fox.effectiveSlugs, contains('schoolgirl'));
      final sources = res.items.map((m) => m.source).toSet();
      expect(sources, containsAll(['hentaifox', 'nhentai-to', 'hentaidb']));
    });

    test('(c) a source with no slug for a genre is skipped', () async {
      // Buddy has no 'anal' genre (its index lists only Harem): it
      // must never be fetched (live: /genre/anal/ 404s), while the
      // other sources' items still come back.
      // EXPECTED ON CURRENT TREE: PASS.
      final f = _analFixture();
      final res =
          await f.catalog.browsePage(genre: 'anal', adult: true);
      expect(f.buddy.browseGenreCalls, 0,
          reason: 'buddy has no anal genre; fetching it is a wasted '
              '404 that also counts toward its unhealthy threshold');
      expect(res.items, isNotEmpty);
    });

    test('(d) filtered pagination fills a full page (48) from short first pages',
        () async {
      // First pages are short (fox 10, nhentai 8, hentaidb 12 = 30)
      // but 102 titles exist across source pages 1-3.
      // EXPECTED ON CURRENT TREE: PASS — 48 items, page-2 titles
      // present, from all three sources that have the genre, and
      // hasMore true (54 titles remain). On the intermediate buggy
      // tree this passed only by luck (fill-up hit the limit
      // mid-round); (e2)/(f) are the tests that caught the bug.
      final f = _analFixture();
      final res = await f.catalog.browsePage(
          genre: 'anal', adult: true, limit: 48);
      expect(res.items.length, 48);
      expect(
        res.items.map((m) => m.source).toSet(),
        containsAll(['hentaifox', 'nhentai-to', 'hentaidb']),
      );
      expect(res.items.any((m) => m.title.contains('p2i')), isTrue,
          reason: 'fill-up must cross into source page 2s');
      expect(res.hasMore, isTrue);
    });

    test('(e1) a source that fails once is retried and its items are returned',
        () async {
      // hentaidb throws on its first browseGenre call, then succeeds.
      // EXPECTED ON CURRENT TREE: PASS — exactly 2 attempts for its
      // page 1 (try + one retry) and its items are in the merged page.
      final f = _analFixture(hentaidbFailFirst: 1);
      final res = await f.catalog.browsePage(
          genre: 'anal', adult: true, limit: 48);
      expect(
        res.items.map((m) => m.source),
        contains('hentaidb'),
        reason: 'one transient failure must not lose the source',
      );
      expect(f.hentaidb.callsBySlugPage['anal/p1'], 2,
          reason: 'failed once, retried once');
    });

    test('(e2) a source that keeps failing does not discard the others',
        () async {
      // hentaidb throws on every call.
      // EXPECTED ON CURRENT TREE: PASS — no throw, fox + nhentai
      // items fill the page (their 78 titles suffice for 48), no
      // hentaidb items. On the intermediate buggy tree this returned
      // 0 items (see the file header).
      final f = _analFixture(hentaidbFailFirst: 99);
      final res = await f.catalog.browsePage(
          genre: 'anal', adult: true, limit: 48);
      final sources = res.items.map((m) => m.source).toSet();
      expect(sources, containsAll(['hentaifox', 'nhentai-to']));
      expect(sources, isNot(contains('hentaidb')));
      expect(res.items.length, 48);
    });

    test('(f) page 1 after a filled page 0 returns fresh items, no duplicates',
        () async {
      // Guards fill-up continuation: once page 0 has consumed source
      // pages, catalog page 1 must resume the per-source cursors —
      // not naively re-fetch source page 2 (which would duplicate
      // items already shown on page 0). 102 titles exist: page 0 is
      // 48, page 1 is 48, page 2 is 6.
      // EXPECTED ON CURRENT TREE: PASS. On the intermediate buggy
      // tree page 1 returned [] (see the file header).
      final f = _analFixture();
      final page0 = await f.catalog.browsePage(
          genre: 'anal', adult: true, limit: 48);
      final page1 = await f.catalog.browsePage(
          genre: 'anal', adult: true, page: 1, limit: 48);
      expect(page0.items.length, 48);
      expect(page1.items.length, 48);
      expect(page1.hasMore, isTrue);
      final page0Ids = page0.items.map((m) => m.id).toSet();
      expect(page1.items.map((m) => m.id).toSet().intersection(page0Ids),
          isEmpty,
          reason: 'page 1 must not repeat page 0 titles');
      final page2 = await f.catalog.browsePage(
          genre: 'anal', adult: true, page: 2, limit: 48);
      expect(page2.items.length, 6);
      expect(page2.hasMore, isFalse);
    });

    test('(g) an unresolvable genre falls back to the verbatim slug', () async {
      // No genre index lists 'romance' for these adult sources, so
      // resolution finds nothing and the verbatim slug goes to every
      // source (the v1.5.0 behaviour for home / stale slugs).
      // EXPECTED ON CURRENT TREE: PASS.
      final f = _analFixture();
      final res = await f.catalog.browsePage(
          genre: 'romance', adult: true, limit: 48);
      // The fakes map 'romance' verbatim through their own slugMaps
      // only when the genre is a key; here it is not a key, so the
      // fake serves its pagesBySlug['romance'] — none. To keep this
      // test about the RECEIVED slug (not served items), assert the
      // received slugs only, plus that the call did not throw.
      expect(f.buddy.receivedSlugs, everyElement('romance'));
      expect(res.items, isEmpty,
          reason: 'no fake serves a romance listing; the point is the '
              'verbatim slug reached every source');
    });

    test('(h) browse() still returns the same items as browsePage()', () async {
      // browse() keeps its legacy 2-field record and delegates to
      // browsePage() (public-API compatibility). Fresh instances so
      // the per-instance fill-up cursors do not interfere.
      // EXPECTED ON CURRENT TREE: PASS.
      final legacy =
          await _analFixture().catalog.browse(genre: 'anal', adult: true);
      final paged =
          await _analFixture().catalog.browsePage(genre: 'anal', adult: true);
      expect(legacy.items.map((m) => m.id).toList(),
          paged.items.map((m) => m.id).toList());
      expect(legacy.total, paged.total);
    });
  });
}
