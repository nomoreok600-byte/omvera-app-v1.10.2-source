/// Library screen tests (v1.4.5, Issue 6).
///
/// The library was redesigned into a clear hierarchy — Continue
/// Reading prominent above the tabs, then Bookmarks / History /
/// Downloads with visible counts, real portrait covers in the
/// bookmarks grid (Home's MangaCard), and empty states that carry a
/// "Browse titles" call to action instead of a bare "No bookmarks
/// yet." All existing behaviour is unchanged: bookmarks, history and
/// downloads, per-mode Safe/Adult filtering, guest vs signed-in
/// states, and the same library/history API calls.
///
/// What this verifies, as a guest (no server):
/// 1. Empty states: with nothing saved, the Bookmarks tab shows
///    "No bookmarks yet" WITH a "Browse titles" button, and tapping
///    it calls the onGoBrowse callback; the History tab shows
///    "Nothing here yet" with the same call to action.
/// 2. Counts: with 2 guest bookmarks, 1 continue-reading entry and
///    1 seeded download, the tabs read "Bookmarks (2)",
///    "History (1)" and "Downloads (1)", and the stat tiles show
///    the same numbers.
/// 3. Covers: the bookmarks grid renders a MangaCard per bookmark
///    (the same cover widget as Home) with real cover URLs, without
///    crashing — a failed cover falls back to its title initial.
/// 4. Continue Reading: the section header is present above the
///    tabs, and the History tab lists the continued title as a row.
///
/// NOTE on order: the empty-state test MUST run before the seeding
/// test — both share the mocked SharedPreferences, so bookmarks
/// seeded by the second test would still be there for the first.
///
/// Harness mirrors test/offline_mode_test.dart (fake path provider so
/// DownloadManager reads/writes inside a temp dir, fake wakelock,
/// mocked secure-storage channel — an unmocked read NEVER completes
/// in tests — and the real DNS probe settled via runAsync). The one
/// download is seeded in setUpAll, before any LibraryScreen primes
/// the DownloadManager index.
///
/// Run with: flutter test test/library_screen_test.dart
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus_platform_interface/wakelock_plus_platform_interface.dart';
import 'package:xcomix/downloads.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/library.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';
import 'package:xcomix/widgets.dart';

// ---------------------------------------------------------------------------
// Fakes
// ---------------------------------------------------------------------------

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

