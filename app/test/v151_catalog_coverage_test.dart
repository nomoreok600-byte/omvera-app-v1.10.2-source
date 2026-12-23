// v1.5.1 — adult genre-browse coverage (tasks 1 + 5).
//
// LIVE measurement (task 1), measured 2026-11-11 on the v1.5.0 code
// (BEFORE) — per-source browseGenre page 1:
//   anal:  nhentai-to 24, hentaifox 20, hentaidb 403 FAIL, buddy 404 FAIL
//   harem: nhentai-to 24, hentaifox 20, hentaidb 403 FAIL, buddy 19
//   merged browse(genre: 'anal', limit: 48): 44 items
//   (nhentai 24 + hentaifox 20), derived hasMore=false -> pagination
//   STOPPED even though both sources have many more pages.
//   merged browse(genre: 'harem', limit: 48): 48 items, 3 sources.
// AFTER (same run, fixed code): see the run output; the live
// assertions below are STRUCTURAL only (full page or sources
// exhausted; harem from >= 2 sources) — exact live counts drift and
// are printed, not asserted.
//
// FAKE tests (task 5, hermetic, no network) cover:
//   (a) a genre filter returns titles from MULTIPLE adult sources
//   (b) per-source slug mapping — different slugs per source
//   (c) a source with no slug for a genre is skipped, not 404'd
//   (d) a short first page is filled from subsequent source pages
//   (e) hasMore is true when any source has more pages even when the
//       merged page is short; false when every source is exhausted
//   (f) one failing/slow source does not discard the others' items,
//       and a failed source is retried once
//
// Run with: flutter test test/v151_catalog_coverage_test.dart
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/sources/buddy.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/sources/hentaidb.dart';
import 'package:xcomix/sources/hentaifox.dart';
import 'package:xcomix/sources/nhentai.dart';

/// Fake adult source with a configurable genre list, per-genre
/// per-page listings, and configurable failure modes. Records every
/// slug + page it was asked for, so the tests can assert exactly what
/// the catalog sent each source.
class _FakeGenreSource implements SourceClient {
  final String _key;
  final List<(String, String)> genreEntries; // (name, slug)
  final Map<String, Map<int, List<ListItem>>> pagesByGenre;

  /// Fail the first [failFirst] browseGenre calls (then succeed).
  final int failFirst;

  /// Fail every browseGenre call.
  final bool failAlways;

  /// Never answer browseGenre (hangs forever — the catalog's soft
  /// deadline must abandon it, not the other sources' items).
  final bool hang;

  /// Fail genreList() (the catalog must treat this source as
  /// "unknown" for slug mapping, not as "has no genres").
  final bool genreListFails;

  /// Items returned by latest() (non-genre browse path).
  final List<ListItem> latestItems;

  /// Fail every latest() call (non-genre partial test).
  final bool latestFails;

  int browseCalls = 0;
  int genreListCalls = 0;
  final List<(String genre, int page)> received = [];

  _FakeGenreSource(
    this._key, {
    this.genreEntries = const [],
    this.pagesByGenre = const {},
    this.failFirst = 0,
    this.failAlways = false,
    this.hang = false,
    this.genreListFails = false,
    this.latestItems = const [],
    this.latestFails = false,
  });

  @override
  String get key => _key;
  @override
  String get origin => 'https://fake-$_key.invalid';
  @override
  bool get isAdult => true;
  @override
  String get defaultType => 'Gallery';

  @override
  Future<List<ListItem>> latest({int page = 1}) async {
    if (hang) return Completer<List<ListItem>>().future;
    if (latestFails) throw StateError('fake latest failure for $_key');
    return latestItems;
  }
  @override
  Future<List<ListItem>> popular() async => [];
  @override
  Future<List<ListItem>> completed({int page = 1}) async => [];
  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async => [];

  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async {
    browseCalls += 1;
    received.add((genre, page));
    if (hang) return Completer<List<ListItem>>().future;
    if (failAlways || browseCalls <= failFirst) {
      throw StateError('fake failure for $_key');
    }
    return pagesByGenre[genre]?[page] ?? const [];
  }

