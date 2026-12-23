// Stuck-load timeout tests (v1.4.7, Issue 1).
//
// User report (2026-11-09): "Some manga chapters are still not loading
// at all it's stuck on skeleton loading." The evidence screenshot is
// the READER shimmer (top bar + huge middle panel + bottom bar) —
// that load got its 60s deadline in v1.4.3 — but the audit for this
// issue found the SAME unbounded wait on every other screen that
// shows a skeleton:
//
// - DetailScreen._load awaited catalog.detail() with NO deadline.
//   Each source fetch is 40s-bounded, but the catalog stacks them —
//   primary 40s + (unhealthy source) up to 3 fallback searches at
//   40s each + fallback detail, or the title-resolution path, or
//   Manganato's paginated chapter API — so a stalled title could sit
//   on the skeleton for several minutes. The chapter LIST lives on
//   this screen, so "chapters not loading" is experienced here.
// - BrowseScreen._load / _loadMore, SearchScreen._search and
//   HomeScreen._reload / _loadMore awaited catalog calls with no
//   overall deadline either (each call is only emergently bounded by
//   the per-fetch 40s timeout).
// - ReaderScreen._ensureChapterList (background detail fetch),
//   _refreshPages and _warmNextChapter likewise had no deadline.
//
// Every one of those loads now has a 60s deadline (the same deadline
// the reader's chapter load uses) and an error state with Retry —
// except the detail screen, whose deadline is 90s since v1.7.1 (a
// failed load now falls back to the saved chapter list, so a longer
// wait buys a fresh load instead of showing the saved copy sooner).
//
// What this verifies, with fake sources whose fetches NEVER complete
// (the stall, not a fast failure):
// 1. Detail: shimmer while loading, still shimmer just before the
//    deadline, then the error state ("Could not load this title." +
//    "Loading timed out. Please try again." + Retry) and no shimmer.
//    The error state is also goldened at true phone width (390x844).
// 2. Browse: same shape — "Could not load titles." + Retry.
//    (v1.5.1: the catalog's 50 s per-source budget abandons a
//    stalled source first, so the error comes via
//    CatalogUnavailableException with no detail line — the screen's
//    60 s "Loading timed out. Please try again." copy is no longer
//    the path for browse stalls. Intent unchanged: error + Retry,
//    never infinite shimmer, surfacing at ~50 s instead of 60 s.)
// 3. Search: same shape — "Search failed. Check your connection."
//    + Retry.
// 4. Home: same shape — "Could not load the catalog. Check your
//    connection." + Retry.
// 5. Reader: a stalled _ensureChapterList (empty chapter list +
//    never-resolving detail) does NOT strand the reader — the chapter
//    itself still loads and the shimmer clears.
//
// Harness mirrors test/reader_load_timeout_test.dart (fake path
// provider so DownloadManager reads/writes inside a temp dir, fake
// wakelock, mocked secure-storage channel — an unmocked read NEVER
// completes in tests — and the real DNS probe settled via runAsync)
// plus the font loading from test/detail_screen_test.dart (the
// golden needs real Roboto).
//
// Run with: flutter test test/stuck_load_timeout_test.dart
// Regenerate the golden with: flutter test --update-goldens
//   test/stuck_load_timeout_test.dart
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus_platform_interface/wakelock_plus_platform_interface.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/downloads.dart';
import 'package:xcomix/fx.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/browse.dart';
import 'package:xcomix/screens/detail.dart';
import 'package:xcomix/screens/home.dart';
import 'package:xcomix/screens/reader.dart';
import 'package:xcomix/screens/search.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

// ---------------------------------------------------------------------------
// Fakes
// ---------------------------------------------------------------------------

/// A source whose fetches NEVER complete — the stall, not a fast
/// failure. The screen's deadline (not the source) must end it.
class _StalledSource implements SourceClient {
  @override
  String get key => 'katana';
  @override
  String get origin => 'https://stalled-unreachable.invalid';
  @override
  bool get isAdult => false;
  @override
  String get defaultType => 'Manga';

