// v1.7.4 — Instant mode switch, double-back-to-exit, launch splash.
//
// USER VERDICTS (2026-12-03 ~01:30):
// (1) the mode-switch loading screen is "very bad like very bad" —
//     REMOVED. Switches are instant again, like v1.7.2: the mode
//     flips at once (see [switchModeInstantly]) and the target mode's
//     Home sections warm up silently in the background
//     ([precacheHomeMode]) — no screen, no forced wait, no tips.
//     The 18+ confirmation dialogs run first and are unchanged.
// (2) "app close in single back CLIK" — a single back press on the
//     root screen must NOT close the app: the first press shows a
//     "Press back again to exit" hint, the second within ~2 s exits
//     (see [DoubleBackToExit]). Inner screens pop normally.
// (3) "why is there no screen when the app open like other app like
//     an splash screen or loading whatever that is" — a launch splash
//     (see [SplashScreen]): logo + loading indicator on the dark
//     brand background while the store initializes; the native launch
//     background shows the same logo before the first Flutter frame.
//
// Harness: Home half follows v172_latest_duplicates_test.dart (fake
// path provider + wakelock + fonts + fixture covers + fake catalog
// sources). The two catalog regression tests and the two precache
// tests are carried over from v1.7.3 unchanged — the catalog fixes
// and the silent preload they cover are still the behaviour.
//
// Run with: flutter test test/v174_instant_switch_back_splash_test.dart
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
import 'package:xcomix/adult_confirm_dialog.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/double_back_exit.dart';
import 'package:xcomix/downloads.dart';
import 'package:xcomix/fx.dart';
import 'package:xcomix/image_scraper.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/home.dart';
import 'package:xcomix/screens/splash.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

// ---------------------------------------------------------------------------
// Shared harness bits (from v172/v173)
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

/// Fake source with scripted per-page Latest lists (1-based pages).
/// [throwOnLatest] makes latest() throw, for the preload-failure
/// paths (the other listings stay healthy).
class _V174Source implements SourceClient {
  _V174Source({
    required this.key,
    required this.origin,
    required this.isAdult,
    Map<int, List<ListItem>>? latestPages,
    List<ListItem>? popular,
    Map<int, List<ListItem>>? browseGenrePages,
  })  : _latestPages = latestPages ?? const {},
        _popular = popular ?? const [],
        _browseGenrePages = browseGenrePages ?? const {};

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

  /// Scripted browseGenre pages (1-based); absent page = empty.
  final Map<int, List<ListItem>> _browseGenrePages;

  bool throwOnLatest = false;

