// v1.7.2 — Home Latest duplicates on scroll.
//
// USER REPORT (2026-12-02 ~17:43, on v1.7.1): "new chapter update are
// now showing but when I scroll down the series same series repeat it
// self over and over again from the same site not form if it was form
// others then i would have understand."
//
// MECHANISM (parent-verified, measured direct from the sites): the
// sites THEMSELVES serve overlapping Latest pages — ManhuaHot p1 vs
// p2 overlap by 6-7 titles, HentaiFox p1 vs p2 by 12 — while nhentai
// is clean. The app had NO cross-page dedup: catalog.recent() is
// stateless per page and Home _loadMore did `_recent.addAll` with no
// dedup, so every title the site repeated on the next page appeared
// again. On top of that, the old `_offset ~/ 48` page arithmetic
// assumed every catalog page yielded exactly 48 NEW items, so a short
// page re-requested the same catalog page.
//
// FIX (v1.7.2): the Home Latest list dedupes by manga key
// (`source--slug`) across the accumulated list — the same title from
// a DIFFERENT source (different key) still shows twice; the next
// catalog page is tracked explicitly; a page of pure duplicates
// keeps fetching the next catalog page (bounded) instead of stopping
// early; _offset counts NEW items. Browse's paged lists get the same
// dedup in _fetchFilledPage (see the Browse group below).
//
// Harness: Home half follows v152_home_test.dart (fake path provider
// + wakelock + fonts + fixture covers + fake catalog sources);
// Browse half follows browse_v151_load_more_test.dart (pageFetch seam).
//
// Run with: flutter test test/v172_latest_duplicates_test.dart
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus_platform_interface/wakelock_plus_platform_interface.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/downloads.dart';
import 'package:xcomix/image_scraper.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/browse.dart';
import 'package:xcomix/screens/home.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

// ---------------------------------------------------------------------------
// Shared harness bits
// ---------------------------------------------------------------------------

class _FakePathProvider extends PathProviderPlatform {
  final String docsPath;

  _FakePathProvider(this.docsPath);

  @override
  Future<String?> getApplicationDocumentsPath() async => docsPath;

  @override
  Future<String?> getTemporaryPath() async => docsPath;
}

class _FakeWakelock extends WakelockPlusPlatformInterface {
  @override
  Future<void> toggle({required bool enable}) async {}

  @override
  Future<bool> get enabled async => false;
}

class _FixtureImageClient extends http.BaseClient {
  final Map<String, Uint8List> _byUrl;

  _FixtureImageClient(this._byUrl);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final bytes = _byUrl[request.url.toString()];
    if (bytes == null) {
      return http.StreamedResponse(const Stream.empty(), 404,
          contentLength: 0, request: request);
    }
    return http.StreamedResponse(Stream.value(bytes), 200,
        contentLength: bytes.length,
        request: request,
        headers: {'content-type': 'image/jpeg'});
  }
}

const _coverListing =
    'https://manhuahot.com/wp-content/uploads/2021/04/pic_001-175x238.jpg';
const _coverFull =
    'https://manhuahot.com/wp-content/uploads/2021/04/pic_001.jpg';

Future<void> _loadTestFonts() async {
  final loader = FontLoader('Roboto');
  for (final file in [
    'test/fonts/Roboto-Regular.ttf',
    'test/fonts/Roboto-Medium.ttf',
    'test/fonts/Roboto-Bold.ttf',
  ]) {
    final bytes = await File(file).readAsBytes();
    loader.addFont(Future.value(ByteData.view(bytes.buffer)));
  }
  await loader.load();
  final iconLoader = FontLoader('MaterialIcons');
  final iconBytes =
      await File('test/fonts/MaterialIcons-Regular.otf').readAsBytes();
  iconLoader.addFont(Future.value(ByteData.view(iconBytes.buffer)));
  await iconLoader.load();
}

/// Pumps until [finder] matches (or 4s of fake time), without
/// overshooting the 5s hero auto-advance timer.
Future<bool> _waitFor(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 40; i++) {
    if (finder.evaluate().isNotEmpty) return true;
    await tester.pump(const Duration(milliseconds: 100));
  }
  return finder.evaluate().isNotEmpty;
}

Future<void> _settleProbes(WidgetTester tester) async {
  await tester.runAsync(() async {
    await Future<void>.delayed(const Duration(milliseconds: 300));
  });
}

