// Reader slow-chapter-load tests (v1.4.8, fix agent E).
//
// Fix agent D's finding: `fetchText` is activity-based now (60 s stall
// budget, 15 min total cap), but the reader's own chapter-load deadline
// was still a 60 s TOTAL (`_kChapterLoadTimeout` in reader.dart). A
// 62 KB chapter page at 0.9 KB/s needs ~69 s and at 0.3 KB/s ~3.5 min
// — it survived the fetch layer and then died HERE, and Retry failed
// the same way again at 60 s. The user (connection 0.3–1.4 KB/s) could
// never open such a chapter.
//
// The fix: the reader deadline is a 10 min total cap, not 60 s.
// Activity-based is impossible at this layer — `catalog.pages()` /
// `catalog.detail()` return plain Futures with no progress signal —
// and the raise is safe because the layer below is activity-bounded:
// a dead fetch dies in ~90 s via fetchText's stall budget, so the
// 10 min cap only ever binds while bytes keep flowing (or across a
// long chain of sequential fetches). See [_kChapterLoadTimeout].
//
// What this verifies, with fake sources (no live network):
// 1. A slow-but-alive chapter load — chapterPages completing after
//    200 s of fake time (~ the reported 62 KB @ 0.3 KB/s ≈ 207 s) —
//    OPENS: still shimmer with no error at 65 s (past the OLD 60 s
//    cap — the regression), then the chapter loads and the progress
//    row reads "1 / 1" with no timeout error. (FAILS before the fix:
//    the reader errored at 60 s.)
// 2. A dead load — chapterPages NEVER completing — still errors with
//    Retry within a bounded time: still shimmer at 9 min, the timeout
//    error + Retry at 10 min, no eternal skeleton. Retry re-attempts
//    the load (shimmer again) and times out again after another
//    10 min instead of crashing or freezing.
//
// Harness mirrors test/reader_load_timeout_test.dart (fake path
// provider so DownloadManager reads/writes inside a temp dir, fake
// wakelock, mocked secure-storage channel — an unmocked read NEVER
// completes in tests — and the real DNS probe settled via runAsync)
// plus the MockClient image from test/reader_deadline_test.dart.
//
// Run with: flutter test test/reader_slow_chapter_load_test.dart
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus_platform_interface/wakelock_plus_platform_interface.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/downloads.dart';
import 'package:xcomix/fx.dart';
import 'package:xcomix/image_scraper.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/reader.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

// ---------------------------------------------------------------------------
// Fakes
// ---------------------------------------------------------------------------

/// 1x1 transparent PNG (the same bytes MockClient.pngResponse serves).
final Uint8List kTinyPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDw'
  'AEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

/// A Katana source whose chapter fetch completes, but only after 200 s
/// — the slow-but-alive load: ~ the reported 62 KB chapter page at
/// 0.3 KB/s (≈ 207 s). Bytes are "flowing" the whole time in the sense
/// that matters here: the fetch is alive, just slow.
class _SlowSource implements SourceClient {
  _SlowSource(this.pageUrls);

  final List<String> pageUrls;

  @override
  String get key => 'katana';
  @override
  String get origin => 'https://mangakatana.com';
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
  Future<MangaDetail> detail(String detailUrl) async =>
      throw UnimplementedError();
  @override
  Future<List<String>> chapterPages(String chapterUrl, String mangaUrl) =>
      Future<List<String>>.delayed(
          const Duration(seconds: 200), () => pageUrls);
}

/// A source whose chapter fetch NEVER completes — the stall, not a
/// fast failure. The reader's deadline (not the source) must end it.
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
  Future<MangaDetail> detail(String detailUrl) async =>
      throw UnimplementedError();
  @override
  Future<List<String>> chapterPages(String chapterUrl, String mangaUrl) =>
      Completer<List<String>>().future;
}

/// AppStore whose catalog is the slow fake.
class _SlowCatalogStore extends AppStore {
  final CatalogService _fake;

  _SlowCatalogStore(List<String> urls)
      : _fake = CatalogService(
          safeSources: [_SlowSource(urls)],
          adultSources: [_SlowSource(urls)],
        );

  @override
  CatalogService get catalog => _fake;
}

/// AppStore whose catalog is the stalled fake.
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