  @override
  Future<List<ListItem>> latest({int page = 1}) async {
    if (throwOnLatest) throw StateError('fake latest failure');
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
      _browseGenrePages[page] ?? const [];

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
class _V174CatalogStore extends AppStore {
  final _V174Source safeSource;
  final _V174Source adultSource;

  _V174CatalogStore({required this.safeSource, required this.adultSource})
      : _fake = CatalogService(
          safeSources: [safeSource],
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
    tmpDocs = await Directory.systemTemp.createTemp('xcomix-v174-');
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

  _V174Source safeSource() => _V174Source(
        key: 'manhuahot',
        origin: 'https://manhuahot.com',
        isAdult: false,
        latestPages: {
          1: _page('https://manhuahot.com', 'S', 1, 10),
        },
        popular: [
          _item('https://manhuahot.com', 'pop-a', 'Pop A'),
          _item('https://manhuahot.com', 'pop-b', 'Pop B'),
        ],
      );

  _V174Source adultSource() => _V174Source(
        key: 'hentaifox',
        origin: 'https://hentaifox.com',
        isAdult: true,
        latestPages: {
          1: _page('https://hentaifox.com', 'A', 1, 10),
        },
        popular: [
          _item('https://hentaifox.com', 'pop-c', 'Pop C'),
        ],
        browseGenrePages: {
          1: [_item('https://hentaifox.com', 'rom-c', 'Rom C')],
        },
      );

  Future<_V174CatalogStore> pumpHomeWith(
    WidgetTester tester, {
    _V174Source? safe,
    _V174Source? adult,
  }) async {
    final store = _V174CatalogStore(
        safeSource: safe ?? safeSource(), adultSource: adult ?? adultSource());
    await store.init();
    await _settleProbes(tester);
    await pumpHome(tester, store);
    return store;
  }

  /// Opens the shared 18+ confirm from Home's context (the way the
  /// header pill does it since v1.7.6 removed the Home-top pills)
  /// and returns the pending result. The caller taps a dialog button
  /// and then awaits the future.
  Future<bool> openAdultConfirm(WidgetTester tester) {
    final ctx = tester.element(find.byType(HomeScreen));
    return showAdultConfirmDialog(ctx);
  }

  /// Drives the mode flip the way the app now does it (v1.7.6): the
  /// Home-top pills are gone, so the flip runs through the shared
  /// 18+ confirm dialog + switchModeInstantly — exactly what the
  /// header pill's _confirmAdultToggle does. Turning off needs no
  /// confirmation — an immediate flip.
  Future<void> switchTo(WidgetTester tester, AppStore store,
      {required bool adult, required String firstTitle}) async {
    if (adult) {
      final pending = openAdultConfirm(tester);
      await tester.pump();
      expect(find.text('Enable 18+ content?'), findsOneWidget,
          reason: 'the 18+ confirm still precedes the switch');
      await tester.tap(find.text("I'm 18+"));
      await tester.pump();
      expect(await pending, isTrue);
      await switchModeInstantly(store, ContentMode.adult);
      await tester.pump();
    } else {
      await switchModeInstantly(store, ContentMode.safe);
      await tester.pump();
    }
    expect(await _waitFor(tester, find.text(firstTitle)), isTrue,
        reason: 'target mode Home must arrive');
    expect(store.adult, adult);
  }

  group('Catalog fixes carried over (v1.7.3)', () {
    test('genre fill-up never repeats a manga key across rounds', () async {
      // A source whose genre pages repeat the same items (overlapping
      // pages are real — v1.7.2) used to fill the page with copies:
      // the fill-up merged each round into `collected` without
      // checking keys it had already handed out. Home's Trending
      // Romance rendered the same title twice in one carousel and
      // the shared Hero tag threw on any route push from Home.
      final same = [
        _item('https://manhuahot.com', 'dup-1', 'Dup One'),
        _item('https://manhuahot.com', 'dup-2', 'Dup Two'),
      ];
      final source = _V174Source(
        key: 'manhuahot',
        origin: 'https://manhuahot.com',
        isAdult: false,
        browseGenrePages: {1: same, 2: same, 3: same},
      );
      final catalog = CatalogService(
        safeSources: [source],
        adultSources: const [],
      );
      final r = await catalog.browsePage(
        page: 0,
        limit: 24,
        genre: 'romance',
        adult: false,
      );
      final keys = r.items.map((m) => m.id).toList();
      expect(keys.toSet().length, keys.length,
          reason: 'no manga key twice in one browse page');
      expect(keys, ['manhuahot--dup-1', 'manhuahot--dup-2']);
    });

    test(
        'genre fill-up backfills from buffered leftovers when a '
        'round adds only repeats', () async {
      // The dedup above creates a second gap: a merge round whose
      // first items are repeats adds FEWER fresh titles than the
      // page still needs, while the buffers still hold fresh ones
      // behind them. The old loop broke out ("nothing left to
      // fetch") and returned a short page — live Anal came back 46
      // instead of 48. It must loop back and merge the leftovers.
      final source = _V174Source(
        key: 'manhuahot',
        origin: 'https://manhuahot.com',
        isAdult: false,
        browseGenrePages: {
          1: [
            _item('https://manhuahot.com', 'a', 'A'),
            _item('https://manhuahot.com', 'b', 'B'),
          ],
          // Page 2 starts with the page-1 overlap, then fresh titles.
          2: [
            _item('https://manhuahot.com', 'a', 'A'),
            _item('https://manhuahot.com', 'b', 'B'),
            _item('https://manhuahot.com', 'c', 'C'),
            _item('https://manhuahot.com', 'd', 'D'),
          ],
        },
      );
      final catalog = CatalogService(
        safeSources: [source],
        adultSources: const [],
      );
      final r = await catalog.browsePage(
        page: 0,
        limit: 4,
        genre: 'romance',
        adult: false,
      );
      expect(
        r.items.map((m) => m.id).toList(),
        ['manhuahot--a', 'manhuahot--b', 'manhuahot--c', 'manhuahot--d'],
        reason: 'the page must fill with fresh titles from the buffers',
      );
    });
  });

  group('Silent preload still works (v1.7.3, now without a screen)', () {
    testWidgets('precached mode restores instantly with no skeleton',
        (tester) async {
      final store = await pumpHomeWith(tester);
      expect(await _waitFor(tester, find.text('S001')), isTrue);

      // Preload the target mode directly, then flip: Home must show
      // the adult titles on the first frame after the flip.
      expect(await precacheHomeMode(store.catalog, true), isTrue);
      await store.setMode(ContentMode.adult);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('A001'), findsWidgets); // hero + Latest grid
      expect(find.byType(ShimmerBox), findsNothing);
      await _finish(tester, store);
    }, timeout: const Timeout(Duration(minutes: 2)));

    testWidgets('failed precache returns false and keeps the old cache',
        (tester) async {
      final adult = adultSource();
      final store = await pumpHomeWith(tester, adult: adult);
      expect(await _waitFor(tester, find.text('S001')), isTrue);
      expect(await precacheHomeMode(store.catalog, true), isTrue);

      adult.throwOnLatest = true;
      // v1.8.4 Latest retries a failing source after a short
      // backoff; pump fake time while the precache runs.
      final failedPrecache = precacheHomeMode(store.catalog, true);
      await tester.pump(const Duration(seconds: 2));
      expect(await failedPrecache, isFalse,
          reason: 'a throwing latest() must report failure');
      await store.setMode(ContentMode.adult);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('A001'), findsWidgets,
          reason: 'the older cached data survives a failed refresh');
      await _finish(tester, store);
    }, timeout: const Timeout(Duration(minutes: 2)));
  });

  group('Instant mode switch (v1.7.4)', () {
    testWidgets(
        '18+ confirm flips the mode immediately with no '
        'loading screen', (tester) async {
      final store = await pumpHomeWith(tester);
      expect(await _waitFor(tester, find.text('S001')), isTrue,
          reason: 'safe Home must load first');

      final pending = openAdultConfirm(tester);
      await tester.pump();
      expect(find.text('Enable 18+ content?'), findsOneWidget);
      expect(find.text('Switching to 18+ mode'), findsNothing,
          reason: 'no loading screen before the confirm either');

      await tester.tap(find.text("I'm 18+"));
      await tester.pump();
      expect(await pending, isTrue);
      await switchModeInstantly(store, ContentMode.adult);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Switching to 18+ mode'), findsNothing,
          reason: 'the loading screen must never appear');
      expect(find.byType(CircularProgressIndicator), findsNothing,
          reason: 'no loading-screen spinner either');
      expect(await _waitFor(tester, find.text('A001')), isTrue,
          reason: 'adult Home arrives with the silently preloaded data');
      expect(store.adult, isTrue);
      expect(find.text('Switching to 18+ mode'), findsNothing);
      expect(find.byType(ShimmerBox), findsNothing,
          reason: 'no skeleton flash on entry');
      expect(find.text('S001'), findsNothing,
          reason: 'safe titles must not show in adult mode');
      await _finish(tester, store);
    }, timeout: const Timeout(Duration(minutes: 2)));

    testWidgets('switch back to Safe is instant too', (tester) async {
      final store = await pumpHomeWith(tester);
      expect(await _waitFor(tester, find.text('S001')), isTrue);
      await switchTo(tester, store, adult: true, firstTitle: 'A001');

      // Turning off needs no confirmation — immediate flip.
      await switchModeInstantly(store, ContentMode.safe);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Switching to Safe mode'), findsNothing,
          reason: 'the loading screen must never appear');
      expect(await _waitFor(tester, find.text('S001')), isTrue,
          reason: 'safe Home arrives again');
      expect(store.adult, isFalse);
      expect(find.text('A001'), findsNothing,
          reason: 'adult titles must not show in safe mode');
      await _finish(tester, store);
    }, timeout: const Timeout(Duration(minutes: 2)));

    testWidgets('switch enters the mode even when the preload fails',
        (tester) async {
      final adult = adultSource()..throwOnLatest = true;
      final store = await pumpHomeWith(tester, adult: adult);
      expect(await _waitFor(tester, find.text('S001')), isTrue);

      final pending = openAdultConfirm(tester);
      await tester.pump();
      await tester.tap(find.text("I'm 18+"));
      await tester.pump();
      expect(await pending, isTrue);
      await switchModeInstantly(store, ContentMode.adult);
      await tester.pump();
      expect(find.text('Switching to 18+ mode'), findsNothing,
          reason: 'the loading screen must never appear');
      // Latest failed but Trending Romance loaded: partial failure
      // is invisible (v1.8.5) — clean content, no error banner.
      expect(await _waitFor(tester, find.text('Rom C')), isTrue,
          reason: 'working rails still show');
      expect(find.text('Retry'), findsNothing);
      expect(store.adult, isTrue,
          reason: 'a failed preload still enters the mode');
      await _finish(tester, store);
    }, timeout: const Timeout(Duration(minutes: 2)));

    testWidgets(
        'a title repeated across Home sections does not break '
        'the instant switch (duplicate hero tags)', (tester) async {
      // REGRESSION (v1.7.3): Home renders the same title in several
      // sections (Latest + Popular here), and every card used to
      // share the Hero tag 'cover-<id>'. Pushing ANY route from such
      // a Home throws "multiple heroes share the same tag" in debug.
      // Section-scoped tags ('cover-<id>-latest' / '-popular') must
      // keep the switch clean — now with no pushed route at all.
      final dup = _item('https://manhuahot.com', 'dup-1', 'Dup One');
      final safe = _V174Source(
        key: 'manhuahot',
        origin: 'https://manhuahot.com',
        isAdult: false,
        latestPages: {
          1: [dup, ..._page('https://manhuahot.com', 'S', 2, 9)],
        },
        popular: [
          dup,
          _item('https://manhuahot.com', 'pop-b', 'Pop B'),
        ],
      );
      final store = await pumpHomeWith(tester, safe: safe);
      expect(await _waitFor(tester, find.text('Dup One')), isTrue,
          reason: 'safe Home must load first');
      expect(find.text('Dup One').evaluate().length, greaterThanOrEqualTo(2),
          reason: 'the same title must actually render in two sections');

      await switchTo(tester, store, adult: true, firstTitle: 'A001');
      expect(tester.takeException(), isNull,
          reason: 'the switch must not throw a duplicate-hero error');
      await _finish(tester, store);
    }, timeout: const Timeout(Duration(minutes: 2)));

    testWidgets(
        'switchModeInstantly is a no-op when already in the '
        'target mode', (tester) async {
      final store = await pumpHomeWith(tester);
      expect(await _waitFor(tester, find.text('S001')), isTrue);
      expect(store.adult, isFalse);
      await switchModeInstantly(store, ContentMode.safe);
      await tester.pump();
      expect(store.adult, isFalse);
      expect(find.text('S001'), findsWidgets,
          reason: 'nothing changes on a no-op switch');
      await _finish(tester, store);
    }, timeout: const Timeout(Duration(minutes: 2)));
  });

  group('Double-back-to-exit (v1.7.4)', () {
    Future<void> pumpGuard(WidgetTester tester, VoidCallback onExit,
        {Duration window = const Duration(seconds: 2)}) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DoubleBackToExit(
              window: window,
              onExit: onExit,
              child: const Text('home'),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets('first back shows the hint and stays in the app',
        (tester) async {
      var exits = 0;
      await pumpGuard(tester, () => exits++);
      expect(find.text('home'), findsOneWidget);

      // Drive the system back button through the binding, as the
      // v1.7.3 back-swallowing test did.
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(find.text('Press back again to exit'), findsOneWidget,
          reason: 'the hint appears on the first press');
      expect(exits, 0, reason: 'a single press must not exit');
      expect(find.text('home'), findsOneWidget,
          reason: 'the app stays on the root screen');
    }, timeout: const Timeout(Duration(minutes: 2)));

    testWidgets('second back within the window exits', (tester) async {
      var exits = 0;
      await pumpGuard(tester, () => exits++);

      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(exits, 0);
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(exits, 1, reason: 'the second press inside 2 s exits');
    }, timeout: const Timeout(Duration(minutes: 2)));

    testWidgets(
        'second back after the window shows the hint again '
        'and does not exit', (tester) async {
      var exits = 0;
      await pumpGuard(tester, () => exits++);

      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(find.text('Press back again to exit'), findsOneWidget);
      // Real time passes the 2 s window (DateTime.now is wall-clock,
      // not fake time), so the next press counts as a fresh first.
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 2100));
      });
      await tester.pump();
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(exits, 0, reason: 'a press after the window must not exit');
      expect(find.text('Press back again to exit'), findsOneWidget,
          reason: 'the hint shows again for the fresh first press');
    }, timeout: const Timeout(Duration(minutes: 2)));
  });

  group('Launch splash (v1.7.4)', () {
    testWidgets(
        'shows the logo, wordmark and loading indicator on '
        'the dark brand background', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: SplashScreen()),
      );
      await tester.pump();

      final logo = find.byWidgetPredicate((w) =>
          w is Image &&
          w.image is AssetImage &&
          (w.image as AssetImage).assetName == 'assets/logo.png');
      expect(logo, findsOneWidget, reason: 'the XCOMIX logo shows');
      expect(find.bySemanticsLabel('Omvera'), findsOneWidget, reason: 'the wordmark shows');
      expect(find.byType(CircularProgressIndicator), findsOneWidget,
          reason: 'a loading indicator shows');
      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
      expect(scaffold.backgroundColor, XcomixTheme.background,
          reason: 'dark brand background, never white');
    }, timeout: const Timeout(Duration(minutes: 2)));
  });
}