  @override
  Future<List<ListItem>> latest({int page = 1}) =>
      Completer<List<ListItem>>().future;
  @override
  Future<List<ListItem>> popular() => Completer<List<ListItem>>().future;
  @override
  Future<List<ListItem>> completed({int page = 1}) =>
      Completer<List<ListItem>>().future;
  @override
  Future<List<ListItem>> search(String q, {int page = 1}) =>
      Completer<List<ListItem>>().future;
  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) =>
      Completer<List<ListItem>>().future;
  @override
  Future<List<Genre>> genreList() => Completer<List<Genre>>().future;
  @override
  Future<MangaDetail> detail(String detailUrl) =>
      Completer<MangaDetail>().future;
  @override
  Future<List<String>> chapterPages(String chapterUrl, String mangaUrl) =>
      Completer<List<String>>().future;
}

/// A source whose detail NEVER completes but whose chapter pages
/// return immediately: the reader's background chapter-list fetch
/// stalls while the chapter itself is fast.
class _StalledDetailFastPagesSource implements SourceClient {
  final String pagePath;
  _StalledDetailFastPagesSource(this.pagePath);

  @override
  String get key => 'katana';
  @override
  String get origin => 'https://stalled-unreachable.invalid';
  @override
  bool get isAdult => false;
  @override
  String get defaultType => 'Manga';

  @override
  Future<List<ListItem>> latest({int page = 1}) async =>
      throw UnimplementedError();
  @override
  Future<List<ListItem>> popular() async => throw UnimplementedError();
  @override
  Future<List<ListItem>> completed({int page = 1}) async =>
      throw UnimplementedError();
  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async =>
      throw UnimplementedError();
  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async =>
      throw UnimplementedError();
  @override
  Future<List<Genre>> genreList() async => throw UnimplementedError();
  @override
  Future<MangaDetail> detail(String detailUrl) =>
      Completer<MangaDetail>().future;
  @override
  Future<List<String>> chapterPages(String chapterUrl, String mangaUrl) async =>
      [pagePath];
}

/// AppStore whose catalog is the stalled fake. The base class builds a
/// real catalog in init(); the override shadows it.
class _StalledCatalogStore extends AppStore {
  final CatalogService _fake;

  _StalledCatalogStore()
      : _fake = CatalogService(
          safeSources: [_StalledSource()],
          adultSources: [_StalledSource()],
        );

  @override
  CatalogService get catalog => _fake;
}

/// AppStore whose catalog stalls on detail but serves pages fast.
class _StalledDetailStore extends AppStore {
  final CatalogService _fake;

  _StalledDetailStore(String pagePath)
      : _fake = CatalogService(
          safeSources: [_StalledDetailFastPagesSource(pagePath)],
          adultSources: [_StalledDetailFastPagesSource(pagePath)],
        );

  @override
  CatalogService get catalog => _fake;
}

/// Fake path provider so DownloadManager reads/writes inside a temp dir.
class _FakePathProvider extends PathProviderPlatform {
  final String docsPath;

  _FakePathProvider(this.docsPath);

  @override
  Future<String?> getApplicationDocumentsPath() async => docsPath;

  @override
  Future<String?> getTemporaryPath() async => docsPath;
}

/// Wakelock is a no-op in tests (no platform channel on the VM).
class _FakeWakelock extends WakelockPlusPlatformInterface {
  @override
  Future<void> toggle({required bool enable}) async {}

  @override
  Future<bool> get enabled async => false;
}

const _onePxPngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';