void main() {
  late Directory tmpDocs;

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
    tmpDocs = await Directory.systemTemp.createTemp('xcomix-slow-load-');
    PathProviderPlatform.instance = _FakePathProvider(tmpDocs.path);
  });

  tearDown(() {
    ImageScraper.instance.testClient = null;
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

  /// Pump the real ReaderScreen for the given store/chapter and settle
  /// the real-async part of _initReader / _loadChapter. The page image
  /// is served by a MockClient returning a 1x1 PNG, so the chapter can
  /// fully render once its (slow or stalled) catalog fetch resolves.
  Future<AppStore> pumpReader(
    WidgetTester tester,
    AppStore store,
    Manga manga,
    Chapter chapter,
  ) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.runAsync(() async {
      await DownloadManager.instance.init();
    });
    ImageScraper.instance.testClient = MockClient((request) async =>
        http.Response.bytes(kTinyPng, 200,
            headers: {'content-type': 'image/png'}));

    await store.init();
    await settleProbes(tester);
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: ReaderScreen(
            manga: manga,
            chapter: chapter,
            allChapters: [chapter],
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
    return store;
  }

  Manga testManga() => makeManga(
        source: 'katana',
        sourceUrl: 'https://mangakatana.com/manga/test-title',
        title: 'Test Title',
        isAdult: false,
      );

  Chapter testChapter(String tag) {
    final manga = testManga();
    return Chapter(
      // Unique per test: ReaderScreen's in-memory _pagesCache is
      // keyed by chapter id, so a reused id would serve an earlier
      // test's pages to a later one.
      id: 'https://mangakatana.com/manga/test-title/c-slow-$tag',
      mangaId: manga.id,
      number: '1',
      title: 'Chapter 1',
    );
  }

  /// Advance fake time in 60 s steps (timers fire in order).
  Future<void> pumpMinutes(WidgetTester tester, int minutes) async {
    for (var i = 0; i < minutes; i++) {
      await tester.pump(const Duration(seconds: 60));
    }
  }

  testWidgets('a slow-but-alive chapter load completes past 60 s and '
      'the reader opens', (tester) async {
    final manga = testManga();
    final chapter = testChapter('alive-200s');
    final store = _SlowCatalogStore(
        ['https://i1.mangakatana.com/token/slow-load/0.jpg']);
    await pumpReader(tester, store, manga, chapter);

    // 1. Loading state while loading, as before (v1.4.9: title +
    // spinner + progress — the old shimmer boxes are gone).
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('Loading chapter…'), findsOneWidget);
    expect(find.text('Loading timed out. Please try again.'), findsNothing);

    // 2. Past the OLD 60 s cap: still loading, no error — the old
    // total deadline would have killed this load here even though
    // the fetch was alive. This is the regression assertion.
    await tester.pump(const Duration(seconds: 65));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('Loading timed out. Please try again.'), findsNothing,
        reason: 'a slow-but-alive load must not be killed at 60 s');

    // 3. The fetch completes at ~200 s: the chapter opens — the
    // bottom progress row reads "1 / 1" — with no timeout error
    // and no Retry button anywhere.
    var loaded = false;
    for (var i = 0; i < 5 && !loaded; i++) {
      await tester.pump(const Duration(seconds: 60));
      loaded = find.text('1 / 1').evaluate().isNotEmpty;
    }
    expect(loaded, isTrue,
        reason: 'a chapter whose fetch completes after ~200 s must '
            'open, not time out');
    expect(find.text('Loading timed out. Please try again.'), findsNothing);
    expect(find.widgetWithText(NeonButton, 'Retry'), findsNothing);

    await settleProbes(tester);
    store.dispose();
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('a dead chapter load still errors with Retry within a '
      'bounded time — no eternal skeleton', (tester) async {
    final manga = testManga();
    final chapter = testChapter('dead');
    final store = _StalledCatalogStore();
    await pumpReader(tester, store, manga, chapter);

    // 1. Loading state while loading, as before (v1.4.9).
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('Loading chapter…'), findsOneWidget);
    expect(find.text('Loading timed out. Please try again.'), findsNothing);

    // 2. Still loading just before the 10 min cap — the deadline
    // must not fire early.
    await pumpMinutes(tester, 9);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('Loading timed out. Please try again.'), findsNothing);

    // 3. Past the cap the error state appears and the shimmer is
    // gone. (Pumped in 1 min steps: the deadline timer starts when
    // _loadChapter begins, a few hundred ms after the first pump,
    // so the exact crossing is not assumed.)
    var errored = false;
    for (var i = 0; i < 4 && !errored; i++) {
      await tester.pump(const Duration(seconds: 60));
      errored = find
          .text('Loading timed out. Please try again.')
          .evaluate()
          .isNotEmpty;
    }
    expect(errored, isTrue,
        reason: 'a stalled chapter fetch must surface the timeout '
            'error state, not infinite shimmer');
    expect(find.byType(CircularProgressIndicator), findsNothing);
    // The error state's Retry is a NeonButton — the OfflineBanner
    // above it has its own 'Retry' TextButton, so the text alone is
    // ambiguous.
    expect(find.widgetWithText(NeonButton, 'Retry'), findsOneWidget);

    // 4. Retry re-attempts the load (stalls again, times out again)
    // instead of crashing or freezing.
    await tester.tap(find.widgetWithText(NeonButton, 'Retry'));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('Loading timed out. Please try again.'), findsNothing);
    // The retried load only resolves once real async settles (the
    // same harness caveat as reader_history's settleReal and the
    // reader_load_timeout_test fix): fake pumps alone leave the load
    // un-armed for minutes of fake time, so its 10-min deadline
    // starts late and the 12-min window below misses it. Settle real
    // async first so the deadline starts at the tap, as the test
    // assumes.
    await settleProbes(tester);
    await tester.pump(const Duration(milliseconds: 200));
    errored = false;
    for (var i = 0; i < 12 && !errored; i++) {
      await tester.pump(const Duration(seconds: 60));
      errored = find
          .text('Loading timed out. Please try again.')
          .evaluate()
          .isNotEmpty;
    }
    expect(errored, isTrue,
        reason: 'retrying a stalled chapter must time out again, not '
            'hang or crash');
    expect(find.widgetWithText(NeonButton, 'Retry'), findsOneWidget);

    await settleProbes(tester);
    store.dispose();
  }, timeout: const Timeout(Duration(minutes: 3)));
}