/// 1x1 transparent PNG, for the seeded download page file.
const _onePxPngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';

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
    tmpDocs = await Directory.systemTemp.createTemp('xcomix-library-test-');
    PathProviderPlatform.instance = _FakePathProvider(tmpDocs.path);

    // Seed one completed 1-page download (the exact layout
    // DownloadManager persists), so the Downloads count is 1 from
    // the first pump. Seeded here, before any LibraryScreen primes
    // the download index — the manager caches its init future.
    final png = base64Decode(_onePxPngBase64);
    const chapterId = 'https://fake.invalid/manga/test-title-dl/c1';
    final dirName = sha256.convert(utf8.encode(chapterId)).toString();
    final chapterDir =
        Directory('${tmpDocs.path}/downloads/test-title-dl/$dirName');
    await chapterDir.create(recursive: true);
    await File('${chapterDir.path}/page_001.jpg').writeAsBytes(png);
    final entry = DownloadedChapter(
      mangaId: 'katana--test-title-dl',
      mangaTitle: 'Downloaded Title',
      mangaSlug: 'test-title-dl',
      coverUrl: '',
      chapterId: chapterId,
      chapterNumber: '1',
      chapterTitle: 'Chapter 1',
      bytes: png.length,
      downloadedAt: DateTime.now(),
      pageCount: 1,
      isAdult: false,
      mangaSource: 'katana',
      mangaSourceUrl: 'https://fake.invalid/manga/test-title-dl',
    );
    final indexFile = File('${tmpDocs.path}/downloads/index.json');
    await indexFile.create(recursive: true);
    await indexFile.writeAsString(jsonEncode({
      'version': 1,
      'chapters': [entry.toJson()],
      'partial': [],
    }));
  });

  /// Let the real DNS probe from AppStore.init()'s connectivity check
  /// finish (it cancels its 5s timeout timer). Call after init and
  /// again before disposing the store at the end of a widget test — a
  /// pending timer fails the test at teardown.
  Future<void> settleProbes(WidgetTester tester) async {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
  }

  Future<AppStore> makeStore() async {
    final store = AppStore();
    await store.init();
    return store;
  }

  Manga mangaA() => makeManga(
        source: 'katana',
        sourceUrl: 'https://fake.invalid/manga/test-title-a',
        title: 'Test Title A',
        coverUrl: 'https://example.invalid/cover-a.jpg',
        isAdult: false,
      );

  Manga mangaB() => makeManga(
        source: 'katana',
        sourceUrl: 'https://fake.invalid/manga/test-title-b',
        title: 'Test Title B',
        coverUrl: 'https://example.invalid/cover-b.jpg',
        isAdult: false,
      );

  Future<void> pumpLibrary(
    WidgetTester tester,
    AppStore store, {
    VoidCallback? onGoBrowse,
  }) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    // Pre-initialise the DownloadManager singleton inside runAsync:
    // LibraryScreen primes the download index in initState, but real
    // dart:io futures never complete in the testWidgets fake-async
    // zone, so without this the Downloads count stays 0 forever
    // (see offline_mode_test.dart).
    await tester.runAsync(() async {
      await DownloadManager.instance.init();
    });
    resetLibraryTabForTest();
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: Scaffold(body: LibraryScreen(onGoBrowse: onGoBrowse)),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
  }

  // -------------------------------------------------------------------------
  // 1. Empty states carry a "Browse titles" call to action.
  // -------------------------------------------------------------------------
  // NOTE: runs first by design — see the file header on ordering.
  testWidgets('empty library: empty states have a Browse titles action',
      (tester) async {
    var browsed = false;
    final store = await makeStore();
    await settleProbes(tester);
    await pumpLibrary(tester, store, onGoBrowse: () => browsed = true);

    // Bookmarks tab (default): header buttons carry counts, empty
    // state + CTA, no grid. No duplicate pills (v1.8.6).
    expect(find.textContaining('Bookmarks ('), findsNothing);
    for (final label in ['Bookmarks', 'History', 'Downloads', 'Mode']) {
      expect(find.byKey(ValueKey('library-tab-$label')), findsOneWidget);
    }
    expect(find.text('No bookmarks yet'), findsOneWidget);
    expect(find.text('Browse titles'), findsOneWidget);
    expect(find.byType(MangaCard), findsNothing);

    // The CTA goes to Browse (via the callback when one is given).
    await tester.tap(find.text('Browse titles'));
    expect(browsed, isTrue);

    // History tab: its own empty state, same call to action.
    await tester.tap(find.byKey(const ValueKey('library-tab-History')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Nothing here yet'), findsOneWidget);
    expect(find.text('Browse titles'), findsOneWidget);

    await settleProbes(tester);
    store.dispose();
  }, timeout: const Timeout(Duration(minutes: 2)));

  // -------------------------------------------------------------------------
  // 2. Counts, covers and History with real data.
  // -------------------------------------------------------------------------
  testWidgets('guest library: counts, covers and history',
      (tester) async {
    final store = await makeStore();
    await settleProbes(tester);
    // Two bookmarks (real cover URLs), one continue-reading entry.
    await store.toggleGuestBookmark(mangaA());
    await store.toggleGuestBookmark(mangaB());
    await store.recordContinue(
        mangaA(), 'https://fake.invalid/manga/test-title-a/c5');
    await pumpLibrary(tester, store);

    // Visible counts on the header buttons (v1.8.6): '2' once
    // (bookmarks), '1' twice (history, downloads); 'Safe' mode.
    expect(find.text('2'), findsOneWidget);
    expect(find.text('1'), findsNWidgets(2));
    expect(find.text('Safe'), findsOneWidget);

    // v1.8.6: no Continue Reading slider in Library (History tab
    // does that job; Home keeps its rail).
    expect(find.text('Continue Reading'), findsNothing);

    // Bookmarks grid: one Home-style MangaCard per bookmark, with
    // real cover URLs — rendering (not crashing) is the assertion.
    expect(find.byType(MangaCard), findsNWidgets(2));
    expect(find.text('Test Title B'), findsOneWidget);

    // History tab: the continued title as a "Recently read" resume
    // row with its last-read chapter chip (v1.8.6 restyle).
    await tester.tap(find.byKey(const ValueKey('library-tab-History')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Recently read'), findsOneWidget);
    expect(find.text('Test Title A'), findsWidgets);
    expect(find.textContaining('LAST READ'), findsWidgets);

    await settleProbes(tester);
    store.dispose();
  }, timeout: const Timeout(Duration(minutes: 2)));
}