void main() {
  late Directory tmpDocs;
  late String pagePath;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    // flutter_secure_storage has no platform implementation in tests:
    // an unmocked read NEVER completes (and fake timers never fire a
    // .timeout), so AppStore.init() hangs forever without this mock.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null,
    );
    WakelockPlusPlatformInterface.instance = _FakeWakelock();
    tmpDocs = await Directory.systemTemp.createTemp('xcomix-stuck-test-');
    PathProviderPlatform.instance = _FakePathProvider(tmpDocs.path);
    // Real Roboto for the golden (mirrors detail_screen_test.dart).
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
    // One real local page image, so the reader test's chapter loads
    // from a file (FileImage) and never touches the network.
    pagePath = '${tmpDocs.path}/page1.jpg';
    await File(pagePath).writeAsBytes(base64Decode(_onePxPngBase64));
    await DownloadManager.instance.init();
  });

  /// Let the real DNS probe from AppStore.init()'s connectivity check
  /// finish (it cancels its 5s timeout timer). Call after init and
  /// again before disposing the store at the end of a widget test —
  /// a pending timer fails the test at teardown.
  Future<void> settleProbes(WidgetTester tester) async {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
  }

  Future<AppStore> readyStalledStore() async {
    final store = _StalledCatalogStore();
    await store.init();
    return store;
  }

  void setPhoneSize(WidgetTester tester) {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  /// Pump in 1s steps until [found] is true (up to [maxSeconds]),
  /// then report whether it was found. The deadline timer starts
  /// when the load begins, a few hundred ms after the first pump,
  /// so the exact crossing is not assumed.
  Future<bool> pumpUntil(
    WidgetTester tester,
    bool Function() found, {
    int maxSeconds = 30,
  }) async {
    for (var i = 0; i < maxSeconds; i++) {
      if (found()) return true;
      await tester.pump(const Duration(seconds: 1));
    }
    return found();
  }

  Manga stalledManga() => makeManga(
        source: 'katana',
        sourceUrl: 'https://mangakatana.com/manga/test-title',
        title: 'Test Title',
        coverUrl: '',
        isAdult: false,
      );

  testWidgets('detail: a stalled detail fetch surfaces an error with '
      'Retry, never infinite shimmer', (tester) async {
    setPhoneSize(tester);
    final store = await readyStalledStore();
    await settleProbes(tester);
    final manga = stalledManga();
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: DetailScreen(manga: manga),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));

    // 1. Shimmer while loading, as before.
    expect(find.byType(ShimmerBox), findsWidgets);
    expect(find.text('Could not load this title.'), findsNothing);

    // 2. Just before the 90s deadline (v1.7.1: raised from 60s): still
    // shimmer, no error — the timeout must not fire early and cut off
    // a slow-but-alive load.
    await tester.pump(const Duration(seconds: 45));
    expect(find.byType(ShimmerBox), findsWidgets);
    expect(find.text('Could not load this title.'), findsNothing);

    // 3. Past the deadline the error state must appear and the
    // shimmer must be gone. 45 s already pumped, so up to 60 more
    // seconds covers the 90 s deadline.
    final errored = await pumpUntil(
        tester, () => find.text('Could not load this title.').evaluate().isNotEmpty,
        maxSeconds: 60);
    expect(errored, isTrue,
        reason: 'a stalled detail fetch must surface the timeout '
            'error state, not infinite shimmer');
    expect(find.byType(ShimmerBox), findsNothing);
    expect(find.text('Loading timed out. Please try again.'),
        findsOneWidget);
    expect(find.widgetWithText(NeonButton, 'Retry'), findsOneWidget);

    // 4. The error state at true phone width (390x844): goldened so
    // the layout is viewed with human eyes, not just asserted.
    await expectLater(
      find.byType(DetailScreen),
      matchesGoldenFile('goldens/stuck_load_detail_error.png'),
    );

    // 5. Retry re-attempts the load (stalls again, times out again)
    // instead of crashing or freezing.
    await tester.tap(find.widgetWithText(NeonButton, 'Retry'));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byType(ShimmerBox), findsWidgets);
    expect(find.text('Could not load this title.'), findsNothing);
    final erroredAgain = await pumpUntil(
        tester, () => find.text('Could not load this title.').evaluate().isNotEmpty,
        // v1.7.1: the detail deadline is 90 s, so the retry needs
        // more than the old 75 s window to surface its timeout.
        maxSeconds: 100);
    expect(erroredAgain, isTrue,
        reason: 'retrying a stalled detail must time out again, not '
            'hang or crash');
    expect(find.widgetWithText(NeonButton, 'Retry'), findsOneWidget);

    await settleProbes(tester);
    store.dispose();
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('browse: a stalled title load surfaces an error with '
      'Retry, never infinite shimmer', (tester) async {
    setPhoneSize(tester);
    final store = await readyStalledStore();
    await settleProbes(tester);
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          // BrowseScreen is a tab inside the shell's Scaffold in the
          // real app: its DropdownButton needs a Material ancestor
          // and its Column needs the Scaffold's bounded height.
          home: const Scaffold(
            backgroundColor: XcomixTheme.background,
            body: BrowseScreen(),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));

    // Shimmer grid while loading (genre chips time out on their own
    // 15s deadline; the titles stall to the 60s deadline).
    expect(find.byType(ShimmerCard), findsWidgets);
    expect(find.text('Could not load titles.'), findsNothing);

    await tester.pump(const Duration(seconds: 45));
    expect(find.byType(ShimmerCard), findsWidgets);
    expect(find.text('Could not load titles.'), findsNothing);

    final errored = await pumpUntil(
        tester, () => find.text('Could not load titles.').evaluate().isNotEmpty);
    expect(errored, isTrue,
        reason: 'a stalled browse load must surface the timeout '
            'error state, not infinite shimmer');
    expect(find.byType(ShimmerCard), findsNothing);
    // v1.5.1: the catalog abandons a stalled source on its own 50 s
    // per-source budget (inside the screen's 60 s deadline), so a
    // total stall now surfaces as CatalogUnavailableException —
    // "Could not load titles." + Retry, with no detail line — rather
    // than via the screen's TimeoutException copy ("Loading timed
    // out. Please try again."). The intent is unchanged: an error
    // with Retry, never infinite shimmer — and it now surfaces at
    // ~50 s instead of 60 s. The 60 s screen timeout remains as a
    // backstop for stalls the catalog does not bound.
    expect(find.text('Could not load titles.'), findsOneWidget);
    expect(find.text('Loading timed out. Please try again.'), findsNothing);
    expect(find.widgetWithText(NeonButton, 'Retry'), findsOneWidget);

    await settleProbes(tester);
    store.dispose();
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('search: a stalled search surfaces an error with Retry, '
      'never infinite shimmer', (tester) async {
    setPhoneSize(tester);
    final store = await readyStalledStore();
    await settleProbes(tester);
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: const SearchScreen(),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));
    await tester.enterText(find.byType(TextField), 'test');
    await tester.pump(const Duration(milliseconds: 600));

    // Shimmer grid while the (debounced) search is in flight.
    expect(find.byType(ShimmerCard), findsWidgets);
    expect(find.text('Search failed. Check your connection.'),
        findsNothing);

    await tester.pump(const Duration(seconds: 45));
    expect(find.byType(ShimmerCard), findsWidgets);
    expect(find.text('Search failed. Check your connection.'),
        findsNothing);

    final errored = await pumpUntil(tester,
        () => find.text('Search failed. Check your connection.').evaluate().isNotEmpty);
    expect(errored, isTrue,
        reason: 'a stalled search must surface the timeout error '
            'state, not infinite shimmer');
    expect(find.byType(ShimmerCard), findsNothing);
    expect(find.text('Loading timed out. Please try again.'),
        findsOneWidget);
    expect(find.widgetWithText(NeonButton, 'Retry'), findsOneWidget);

    await settleProbes(tester);
    store.dispose();
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('home: a stalled section load surfaces an error with '
      'Retry, never infinite skeleton', (tester) async {
    setPhoneSize(tester);
    final store = await readyStalledStore();
    await settleProbes(tester);
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: HomeScreen(onGoBrowse: () {}),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));

    // Skeleton while loading, as before.
    expect(find.byType(ShimmerBox), findsWidgets);
    expect(find.text('Could not load the catalog. Check your connection.'),
        findsNothing);

    await tester.pump(const Duration(seconds: 45));
    expect(find.byType(ShimmerBox), findsWidgets);
    expect(
        find.text('Could not load the catalog. Check your connection.'),
        findsNothing);

    final errored = await pumpUntil(tester,
        () => find.text('Could not load the catalog. Check your connection.').evaluate().isNotEmpty);
    expect(errored, isTrue,
        reason: 'a stalled home load must surface the timeout error '
            'state, not infinite skeleton');
    expect(find.byType(ShimmerBox), findsNothing);
    // The catalog's per-source budget abandons stalled sources
    // before the screen deadline, so the detail line is the
    // catalog-unavailable copy (same as Browse stalls).
    expect(find.text('Could not reach the catalog.'), findsOneWidget);
    expect(find.widgetWithText(NeonButton, 'Retry'), findsOneWidget);

    // Silent background retries (v1.8.5) keep trying behind the
    // error state; unmount and drain their in-flight timers.
    await tester.pumpWidget(const SizedBox());
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(seconds: 30));
    }
    await settleProbes(tester);
    store.dispose();
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('reader: a stalled chapter-list fetch does not strand '
      'the reader — the chapter still loads', (tester) async {
    setPhoneSize(tester);
    final store = _StalledDetailStore(pagePath);
    await store.init();
    await settleProbes(tester);
    final manga = stalledManga();
    // Unique chapter id: the reader's in-memory page cache is static
    // and must not collide with any other test's entry.
    final chapter = Chapter(
      id: 'https://mangakatana.com/manga/test-title/c-stuck-list-1',
      mangaId: manga.id,
      number: '1',
      title: 'Chapter 1',
    );
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: ReaderScreen(
            manga: manga,
            chapter: chapter,
            // Empty list: _ensureChapterList fires its (stalled)
            // detail fetch in parallel with the chapter load.
            allChapters: const [],
          ),
        ),
      ),
    );
    // Part of _initReader / _loadChapter only resolves in real time
    // (not fake pumps), so settle real async first, then pump.
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    await tester.pump(const Duration(milliseconds: 200));
    // The chapter itself is fast: the top bar must show the chapter
    // title even though the background detail fetch never resolves
    // (it times out at 10 min in v1.4.8 — was 60s — swallowed as
    // best-effort, and must never surface as a chapter error). Pump in 1s steps: part of
    // _initReader (the SharedPreferences read) only resolves in real
    // time or at its own 10s timeout in fake time, so a few hundred
    // ms is not enough for the load to even start. The title — not
    // ShimmerBox — is the loaded signal here: the page image is a
    // FileImage, whose decode only completes in real time, so its
    // placeholder shimmer can legitimately linger in fake time.
    var loaded = false;
    for (var i = 0; i < 30 && !loaded; i++) {
      await tester.pump(const Duration(seconds: 1));
      loaded = find.text('Chapter 1').evaluate().isNotEmpty;
    }
    expect(loaded, isTrue,
        reason: 'the chapter must load even when the background '
            'chapter-list fetch stalls forever');
    expect(find.text('Loading timed out. Please try again.'), findsNothing);
    // The CHAPTER shimmer is three boxes (top bar, page area, bottom
    // bar); the loaded webtoon shows at most ONE box — the single
    // page-image placeholder, whose FileImage stream was created in
    // the fake-async zone and never decodes in the harness (the
    // landing-screenshots harness warms images in runAsync first for
    // exactly this reason). Fewer than three boxes proves the chapter
    // shimmer cleared; the placeholder is a harness artifact, not a
    // stuck load.
    expect(find.byType(ShimmerBox).evaluate().length, lessThan(3),
        reason: 'the 3-box chapter shimmer must be gone once the '
            'chapter loads');
    // Let the background list fetch hit its own 10 min deadline
    // (v1.4.8 — was 60s, swallowed as best-effort) so no timer is
    // left pending at teardown — and prove the timeout does not
    // disturb the loaded chapter. One 10m05s pump: the fetch started
    // ~30s of fake time before this point, so 605s clears its
    // 10 min timer with margin.
    await tester.pump(const Duration(minutes: 10, seconds: 5));
    expect(find.byType(ShimmerBox).evaluate().length, lessThan(3));
    expect(find.text('Loading timed out. Please try again.'), findsNothing);
    expect(find.text('Chapter 1'), findsWidgets);

    await settleProbes(tester);
    store.dispose();
    // v1.4.8: the background fetch's deadline is 10 min, so this
    // test pumps ~10.5 min of fake time; wall-clock stays small.
  }, timeout: const Timeout(Duration(minutes: 5)));
}