/// Flushes pending Entrance/timer work, then disposes the store
/// (its view-event timer must not outlive the test).
Future<void> _finish(WidgetTester tester, AppStore store) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 300));
  }
  await _settleProbes(tester);
  store.dispose();
}

// ---------------------------------------------------------------------------
// Home fakes
// ---------------------------------------------------------------------------

/// Fake source with scripted per-page Latest lists (1-based pages),
/// logging every latest() call so tests can assert exactly which
/// catalog pages were fetched. Other listings are minimal stubs.
class _V172HomeSource implements SourceClient {
  _V172HomeSource({
    required this.key,
    required this.origin,
    required this.isAdult,
    Map<int, List<ListItem>>? latestPages,
    List<ListItem>? popular,
  })  : _latestPages = latestPages ?? const {},
        _popular = popular ?? const [];

  @override
  final String key;
  @override
  final String origin;
  @override
  final bool isAdult;
  @override
  String get defaultType => 'Manga';

  final Map<int, List<ListItem>> _latestPages;
  final List<ListItem> _popular;

  /// 1-based Latest pages requested, in order.
  final List<int> requestedLatestPages = [];

  @override
  Future<List<ListItem>> latest({int page = 1}) async {
    requestedLatestPages.add(page);
    return _latestPages[page] ?? const [];
  }

  @override
  Future<List<ListItem>> popular() async => _popular;

  @override
  Future<List<ListItem>> completed({int page = 1}) async => const [];

  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async => const [];

  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async =>
      const [];

  @override
  Future<List<Genre>> genreList() async => [
        Genre(
          id: '$key--romance',
          name: 'Romance',
          slug: 'romance',
          partition: isAdult ? 'adult' : 'safe',
          isAdult: isAdult,
          slugsBySource: {key: 'romance'},
        ),
      ];

  @override
  Future<MangaDetail> detail(String detailUrl) async => MangaDetail(
        manga:
            makeManga(source: key, sourceUrl: detailUrl, title: 'Detail Title'),
        genres: const [],
        chapters: const [],
        author: '',
        synopsis: '',
        ratingCount: 0,
      );

  @override
  Future<List<String>> chapterPages(String chapterUrl, String mangaUrl) async =>
      [];
}

/// AppStore whose catalog is the fake sources (one per mode).
class _V172CatalogStore extends AppStore {
  final _V172HomeSource safeSource;
  final _V172HomeSource adultSource;

  _V172CatalogStore({required this.safeSource, required this.adultSource})
      : _fake = CatalogService(
          safeSources: [safeSource],
          adultSources: [adultSource],
        );

  final CatalogService _fake;

  @override
  CatalogService get catalog => _fake;
}

/// Same, but with several safe sources (for the two-source test).
class _TwoSafeSourceStore extends AppStore {
  final List<_V172HomeSource> safeSources;
  final _V172HomeSource adultSource;

  _TwoSafeSourceStore({required this.safeSources, required this.adultSource})
      : _fake = CatalogService(
          safeSources: safeSources,
          adultSources: [adultSource],
        );

  final CatalogService _fake;

  @override
  CatalogService get catalog => _fake;
}

ListItem _item(String origin, String slug, String title) => ListItem(
      url: '$origin/manga/$slug/',
      title: title,
      coverUrl: _coverListing,
      status: 'Ongoing',
      genres: const ['Romance'],
    );

/// [count] titles "$prefix001" .. "$prefixNNN" starting at [start]
/// (1-based), each with its own detail URL (hence its own manga key).
List<ListItem> _page(String origin, String prefix, int start, int count) =>
    List.generate(count, (i) {
      final n = start + i;
      final num = n.toString().padLeft(3, '0');
      return _item(origin, '$prefix-$num', '$prefix$num');
    });

// ---------------------------------------------------------------------------
// Browse fakes (pageFetch seam — see browse_v151_load_more_test.dart)
// ---------------------------------------------------------------------------

/// One scripted catalog page.
class _ScriptedPage {
  final List<Manga> items;
  final bool hasMore;
  const _ScriptedPage({
    required this.items,
    required this.hasMore,
  });
  static const empty = _ScriptedPage(items: [], hasMore: false);
}

/// Scripted page fetch (the BrowsePageFetch seam implementation).
class _ScriptedFetch {
  final Map<String, _ScriptedPage> scriptedPages;
  final List<({String? genre, int page})> calls = [];

  _ScriptedFetch({required this.scriptedPages});