  @override
  Future<List<Genre>> genreList() async {
    genreListCalls += 1;
    if (genreListFails) throw StateError('fake genreList failure');
    return [
      for (final (name, slug) in genreEntries)
        Genre(
          id: '$_key--$slug',
          name: name,
          slug: slug,
          partition: 'adult',
          isAdult: true,
        ),
    ];
  }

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

/// [n] listing items for [sourceKey]'s genre page [page], with ids
/// unique per (source, page, index) so cross-page duplication is
/// detectable.
List<ListItem> _pageItems(String sourceKey, int page, int n) => [
      for (var i = 0; i < n; i++)
        ListItem(
          url: 'https://fake-$sourceKey.invalid/gallery/$sourceKey-p$page-$i',
          title: '$sourceKey p$page #$i',
        ),
    ];

void main() {
  group('v1.5.1 LIVE measurement — adult genre browse (before/after)', () {
    // Generous timeout: nhentai tag pages are ~78 KB and the VM's
    // egress is slow; each source fetch is activity-bounded, not
    // wall-clock bounded.
    const timeout = Timeout(Duration(minutes: 8));

    test('per-source browseGenre counts: anal + harem, page 1', () async {
      final sources = <SourceClient>[
        NhentaiSource(),
        HentaifoxSource(),
        HentaidbSource(),
        BuddySource(),
      ];
      for (final genre in ['anal', 'harem']) {
        for (final s in sources) {
          try {
            final items = await s.browseGenre(genre, page: 1);
            // ignore: avoid_print
            print('LIVE $genre ${s.key}: ${items.length} items');
          } catch (e) {
            // ignore: avoid_print
            print('LIVE $genre ${s.key}: FAILED ($e)');
          }
        }
      }
      // Structural only: the test exists to print counts. At least
      // one adult source must answer a genre listing at all, or the
      // measurement itself is meaningless.
      final fox = await HentaifoxSource().browseGenre('anal', page: 1);
      expect(fox, isNotEmpty, reason: 'hentaifox /tag/anal/ must answer');
    }, timeout: timeout);

    test('merged browse(genre: anal, limit: 48) — count + sources + hasMore',
        () async {
      final catalog = CatalogService();
      final r = await catalog.browsePage(
        genre: 'anal',
        page: 0,
        limit: 48,
        adult: true,
        adultOnly: true,
      );
      final bySource = <String, int>{};
      for (final m in r.items) {
        bySource[m.source] = (bySource[m.source] ?? 0) + 1;
      }
      // ignore: avoid_print
      print('LIVE merged anal: ${r.items.length} items, '
          'bySource=$bySource, hasMore=${r.hasMore}');
      expect(r.items, isNotEmpty, reason: 'anal browse must return titles');
      // Structural: a full page, or every source exhausted.
      expect(
        r.items.length == 48 || r.hasMore == false,
        isTrue,
        reason: 'page must be full (48) or sources exhausted (hasMore false)',
      );
      // The v1.5.0 bug: 44 items and hasMore false. Fixed: the page
      // fills to 48 from the healthy sources' next pages.
      expect(r.items.length, 48, reason: 'anal must fill to a full page');
      expect(r.hasMore, isTrue, reason: 'anal has many more pages');
    }, timeout: timeout);

    test('merged browse(genre: harem, limit: 48) — multi-source', () async {
      final catalog = CatalogService();
      final r = await catalog.browsePage(
        genre: 'harem',
        page: 0,
        limit: 48,
        adult: true,
        adultOnly: true,
      );
      final sources = r.items.map((m) => m.source).toSet();
      // ignore: avoid_print
      print('LIVE merged harem: ${r.items.length} items, '
          'sources=$sources, hasMore=${r.hasMore}');
      expect(r.items, isNotEmpty, reason: 'harem browse must return titles');
      expect(
        sources.length,
        greaterThanOrEqualTo(2),
        reason: 'harem exists on buddy + hentaifox + nhentai; '
            'merged page must carry >= 2 sources',
      );
    }, timeout: timeout);
  });

  group('genres() per-source slugs (task 2)', () {
    test('merged genre carries each source\'s own slug', () async {
      final catalog = CatalogService(
        adultSources: [
          _FakeGenreSource('hentaifox', genreEntries: [
            ('Anal', 'anal'),
            ('Harem', 'harem'),
          ]),
          _FakeGenreSource('nhentai-to', genreEntries: [
            ('Anal', 'anal'),
            ('Harem', 'harem'),
          ]),
          _FakeGenreSource('buddy', genreEntries: [
            ('Harem', 'harem'),
          ]),
        ],
      );
      final genres = await catalog.genres(adult: true);
      final anal = genres.firstWhere((g) => g.name == 'Anal');
      expect(anal.slugsBySource['hentaifox'], 'anal');
      expect(anal.slugsBySource['nhentai-to'], 'anal');
      expect(anal.slugsBySource.containsKey('buddy'), isFalse,
          reason: 'buddy has no Anal genre — no entry, not a guessed slug');
      final harem = genres.firstWhere((g) => g.name == 'Harem');
      expect(harem.slugsBySource, {
        'hentaifox': 'harem',
        'nhentai-to': 'harem',
        'buddy': 'harem',
      });
    });

    test('same name with different slugs per source keeps both slugs',
        () async {
      final catalog = CatalogService(
        adultSources: [
          _FakeGenreSource('hentaifox', genreEntries: [
            ('Anal', 'anal'),
          ]),
          _FakeGenreSource('hentaidb', genreEntries: [
            ('Anal', 'anal-tag'),
          ]),
        ],
      );
      final genres = await catalog.genres(adult: true);
      expect(genres.length, 1);
      expect(genres.first.slugsBySource, {
        'hentaifox': 'anal',
        'hentaidb': 'anal-tag',
      });
      // The surviving display slug is still one of the two.
      expect(['anal', 'anal-tag'], contains(genres.first.slug));
    });
  });

  group('browse() per-source slug mapping (tasks 2, 5a, 5b, 5c)', () {
    late _FakeGenreSource fox;
    late _FakeGenreSource other;
    late _FakeGenreSource buddy;
    late CatalogService catalog;

    setUp(() {
      fox = _FakeGenreSource('hentaifox',
          genreEntries: [('Anal', 'anal'), ('Harem', 'harem')],
          pagesByGenre: {
            'anal': {1: _pageItems('hentaifox', 1, 3)},
            'harem': {1: _pageItems('hentaifox', 1, 3)},
          });
      other = _FakeGenreSource('hentaidb',
          genreEntries: [('Anal', 'anal-tag'), ('Harem', 'harem-tag')],
          pagesByGenre: {
            'anal-tag': {1: _pageItems('hentaidb', 1, 3)},
            'harem-tag': {1: _pageItems('hentaidb', 1, 3)},
          });
      buddy = _FakeGenreSource('buddy',
          genreEntries: [('Harem', 'harem')],
          pagesByGenre: {
            'harem': {1: _pageItems('buddy', 1, 3)},
          });
      catalog = CatalogService(adultSources: [fox, other, buddy]);
    });

    test('(a+b) genre returns titles from multiple sources, each under '
        'its own slug', () async {
      await catalog.genres(adult: true); // warm the slug cache
      final r = await catalog.browsePage(
        genre: 'anal',
        page: 0,
        limit: 48,
        adult: true,
        adultOnly: true,
      );
      expect(fox.received, contains(('anal', 1)));
      expect(other.received, contains(('anal-tag', 1)),
          reason: 'hentaidb must be asked for its own slug, not "anal"');
      expect(r.items.map((m) => m.source).toSet(),
          {'hentaifox', 'hentaidb'});
      expect(r.items.length, 6);
    });

    test('(c) a source with no slug for the genre is skipped, not 404\'d',
        () async {
      await catalog.genres(adult: true);
      await catalog.browsePage(
        genre: 'anal',
        page: 0,
        limit: 48,
        adult: true,
        adultOnly: true,
      );
      expect(buddy.received, isEmpty,
          reason: 'buddy has no Anal — it must never be sent /genre/anal/');
      expect(buddy.browseCalls, 0);
    });

    test('(b) explicit genreObj maps slugs without a genreList fetch',
        () async {
      final genres = await catalog.genres(adult: true);
      final anal = genres.firstWhere((g) => g.name == 'Anal');
      // Fresh catalog + fresh fakes: the cache is cold, but the
      // caller hands over the merged Genre, so no genreList() call
      // is needed to resolve the slugs.
      final fox2 = _FakeGenreSource('hentaifox',
          genreEntries: [('Anal', 'anal')],
          pagesByGenre: {
            'anal': {1: _pageItems('hentaifox', 1, 2)},
          });
      final other2 = _FakeGenreSource('hentaidb',
          genreEntries: [('Anal', 'anal-tag')],
          pagesByGenre: {
            'anal-tag': {1: _pageItems('hentaidb', 1, 2)},
          });
      final catalog2 = CatalogService(adultSources: [fox2, other2]);
      final r = await catalog2.browsePage(
        genre: anal.slug,
        genreObj: anal,
        page: 0,
        limit: 48,
        adult: true,
        adultOnly: true,
      );
      expect(fox2.genreListCalls, 0);
      expect(other2.genreListCalls, 0);
      expect(fox2.received, contains(('anal', 1)));
      expect(other2.received, contains(('anal-tag', 1)));
      expect(r.items.length, 4);
    });

    test('(b2) explicit genreObj still sends the verbatim slug to a '
        'source whose genreList failed (gate)', () async {
      // The screen ALWAYS passes genreObj (from its loaded genre
      // list), so this is the real user path. A source whose
      // genreList() failed is absent from the merged genre's
      // slugsBySource — but its absence proves nothing (see the
      // class doc on _genreListFailedSources): it must get the
      // verbatim slug, not be silently skipped, or the screen
      // would never surface its failure (no partial notice) and
      // its titles would never appear. A source whose list
      // SUCCEEDED and lacks the genre is still skipped.
      final fox3 = _FakeGenreSource('hentaifox',
          genreEntries: [('Anal', 'anal')],
          pagesByGenre: {
            'anal': {1: _pageItems('hentaifox', 1, 2)},
          });
      final db3 = _FakeGenreSource('hentaidb',
          genreListFails: true, failAlways: true);
      final buddy3 = _FakeGenreSource('buddy',
          genreEntries: [('Harem', 'harem')],
          pagesByGenre: const {});
      final catalog3 =
          CatalogService(adultSources: [fox3, db3, buddy3]);
      final genres = await catalog3.genres(adult: true);
      final anal = genres.firstWhere((g) => g.name == 'Anal');
      expect(anal.slugsBySource, {'hentaifox': 'anal'},
          reason: 'hentaidb (failed list) and buddy (no Anal) are '
              'absent from the merged genre');
      final r = await catalog3.browsePage(
        genre: anal.slug,
        genreObj: anal,
        page: 0,
        limit: 48,
        adult: true,
        adultOnly: true,
      );
      expect(db3.received, contains(('anal', 1)),
          reason: 'hentaidb\'s failed genre list proves nothing — '
              'it must get the verbatim slug, not be skipped');
      expect(buddy3.received, isEmpty,
          reason: 'buddy\'s list succeeded and lacks Anal — '
              'still skipped');
      expect(r.partial, isTrue);
      expect(r.failedSources, contains('hentaidb'));
      expect(r.items.length, 2);
    });

    test('unknown genre falls back to the verbatim slug for all sources',
        () async {
      final r = await catalog.browsePage(
        genre: 'no-such-genre',
        page: 0,
        limit: 48,
        adult: true,
        adultOnly: true,
      );
      expect(fox.received, contains(('no-such-genre', 1)));
      expect(other.received, contains(('no-such-genre', 1)));
      expect(buddy.received, contains(('no-such-genre', 1)));
      expect(r.items, isEmpty);
      expect(r.hasMore, isFalse);
    });

    test('a source whose genreList failed is sent the verbatim slug, '
        'not skipped', () async {
      final shaky = _FakeGenreSource('hentaidb',
          genreListFails: true,
          pagesByGenre: {
            'anal': {1: _pageItems('hentaidb', 1, 2)},
          });
      final catalog3 = CatalogService(adultSources: [fox, shaky]);
      await catalog3.genres(adult: true);
      final r = await catalog3.browsePage(
        genre: 'anal',
        page: 0,
        limit: 48,
        adult: true,
        adultOnly: true,
      );
      expect(shaky.received, contains(('anal', 1)),
          reason: 'a failed genreList proves nothing about the source\'s '
              'tags — verbatim is the safe fallback');
      expect(r.items.map((m) => m.source).toSet(),
          {'hentaifox', 'hentaidb'});
    });
  });

  group('fill-up pagination + hasMore (tasks 3, 5d, 5e)', () {
    test('(d) a short first page is filled from subsequent source pages',
        () async {
      final fox = _FakeGenreSource('hentaifox',
          genreEntries: [('Harem', 'harem')],
          pagesByGenre: {
            'harem': {
              1: _pageItems('hentaifox', 1, 5),
              2: _pageItems('hentaifox', 2, 5),
              3: _pageItems('hentaifox', 3, 5),
              4: _pageItems('hentaifox', 4, 5),
            },
          });
      final catalog = CatalogService(adultSources: [fox]);
      final r = await catalog.browsePage(
        genre: 'harem',
        page: 0,
        limit: 12,
        adult: true,
        adultOnly: true,
      );
      expect(r.items.length, 12);
      expect(fox.received.map((e) => e.$2), [1, 2, 3],
          reason: '5+5+5 fills 12 from pages 1-3');
      expect(r.hasMore, isTrue, reason: 'page 3 left 3 buffered items');
    });

    test('(d) page 1 continues where page 0 stopped, with no duplicates',
        () async {
      final fox = _FakeGenreSource('hentaifox',
          genreEntries: [('Harem', 'harem')],
          pagesByGenre: {
            'harem': {
              1: _pageItems('hentaifox', 1, 5),
              2: _pageItems('hentaifox', 2, 5),
              3: _pageItems('hentaifox', 3, 5),
              4: _pageItems('hentaifox', 4, 5),
              5: _pageItems('hentaifox', 5, 5),
            },
          });
      final catalog = CatalogService(adultSources: [fox]);
      final p0 = await catalog.browsePage(
        genre: 'harem',
        page: 0,
        limit: 12,
        adult: true,
        adultOnly: true,
      );
      final p1 = await catalog.browsePage(
        genre: 'harem',
        page: 1,
        limit: 12,
        adult: true,
        adultOnly: true,
      );
      expect(p0.items.length, 12);
      expect(p1.items.length, 12);
      final ids0 = p0.items.map((m) => m.id).toSet();
      final ids1 = p1.items.map((m) => m.id).toSet();
      expect(ids0.intersection(ids1), isEmpty,
          reason: 'page 1 must not re-show page 0 titles');
      // Page 0 consumed source pages 1-3 (5+5+2 of 5); page 1 must
      // start from the 3 leftovers of page 3, never re-fetch it.
      expect(fox.received.where((e) => e.$2 == 3).length, 1);
    });

    test('(e) hasMore is false when every source is exhausted, even '
        'on a short page', () async {
      final fox = _FakeGenreSource('hentaifox',
          genreEntries: [('Harem', 'harem')],
          pagesByGenre: {
            'harem': {1: _pageItems('hentaifox', 1, 3)},
          });
      final catalog = CatalogService(adultSources: [fox]);
      final r = await catalog.browsePage(
        genre: 'harem',
        page: 0,
        limit: 12,
        adult: true,
        adultOnly: true,
      );
      expect(r.items.length, 3);
      expect(fox.received, contains(('harem', 2)),
          reason: 'fill-up must probe page 2 to learn the source is done');
      expect(r.hasMore, isFalse);
    });

    test('(e) hasMore is true when the merged page is short but a '
        'source still has more (fill-up round cap)', () async {
      final trickle = _FakeGenreSource('hentaifox',
          genreEntries: [('Harem', 'harem')],
          pagesByGenre: {
            'harem': {
              for (var p = 1; p <= 10; p++)
                p: _pageItems('hentaifox', p, 1),
            },
          });
      final catalog = CatalogService(adultSources: [trickle]);
      final r = await catalog.browsePage(
        genre: 'harem',
        page: 0,
        limit: 48,
        adult: true,
        adultOnly: true,
      );
      expect(r.items.length, catalogGenreFillUpMaxRounds,
          reason: '1 item/page x 6 fill-up rounds');
      expect(r.hasMore, isTrue,
          reason: 'the source never returned an empty page');
    });

    test('(a+d) two short sources fill one page together', () async {
      final a = _FakeGenreSource('hentaifox',
          genreEntries: [('Harem', 'harem')],
          pagesByGenre: {
            'harem': {1: _pageItems('hentaifox', 1, 2)},
          });
      final b = _FakeGenreSource('nhentai-to',
          genreEntries: [('Harem', 'harem')],
          pagesByGenre: {
            'harem': {
              1: _pageItems('nhentai-to', 1, 2),
              2: _pageItems('nhentai-to', 2, 2),
            },
          });
      final catalog = CatalogService(adultSources: [a, b]);
      final r = await catalog.browsePage(
        genre: 'harem',
        page: 0,
        limit: 6,
        adult: true,
        adultOnly: true,
      );
      expect(r.items.length, 6);
      expect(r.items.map((m) => m.source).toSet(),
          {'hentaifox', 'nhentai-to'});
    });
  });

  group('one failing/slow source (tasks 4, 5f)', () {
    late Duration savedBudget;
    late Duration savedBackoff;

    setUp(() {
      savedBudget = catalogBrowsePerSourceBudget;
      savedBackoff = catalogBrowseRetryBackoff;
      catalogBrowseRetryBackoff = const Duration(milliseconds: 10);
    });

    tearDown(() {
      catalogBrowsePerSourceBudget = savedBudget;
      catalogBrowseRetryBackoff = savedBackoff;
    });

    test('(f) a source that fails once is retried and its items kept',
        () async {
      final flaky = _FakeGenreSource('hentaifox',
          genreEntries: [('Anal', 'anal')],
          failFirst: 1,
          pagesByGenre: {
            'anal': {1: _pageItems('hentaifox', 1, 3)},
          });
      final healthy = _FakeGenreSource('nhentai-to',
          genreEntries: [('Anal', 'anal')],
          pagesByGenre: {
            'anal': {1: _pageItems('nhentai-to', 1, 3)},
          });
      final catalog = CatalogService(adultSources: [flaky, healthy]);
      final r = await catalog.browsePage(
        genre: 'anal',
        page: 0,
        // Limit 6 = exactly the two sources' first pages (3+3), so
        // the page fills after round 1 and fill-up never probes a
        // page 2 — the call count below measures the retry only.
        limit: 6,
        adult: true,
        adultOnly: true,
      );
      expect(flaky.browseCalls, 2, reason: 'exactly one retry');
      expect(r.items.map((m) => m.source).toSet(),
          {'hentaifox', 'nhentai-to'});
      expect(r.items.length, 6);
    });

    test('(f) a permanently failing source is retried once, then '
        'skipped — the healthy source still fills the page', () async {
      final dead = _FakeGenreSource('hentaidb',
          genreEntries: [('Anal', 'anal')],
          failAlways: true);
      final healthy = _FakeGenreSource('hentaifox',
          genreEntries: [('Anal', 'anal')],
          pagesByGenre: {
            'anal': {
              1: _pageItems('hentaifox', 1, 5),
              2: _pageItems('hentaifox', 2, 5),
            },
          });
      final catalog = CatalogService(adultSources: [dead, healthy]);
      final r = await catalog.browsePage(
        genre: 'anal',
        page: 0,
        limit: 8,
        adult: true,
        adultOnly: true,
      );
      expect(dead.browseCalls, 2, reason: 'one attempt + one retry, no more');
      expect(r.items.length, 8, reason: 'healthy source fills the page');
      expect(r.items.every((m) => m.source == 'hentaifox'), isTrue);
    });

    test('(f) a hanging source does not discard the healthy source\'s '
        'items', () async {
      catalogBrowsePerSourceBudget = const Duration(milliseconds: 300);
      final hanging = _FakeGenreSource('nhentai-to',
          genreEntries: [('Anal', 'anal')], hang: true);
      final healthy = _FakeGenreSource('hentaifox',
          genreEntries: [('Anal', 'anal')],
          pagesByGenre: {
            'anal': {1: _pageItems('hentaifox', 1, 4)},
          });
      final catalog = CatalogService(adultSources: [hanging, healthy]);
      final sw = Stopwatch()..start();
      final r = await catalog.browsePage(
        genre: 'anal',
        page: 0,
        limit: 48,
        adult: true,
        adultOnly: true,
      );
      sw.stop();
      expect(r.items.length, 4);
      expect(r.items.every((m) => m.source == 'hentaifox'), isTrue);
      expect(sw.elapsed, lessThan(const Duration(seconds: 10)),
          reason: 'the call must return on the soft deadline, not hang');
    });

    test('total failure still throws CatalogUnavailableException', () async {
      final dead1 = _FakeGenreSource('hentaifox',
          genreEntries: [('Anal', 'anal')], failAlways: true);
      final dead2 = _FakeGenreSource('nhentai-to',
          genreEntries: [('Anal', 'anal')], failAlways: true);
      final catalog = CatalogService(adultSources: [dead1, dead2]);
      expect(
        () => catalog.browsePage(
          genre: 'anal',
          page: 0,
          limit: 48,
          adult: true,
          adultOnly: true,
        ),
        throwsA(isA<CatalogUnavailableException>()),
      );
    });

    test('(f) non-genre browse also survives a hanging source', () async {
      catalogBrowsePerSourceBudget = const Duration(milliseconds: 300);
      final hanging = _FakeGenreSource('nhentai-to', hang: true);
      final healthy = _FakeGenreSource('hentaifox',
          latestItems: _pageItems('hentaifox', 1, 3));
      final catalog = CatalogService(adultSources: [hanging, healthy]);
      final sw = Stopwatch()..start();
      final r = await catalog.browsePage(
        page: 0,
        limit: 48,
        adult: true,
        adultOnly: true,
      );
      sw.stop();
      expect(r.items.length, 3);
      expect(r.items.every((m) => m.source == 'hentaifox'), isTrue);
      expect(sw.elapsed, lessThan(const Duration(seconds: 10)),
          reason: 'the call must return on the soft deadline, not hang');
    });
  });

  group('partial signal on browsePage() (follow-up)', () {
    test('genre path: a failed source makes the page partial and names it',
        () async {
      final dead = _FakeGenreSource('hentaidb',
          genreEntries: [('Anal', 'anal')], failAlways: true);
      final healthy = _FakeGenreSource('hentaifox',
          genreEntries: [('Anal', 'anal')],
          pagesByGenre: {
            'anal': {1: _pageItems('hentaifox', 1, 4)},
          });
      final catalog = CatalogService(adultSources: [dead, healthy]);
      final r = await catalog.browsePage(
        genre: 'anal',
        page: 0,
        limit: 48,
        adult: true,
        adultOnly: true,
      );
      expect(r.items.length, 4);
      expect(r.partial, isTrue);
      expect(r.failedSources, ['hentaidb']);
      expect(r.hasMore, isTrue,
          reason: 'the failed source may answer on the next page');
    });

    test('genre path: all sources healthy means not partial', () async {
      final fox = _FakeGenreSource('hentaifox',
          genreEntries: [('Anal', 'anal')],
          pagesByGenre: {
            'anal': {1: _pageItems('hentaifox', 1, 4)},
          });
      final catalog = CatalogService(adultSources: [fox]);
      final r = await catalog.browsePage(
        genre: 'anal',
        page: 0,
        limit: 48,
        adult: true,
        adultOnly: true,
      );
      expect(r.partial, isFalse);
      expect(r.failedSources, isEmpty);
    });

    test('genre path: a source SKIPPED for having no slug is not partial',
        () async {
      final fox = _FakeGenreSource('hentaifox',
          genreEntries: [('Anal', 'anal')],
          pagesByGenre: {
            'anal': {1: _pageItems('hentaifox', 1, 4)},
          });
      final buddy = _FakeGenreSource('buddy',
          genreEntries: [('Harem', 'harem')]);
      final catalog = CatalogService(adultSources: [fox, buddy]);
      final r = await catalog.browsePage(
        genre: 'anal',
        page: 0,
        limit: 48,
        adult: true,
        adultOnly: true,
      );
      expect(r.items.length, 4);
      expect(r.partial, isFalse,
          reason: 'buddy was skipped by design, it did not fail');
      expect(r.failedSources, isEmpty);
    });

    test('non-genre path: a failed source makes the page partial and '
        'keeps hasMore true on a short page', () async {
      final dead = _FakeGenreSource('nhentai-to', latestFails: true);
      final healthy = _FakeGenreSource('hentaifox',
          latestItems: _pageItems('hentaifox', 1, 3));
      final catalog = CatalogService(adultSources: [dead, healthy]);
      final r = await catalog.browsePage(
        page: 0,
        limit: 48,
        adult: true,
        adultOnly: true,
      );
      expect(r.items.length, 3);
      expect(r.partial, isTrue);
      expect(r.failedSources, ['nhentai-to']);
      expect(r.hasMore, isTrue,
          reason: 'the failed source may hold more pages; a short '
              'page must not strand the user with hasMore=false');
    });

    test('non-genre path: all sources healthy and short page means '
        'not partial and no more pages', () async {
      final healthy = _FakeGenreSource('hentaifox',
          latestItems: _pageItems('hentaifox', 1, 3));
      final catalog = CatalogService(adultSources: [healthy]);
      final r = await catalog.browsePage(
        page: 0,
        limit: 48,
        adult: true,
        adultOnly: true,
      );
      expect(r.items.length, 3);
      expect(r.partial, isFalse);
      expect(r.hasMore, isFalse);
    });
  });
}
