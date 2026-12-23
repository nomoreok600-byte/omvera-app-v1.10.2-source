// Reader load-timeout tests (v1.4.3).
//
// User report (2026-11-09, 12:36): the reader showed ONLY shimmer
// skeletons — top bar, huge middle panel, bottom bar, no content, no
// error, no retry. The loading state never resolved.
//
// Root cause (see [_kChapterLoadTimeout] in reader.dart): `_loadChapter`
// awaited the whole uncached load with NO deadline. Each individual
// source fetch is 40s-bounded, but the catalog's fallback chain stacks
// them — primary 40s + up to 3 fallback searches at 40s each +
// fallback detail + fallback pages — so a stalled chapter could sit
// on shimmer for ~4 minutes with no progress and no retry. (The
// screenshot's connection was 17.2 KB/s: slow enough for every fetch
// in the chain to crawl.) The reader now bounds the whole uncached
// load at 60s and shows the error state with Retry instead. In
// v1.4.8 the deadline was raised to 10 min (see [_kChapterLoadTimeout]
// in reader.dart): the underlying fetches are now activity-bounded,
// so the cap only binds while bytes flow, and 60s cut off a
// slow-but-alive load on the user's 0.3 KB/s connection (62 KB at
// 0.3 KB/s is ~3.5 min). The shape is unchanged — only the deadline.
//
// What this verifies, with a fake source whose chapterPages NEVER
// completes (the stall, not a fast failure):
// 1. The reader shows the loading state while loading (v1.4.9:
//    chapter title + spinner + progress, no shimmer boxes).
// 2. Still loading just before the deadline — the timeout does not
//    fire early and cut off a slow-but-alive load.
// 3. Past the deadline the error state appears ("Loading timed out.
//    Please try again." + Retry) and the shimmer is gone — the reader
//    can never sit on shimmer indefinitely.
// 4. Retry re-attempts the load (stalls again, times out again)
//    instead of crashing or freezing.
//
// Harness mirrors test/offline_mode_test.dart (fake path provider so
// DownloadManager reads/writes inside a temp dir, fake wakelock,
// mocked secure-storage channel — an unmocked read NEVER completes
// in tests — and the real DNS probe settled via runAsync).
//
// Run with: flutter test test/reader_load_timeout_test.dart
import 'dart:async';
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
import 'package:xcomix/screens/reader.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

// ---------------------------------------------------------------------------
// Fakes
// ---------------------------------------------------------------------------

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

/// Fake path provider so DownloadManager reads/writes inside a temp dir.
class _FakePathProvider extends PathProviderPlatform {
  final String docsPath;

  _FakePathProvider(this.docsPath);

  @override
  Future<String?> getApplicationDocumentsPath() async => docsPath;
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
    tmpDocs = await Directory.systemTemp.createTemp('xcomix-timeout-test-');
    PathProviderPlatform.instance = _FakePathProvider(tmpDocs.path);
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

  testWidgets('a stalled chapter fetch surfaces an error with Retry, '
      'never infinite shimmer', (tester) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    // The DownloadManager singleton is pre-initialised here: the
    // reader's _loadChapter awaits the cached init future, which is
    // already complete by pump time — so the stall under test is
    // purely the catalog fetch, not download-index init.
    await tester.runAsync(() async {
      await DownloadManager.instance.init();
    });

    final store = _StalledCatalogStore();
    await store.init();
    await settleProbes(tester);
    final manga = makeManga(
      source: 'katana',
      sourceUrl: 'https://mangakatana.com/manga/test-title',
      title: 'Test Title',
      isAdult: false,
    );
    const chapterId = 'https://mangakatana.com/manga/test-title/c-stalled';
    final chapter = Chapter(
      id: chapterId,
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

    // 1. Loading state while loading, as before (v1.4.9: title +
    // spinner + progress — the old shimmer boxes are gone).
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('Loading chapter…'), findsOneWidget);
    expect(find.text('Loading timed out. Please try again.'), findsNothing);

    // 2. Just before the 10 min deadline: still loading, no error —
    // the timeout must not fire early and cut off a slow-but-alive load.
    await tester.pump(const Duration(seconds: 45));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('Loading timed out. Please try again.'), findsNothing);

    // 3. Past the deadline the error state must appear and the
    // shimmer must be gone. (Pumped in 1s steps: the deadline timer
    // starts when _loadChapter begins, a few hundred ms after the
    // first pump, so the exact crossing is not assumed. 45s + 600x1s
    // = 645s of fake time, past the 10 min deadline.)
    var errored = false;
    for (var i = 0; i < 600 && !errored; i++) {
      await tester.pump(const Duration(seconds: 1));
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
    // same harness caveat as reader_history's settleReal): fake
    // pumps alone leave the load un-armed for minutes of fake time,
    // so its 10-min deadline starts late and the 615s window below
    // misses it. Settle real async first so the deadline starts at
    // the tap, as the test assumes.
    await settleProbes(tester);
    await tester.pump(const Duration(milliseconds: 200));
    errored = false;
    // 615x1s: the retried load's 10 min deadline starts at the tap,
    // ~200 ms before this loop, so 615s of pumping clears it.
    for (var i = 0; i < 615 && !errored; i++) {
      await tester.pump(const Duration(seconds: 1));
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
    // v1.4.8: the deadline is 10 min, so this test pumps ~21 min of
    // fake time across load + retry; wall-clock stays small (fake
    // pumps), but the 2 min wall timeout is raised for headroom.
  }, timeout: const Timeout(Duration(minutes: 5)));
}