  Future<({List<Manga> items, bool hasMore, bool partial})> call({
    required AppStore store,
    required int page,
    required String? genre,
  }) async {
    calls.add((genre: genre, page: page));
    final p = scriptedPages['${genre ?? ''}|$page'] ?? _ScriptedPage.empty;
    return (items: p.items, hasMore: p.hasMore, partial: false);
  }
}

/// CatalogService subclass used only for the genre list (the page
/// loads go through the pageFetch seam, never through browsePage()).
class _GenreOnlyCatalog extends CatalogService {
  final List<Genre> genreListResult;

  _GenreOnlyCatalog({required this.genreListResult});

  @override
  Future<List<Genre>> genres({bool adult = false}) async => genreListResult;

  @override
  Future<({List<Manga> items, int total})> browse({
    int page = 0,
    int limit = 48,
    String? genre,
    bool adult = false,
    bool? adultOnly,
    String? order,
    Genre? genreObj,
    Map<String, String>? genreSlugs,
    String cursorScope = 'default',
  }) async {
    throw StateError('browse() must go through the pageFetch seam');
  }

  @override
  Future<
      ({
        List<Manga> items,
        int total,
        bool hasMore,
        bool partial,
        List<String> failedSources,
      })> browsePage({
    int page = 0,
    int limit = 48,
    String? genre,
    bool adult = false,
    bool? adultOnly,
    String? order,
    Genre? genreObj,
    Map<String, String>? genreSlugs,
    String cursorScope = 'default',
  }) async {
    throw StateError('browsePage() must go through the pageFetch seam');
  }
}

/// AppStore whose catalog is the genre-only fake above.
class _ScriptedStore extends AppStore {
  final CatalogService _fake;

  _ScriptedStore(this._fake);

  @override
  CatalogService get catalog => _fake;
}

Manga _bTitle(String title) {
  final slug = title.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-');
  return Manga(
    id: 'katana--$slug',
    slug: slug,
    title: title,
    coverUrl: '',
    status: 'Ongoing',
    type: 'Manga',
    isAdult: false,
    genres: const [],
  );
}

List<Manga> _bNumbered(String prefix, int start, int count) => List.generate(
    count, (i) => _bTitle('$prefix${(start + i).toString().padLeft(3, '0')}'));

void main() {
  late Directory tmpDocs;

  setUpAll(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null,
    );
    WakelockPlusPlatformInterface.instance = _FakeWakelock();
    await _loadTestFonts();
    tmpDocs = await Directory.systemTemp.createTemp('xcomix-v172-');
    PathProviderPlatform.instance = _FakePathProvider(tmpDocs.path);
    await DownloadManager.instance.init();

    final manhuahot =
        await File('test/fixtures/hero_manhuahot_full.jpg').readAsBytes();
    ImageScraper.instance.testClient = _FixtureImageClient({
      _coverFull: manhuahot,
      _coverListing: manhuahot,
    });
  });

  tearDownAll(() {
    ImageScraper.instance.testClient = null;
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    clearHomeModeCacheForTest();
  });

  Future<void> pumpHome(WidgetTester tester, AppStore store) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: Scaffold(body: HomeScreen(onGoBrowse: () {})),
        ),
      ),
    );
  }

  _V172HomeSource safeSource({
    Map<int, List<ListItem>>? latestPages,
    List<ListItem>? popular,
  }) =>
      _V172HomeSource(
        key: 'manhuahot',
        origin: 'https://manhuahot.com',
        isAdult: false,
        latestPages: latestPages,
        popular: popular ??
            [
              _item('https://manhuahot.com', 'pop-a', 'Pop A'),
              _item('https://manhuahot.com', 'pop-b', 'Pop B'),
            ],
      );

  _V172HomeSource adultSource() => _V172HomeSource(
        key: 'hentaifox',
        origin: 'https://hentaifox.com',
        isAdult: true,
      );

  Future<_V172CatalogStore> pumpHomeWith(
    WidgetTester tester,
    _V172HomeSource safe, {
    _V172HomeSource? adult,
  }) async {
    final store = _V172CatalogStore(
        safeSource: safe, adultSource: adult ?? adultSource());
    await store.init();
    await _settleProbes(tester);
    await pumpHome(tester, store);
    return store;
  }

  /// Scrolls the Home list until [title] is visible (reaching the
  /// bottom fires _loadMore on the way). Lazy lists dispose
  /// off-screen cards, so uniqueness assertions must run while the
  /// title is scrolled into view — never on a far-off-screen item.
  /// NOTE: scrollUntilVisible only ever drags DOWN; a title ABOVE the
  /// current position needs [up] (drag up) instead.
  Future<void> scrollToTitle(WidgetTester tester, String title,
      {bool up = false}) async {
    final step = up ? const Offset(0, 500) : const Offset(0, -500);
    for (var i = 0; i < 60; i++) {
      if (find.text(title).evaluate().isNotEmpty) return;
      await tester.drag(find.byType(Scrollable).first, step);
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(await _waitFor(tester, find.text(title)), isTrue,
        reason: '$title must appear after scrolling');
  }

  group('Home Latest dedup (v1.7.2)', () {
    testWidgets(
        'load-more with overlapping source pages shows each '
        'title once', (tester) async {
      // Site behaviour, measured live: the next Latest page repeats
      // titles from the previous one (ManhuaHot p2 ends with p1's
      // first titles; HentaiFox p2 starts inside p1's range).
      const origin = 'https://manhuahot.com';
      final safe = safeSource(latestPages: {
        1: _page(origin, 'L', 1, 48),
        2: [..._page(origin, 'L', 39, 10), ..._page(origin, 'N', 1, 38)],
        3: _page(origin, 'N', 39, 48),
      });
      final store = await pumpHomeWith(tester, safe);
      expect(await _waitFor(tester, find.text('L001')), isTrue,
          reason: 'initial Latest page must render');

      await scrollToTitle(tester, 'N001');

      // The first load-more fetched catalog page 1 exactly once.
      // Prefix form: later scrolls in this test may legitimately
      // fire further loads; the invariant is no page is ever
      // re-fetched (the old `_offset ~/ 48` arithmetic re-requested
      // a page whenever one came back short).
      final requested1 = safe.requestedLatestPages;
      expect(requested1.take(2).toList(), [1, 2],
          reason: 'initial load + first load-more fetch pages 1, 2');
      expect(requested1.toSet().length, requested1.length,
          reason: 'no catalog page is ever fetched twice');

      // The 10 repeated titles appear exactly once, the 38 new ones
      // are there, and the next page was NOT fetched yet. Each
      // uniqueness check runs while that title is scrolled into view
      // (lazy lists dispose off-screen cards).
      await scrollToTitle(tester, 'N038');
      expect(find.text('N038'), findsOneWidget);
      await scrollToTitle(tester, 'L039', up: true);
      expect(find.text('L039'), findsOneWidget,
          reason: 'L039 repeats on source page 2 — must show once');
      await scrollToTitle(tester, 'L048');
      expect(find.text('L048'), findsOneWidget);
      await _finish(tester, store);
    }, timeout: const Timeout(Duration(minutes: 2)));

    testWidgets('same title from two sources still shows twice',
        (tester) async {
      // Same title, different source => different manga key
      // (katana--x vs manganato--x) => both cards must show.
      ListItem shared(String origin, String slug) =>
          _item(origin, slug, 'Shared Title');
      final katana = _V172HomeSource(
        key: 'katana',
        origin: 'https://mangakatana.com',
        isAdult: false,
        latestPages: {
          1: [
            shared('https://mangakatana.com', 'shared-title'),
            ..._page('https://mangakatana.com', 'K', 1, 47),
          ],
        },
        popular: [_item('https://mangakatana.com', 'pop-a', 'Pop A')],
      );
      final manganato = _V172HomeSource(
        key: 'manganato',
        origin: 'https://www.manganato.gg',
        isAdult: false,
        latestPages: {
          1: [
            shared('https://www.manganato.gg', 'shared-title'),
            ..._page('https://www.manganato.gg', 'M', 1, 47),
          ],
        },
        popular: [_item('https://www.manganato.gg', 'pop-b', 'Pop B')],
      );
      final store = _TwoSafeSourceStore(
          safeSources: [katana, manganato], adultSource: adultSource());
      await store.init();
      await _settleProbes(tester);
      await pumpHome(tester, store);
      expect(await _waitFor(tester, find.text('Shared Title')), isTrue);
      // Hero is all-trending (Pop B, v1.8.7); both Latest grid
      // copies of Shared Title show.
      expect(find.text('Shared Title'), findsNWidgets(2),
          reason: 'same title from katana AND manganato must both show');
      await _finish(tester, store);
    }, timeout: const Timeout(Duration(minutes: 2)));

    testWidgets(
        'a page of pure duplicates advances to the next '
        'catalog page and appends new items', (tester) async {
      const origin = 'https://manhuahot.com';
      final safe = safeSource(latestPages: {
        1: _page(origin, 'L', 1, 48),
        2: _page(origin, 'L', 1, 48),
        3: _page(origin, 'N', 1, 48),
      });
      final store = await pumpHomeWith(tester, safe);
      expect(await _waitFor(tester, find.text('L001')), isTrue);
      await scrollToTitle(tester, 'N001');
      // Page 2 contributed nothing new, so the first load-more kept
      // fetching (bounded) and page 3's titles landed instead of an
      // empty page. Prefix form: later scrolls may legitimately fire
      // further loads; the invariant is no page is ever re-fetched.
      final requested3 = safe.requestedLatestPages;
      expect(requested3.take(3).toList(), [1, 2, 3],
          reason: 'pure-duplicate page 2 must advance to page 3');
      expect(requested3.toSet().length, requested3.length,
          reason: 'no catalog page is ever fetched twice');
      await scrollToTitle(tester, 'N048');
      expect(find.text('N048'), findsOneWidget);
      await scrollToTitle(tester, 'L001', up: true);
      expect(find.text('L001'), findsOneWidget,
          reason: 'page 2 repeats all of page 1 — must show once');
      await _finish(tester, store);
    }, timeout: const Timeout(Duration(minutes: 2)));

    testWidgets(
        'offset arithmetic: a page yielding few new items '
        'does not re-fetch', (tester) async {
      // Page 2 is FULL (48 raw) but only 2 titles are new — the old
      // `_offset ~/ 48` arithmetic (on raw counts) would re-request
      // a page here; the explicit next-page tracking must not.
      const origin = 'https://manhuahot.com';
      final safe = safeSource(latestPages: {
        1: _page(origin, 'L', 1, 48),
        2: [..._page(origin, 'L', 1, 46), ..._page(origin, 'N', 1, 2)],
        3: _page(origin, 'N', 3, 48),
        4: _page(origin, 'N', 51, 48),
      });
      final store = await pumpHomeWith(tester, safe);
      expect(await _waitFor(tester, find.text('L001')), isTrue);
      await scrollToTitle(tester, 'N001');
      expect(find.text('N001'), findsOneWidget);
      // Scrolling to N002 sits at the bottom of the 50-item list,
      // so the second load-more fires on the way: it must fetch the
      // NEXT catalog page, never re-fetch page 1.
      await scrollToTitle(tester, 'N002');
      expect(find.text('N002'), findsOneWidget);
      await scrollToTitle(tester, 'N003');
      expect(find.text('N003'), findsOneWidget);
      expect(safe.requestedLatestPages, [1, 2, 3],
          reason: 'two load-mores fetch catalog pages 1 then 2');
      expect(safe.requestedLatestPages.where((p) => p == 2).length, 1,
          reason: 'catalog page 1 must be fetched exactly once');
      await scrollToTitle(tester, 'L046', up: true);
      expect(find.text('L046'), findsOneWidget,
          reason: 'the 46 repeated titles must still show once');
      await _finish(tester, store);
    }, timeout: const Timeout(Duration(minutes: 2)));
  });

  group('Browse dedup (v1.7.2)', () {
    Widget shell(Widget child) {
      return MaterialApp(
        theme: XcomixTheme.themeFor(false),
        home: Scaffold(
          appBar: AppBar(
            backgroundColor: Colors.transparent,
            elevation: 0,
            title: const Text('Browse'),
          ),
          body: child,
        ),
      );
    }

    Future<(_ScriptedStore, _ScriptedFetch)> pumpBrowse(
      WidgetTester tester, {
      required Map<String, _ScriptedPage> pages,
    }) async {
      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final fetch = _ScriptedFetch(scriptedPages: pages);
      final store = _ScriptedStore(_GenreOnlyCatalog(genreListResult: []));
      await store.init();
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      await tester.pumpWidget(
        ChangeNotifierProvider<AppStore>.value(
          value: store,
          child: shell(BrowseScreen(pageFetch: fetch.call)),
        ),
      );
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      await tester.pump(const Duration(seconds: 1));
      return (store, fetch);
    }

    Future<void> settleStore(WidgetTester tester, AppStore store) async {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(seconds: 2));
      });
      await tester.pump(const Duration(seconds: 6));
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      store.dispose();
    }

    /// Scrolls the Browse grid until [title] is visible. Same rules as
    /// the Home helper: scrollUntilVisible only drags down, so a title
    /// above the current position needs [up].
    Future<void> browseScrollTo(WidgetTester tester, String title,
        {bool up = false}) async {
      final step = up ? const Offset(0, 500) : const Offset(0, -500);
      for (var i = 0; i < 60; i++) {
        if (find.text(title).evaluate().isNotEmpty) return;
        await tester.drag(find.byType(Scrollable).first, step);
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(await _waitFor(tester, find.text(title)), isTrue,
          reason: '$title must appear after scrolling');
    }

    testWidgets('load-more with overlapping pages shows each title once',
        (tester) async {
      // Same site behaviour as Home Latest: the next catalog page
      // repeats titles from the previous one. The genre fill-up
      // buffers have the same exposure (a source's next page repeats
      // titles its previous page already served).
      final pages = <String, _ScriptedPage>{
        '|0': _ScriptedPage(items: _bNumbered('B', 1, 48), hasMore: true),
        '|1': _ScriptedPage(items: [
          ..._bNumbered('B', 39, 10),
          ..._bNumbered('C', 1, 38),
        ], hasMore: true),
        '|2': _ScriptedPage(items: _bNumbered('C', 39, 48), hasMore: true),
      };
      final (store, fetch) = await pumpBrowse(tester, pages: pages);
      expect(find.text('B001'), findsOneWidget);
      expect(
        fetch.calls.where((c) => c.genre == null).map((c) => c.page).toList(),
        [0],
        reason: 'initial load fetches page 0 only (48 items fill the page)',
      );

      await browseScrollTo(tester, 'C001');
      expect(find.text('C001'), findsOneWidget);
      // Load-more fetched page 1, then backfilled page 2 to fill the
      // page with new titles. Prefix form: later scrolls may
      // legitimately fire further loads; the invariant is no page is
      // ever re-fetched.
      final pages5 =
          fetch.calls.where((c) => c.genre == null).map((c) => c.page).toList();
      expect(pages5.take(3).toList(), [0, 1, 2],
          reason: 'load-more fetched page 1, then backfilled page 2');
      expect(pages5.toSet().length, pages5.length,
          reason: 'no catalog page is ever fetched twice');

      // The 10 repeated titles appear exactly once; the backfill
      // loop fetched page 2 to fill the page with new titles. Each
      // uniqueness check runs while that title is scrolled into view
      // (lazy grids dispose off-screen cards).
      await browseScrollTo(tester, 'C038');
      expect(find.text('C038'), findsOneWidget);
      await browseScrollTo(tester, 'C086');
      expect(find.text('C086'), findsOneWidget);
      await browseScrollTo(tester, 'B039', up: true);
      expect(find.text('B039'), findsOneWidget,
          reason: 'B039 repeats on catalog page 1 — must show once');
      await settleStore(tester, store);
    }, timeout: const Timeout(Duration(minutes: 2)));

    testWidgets(
        'backfill fills a page of pure duplicates from the '
        'next catalog page', (tester) async {
      final pages = <String, _ScriptedPage>{
        '|0': _ScriptedPage(items: _bNumbered('B', 1, 48), hasMore: true),
        '|1': _ScriptedPage(items: _bNumbered('B', 1, 48), hasMore: true),
        '|2': _ScriptedPage(items: _bNumbered('C', 1, 48), hasMore: true),
      };
      final (store, fetch) = await pumpBrowse(tester, pages: pages);
      expect(find.text('B001'), findsOneWidget);

      await browseScrollTo(tester, 'C001');
      expect(find.text('C001'), findsOneWidget);
      // Page 1 contributed nothing new, so the backfill loop fetched
      // page 2 instead of showing an empty page. Prefix form: later
      // scrolls may legitimately fire further loads; the invariant is
      // no page is ever re-fetched.
      final pages6 =
          fetch.calls.where((c) => c.genre == null).map((c) => c.page).toList();
      expect(pages6.take(3).toList(), [0, 1, 2],
          reason: 'pure-duplicate page 1 must backfill from page 2');
      expect(pages6.toSet().length, pages6.length,
          reason: 'no catalog page is ever fetched twice');
      await browseScrollTo(tester, 'C048');
      expect(find.text('C048'), findsOneWidget);
      await browseScrollTo(tester, 'B001', up: true);
      expect(find.text('B001'), findsOneWidget,
          reason: 'page 1 repeats all of page 0 — must show once');
      await settleStore(tester, store);
    }, timeout: const Timeout(Duration(minutes: 2)));
  });
}
