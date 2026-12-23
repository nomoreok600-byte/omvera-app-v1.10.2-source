/// Library layout regression tests (v1.4.7, Issue 2).
///
/// The user's screenshot (Library opened from Profile, 10:35) showed
/// two defects on a real phone:
/// 1. Bookmark-grid titles render ENORMOUS — "One Pie…", "Shad ow …"
///    each take 2 lines of huge letters that do not fit their narrow
///    3-column cells. Root cause: the grid card title (MangaCard in
///    lib/widgets.dart) had NO fontSize — it inherited the ambient
///    bodyMedium (14) and, worse, the device's font scale unchecked,
///    so on a phone with a large system font the title blew up to
///    ~2x inside a ~115dp cell.
/// 2. The header tab buttons (Bookmarks/History/Downloads/Mode,
///    "Downloads") had the Downloads pill sliced at the right edge:
///    the row is a horizontal SingleChildScrollView whose content is
///    wider than a 390dp phone, so the last pill is off-screen on
///    first paint with no affordance.
///
/// What this verifies, at TRUE phone width (390x844, DPR 3):
/// 1. Grid-card titles are pinned small (13dp) with maxLines 2 +
///    ellipsis, and their effective size stays small even when the
///    device font scale is 2.0x (the largest Android allows).
/// 2. All three tab pills are fully visible and tappable without
///    scrolling, at both 1.0x and 2.0x font scale.
/// 3. All three tabs are reachable by tapping their pills
///    (Bookmarks grid, History rows, Downloads body mounts) for a
///    guest with seeded data.
///
/// Harness mirrors test/library_screen_test.dart (fake path provider
/// so DownloadManager reads/writes inside a temp dir, fake wakelock,
/// mocked secure-storage channel, real DNS probe settled via
/// runAsync) plus the font loading from
/// test/landing_screenshots_test.dart so goldens render real glyphs.
///
/// NOTE on order: the first test MUST run before the seeding tests —
/// all tests in this file share the mocked SharedPreferences, so
/// bookmarks/history seeded by one test are still there for the next.
/// Only the first test asserts exact counts; the others match pills
/// by prefix and titles by their per-test tag.
///
/// Run with: flutter test test/library_layout_test.dart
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
import 'package:xcomix/screens/downloads.dart';
import 'package:xcomix/screens/library.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

// ---------------------------------------------------------------------------
// Fakes (mirrors library_screen_test.dart)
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

const _onePxPngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';

/// Long titles like the ones in the user's screenshot: they must fit
/// a ~115dp grid cell at 2 lines, never blow up to fill it.
const _gridTitles = <String>[
  'One Piece',
  'Shadow Slave',
  'Raising the Strongest Hero',
  "A Returner's Magic Should Be Special",
  "I'll Be the Matriarch in This Life",
  'Revenge of the Iron-Blooded Sword Hound',
  'Solo Leveling',
];

void main() {
  late Directory tmpDocs;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null,
    );
    WakelockPlusPlatformInterface.instance = _FakeWakelock();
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
    tmpDocs = await Directory.systemTemp.createTemp('xcomix-liblayout-test-');
    PathProviderPlatform.instance = _FakePathProvider(tmpDocs.path);

    // Seed one completed 1-page download so Downloads reads (1).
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

  Manga mangaFor(String tag, String title) => makeManga(
        source: 'katana',
        sourceUrl: 'https://fake.invalid/manga/$tag',
        title: title,
        coverUrl: 'https://example.invalid/cover-$tag.jpg',
        isAdult: false,
      );

  /// Pump the Library screen at true phone width (390x844 dp, DPR 3)
  /// with [textScale] applied the way a phone with a large system
  /// font applies it (via MaterialApp.builder, inside the app's own
  /// MediaQuery, so every descendant sees it).
  Future<void> pumpLibrary(
    WidgetTester tester,
    AppStore store, {
    required double textScale,
  }) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() async {
      await DownloadManager.instance.init();
    });
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(textScale),
            ),
            child: child!,
          ),
          home: const Scaffold(body: LibraryScreen()),
        ),
      ),
    );
    // Let the staggered Entrance animations (up to 440ms delay +
    // 450ms fade) finish so the capture shows the settled layout.
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 300));
    }
  }

  /// Seed [tag]-suffixed bookmarks + history so each test owns its
  /// own titles (SharedPreferences mock is shared across tests in
  /// this file, so titles must be unique per test).
  Future<void> seedGuestData(AppStore store, String tag) async {
    for (var i = 0; i < _gridTitles.length; i++) {
      await store.toggleGuestBookmark(
          mangaFor('$tag-b$i', '${_gridTitles[i]} ($tag)'));
    }
    for (var i = 0; i < 16; i++) {
      await store.recordContinue(mangaFor('$tag-h$i', 'History $tag $i'),
          'https://fake.invalid/manga/$tag-h$i/c1');
    }
  }

  /// Scroll the Library screen's outer scrollable until [target]
  /// exists. (tester.scrollUntilVisible cannot be used here: the
  /// screen nests scrollables — the Continue Reading carousel's
  /// ListView inside the outer CustomScrollView — so its implicit
  /// scrollable lookup throws "Too many elements". Jumping the
  /// outermost Scrollable's position directly is unambiguous.)
  Future<void> scrollTo(WidgetTester tester, Finder target) async {
    final outerScrollable = find.descendant(
      of: find.byType(LibraryScreen),
      matching: find.byType(Scrollable),
    ).first;
    for (var i = 0; i < 30 && target.evaluate().isEmpty; i++) {
      final position =
          tester.state<ScrollableState>(outerScrollable).position;
      position.jumpTo(
          (position.pixels + 400).clamp(0.0, position.maxScrollExtent));
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(target, findsWidgets);
  }

  /// Scroll the Library screen's outer scrollable back to the top.
  /// The pills row is a sliver, not pinned: after scrolling down a
  /// long History list it is unmounted, so the next tab can only be
  /// tapped after scrolling back.
  Future<void> scrollTop(WidgetTester tester) async {
    final outerScrollable = find.descendant(
      of: find.byType(LibraryScreen),
      matching: find.byType(Scrollable),
    ).first;
    tester.state<ScrollableState>(outerScrollable).position.jumpTo(0);
    await tester.pump(const Duration(milliseconds: 100));
  }

  /// Measure + assert the grid titles and the pills row for one
  /// pumped Library screen. Prints the measurements so a failure
  /// shows the actual numbers. Checks the pills FIRST (they are
  /// on-screen before any scrolling), then scrolls each grid title
  /// into view — the 3-column SliverGrid only builds on-screen
  /// cards, so a below-the-fold title does not exist until scrolled
  /// to.
  Future<void> checkLayout(
      WidgetTester tester, String tag, double textScale) async {
    // --- Header buttons (v1.8.6): the four stat buttons ARE the
    // tab switchers (no duplicate pills row); every button fully
    // inside the 390dp viewport.
    final downloadsFinder =
        find.byKey(const ValueKey('library-tab-Downloads'));
    expect(downloadsFinder, findsOneWidget);
    expect(find.textContaining('Downloads ('), findsNothing,
        reason: 'duplicate tab pills removed in v1.8.6');
    final bookmarksRect =
        tester.getRect(find.byKey(const ValueKey('library-tab-Bookmarks')));
    final historyRect =
        tester.getRect(find.byKey(const ValueKey('library-tab-History')));
    final downloadsRect = tester.getRect(downloadsFinder);
    final modeRect =
        tester.getRect(find.byKey(const ValueKey('library-tab-Mode')));
    // ignore: avoid_print
    print('LAYOUT [$tag scale=$textScale] header button rects: '
        'bookmarks=$bookmarksRect history=$historyRect '
        'downloads=$downloadsRect mode=$modeRect (viewport width 390)');
    for (final rect in [bookmarksRect, historyRect, downloadsRect, modeRect]) {
      expect(rect.left, greaterThanOrEqualTo(15),
          reason: 'header button must start inside the padded viewport');
      expect(rect.right, lessThanOrEqualTo(375),
          reason: 'header button must end inside the padded viewport');
    }
    expect(modeRect.right - bookmarksRect.left, lessThanOrEqualTo(359),
        reason: 'header buttons must fit the phone width');

    // --- Grid titles: pinned small, 2 lines max, ellipsized. ---
    for (var i = 0; i < _gridTitles.length; i++) {
      final titleFinder = find.text('${_gridTitles[i]} ($tag)');
      await scrollTo(tester, titleFinder);
      await tester.pump(const Duration(milliseconds: 100));
      expect(titleFinder, findsOneWidget,
          reason: 'grid title ${_gridTitles[i]} must render');
      final textWidget = tester.widget<Text>(titleFinder);
      final style = textWidget.style!;
      // ignore: avoid_print
      print('LAYOUT [$tag scale=$textScale] title "${textWidget.data}": '
          'fontSize=${style.fontSize} maxLines=${textWidget.maxLines} '
          'overflow=${textWidget.overflow} '
          'size=${tester.getSize(titleFinder)}');
      expect(style.fontSize, isNotNull,
          reason: 'grid title must pin an explicit fontSize, not inherit');
      expect(style.fontSize, lessThanOrEqualTo(14),
          reason: 'grid title must be small enough for a ~115dp cell');
      expect(textWidget.maxLines, 2);
      expect(textWidget.overflow, TextOverflow.ellipsis);
      // Effective height: 2 lines of a ~13dp title is ~33dp; the
      // user's screenshot showed titles taller than the cover's
      // bottom edge region (~60dp+ for 2 lines). The card's text
      // block (title + meta) must stay compact.
      expect(tester.getSize(titleFinder).height, lessThanOrEqualTo(40),
          reason: 'grid title must not blow up under font scaling');
    }
  }

  testWidgets('library layout at 1.0x font scale: titles fit, buttons fit',
      (tester) async {
    final store = await makeStore();
    await settleProbes(tester);
    await seedGuestData(store, 's100');
    await pumpLibrary(tester, store, textScale: 1.0);
    // v1.8.6 header buttons carry the counts.
    for (final (label, count) in [
      ('Bookmarks', '7'),
      ('History', '16'),
      ('Downloads', '1'),
    ]) {
      expect(
        find.descendant(
          of: find.byKey(ValueKey('library-tab-$label')),
          matching: find.text(count),
        ),
        findsOneWidget,
        reason: '$label button shows count $count',
      );
    }
    // Capture first: the assertions below scroll the grid, which
    // would move the pills row off-screen for the golden.
    await expectLater(
      find.byType(LibraryScreen),
      matchesGoldenFile('goldens/library_layout/bookmarks_scale100.png'),
    );
    await checkLayout(tester, 's100', 1.0);
    await settleProbes(tester);
    store.dispose();
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets(
      'library layout at 2.0x font scale: titles stay small, buttons fit',
      (tester) async {
    final store = await makeStore();
    await settleProbes(tester);
    await seedGuestData(store, 's200');
    await pumpLibrary(tester, store, textScale: 2.0);
    // v1.8.6: header buttons are the tab switchers.
    for (final label in ['Bookmarks', 'History', 'Downloads', 'Mode']) {
      expect(find.byKey(ValueKey('library-tab-$label')), findsOneWidget);
    }
    await expectLater(
      find.byType(LibraryScreen),
      matchesGoldenFile('goldens/library_layout/bookmarks_scale200.png'),
    );
    await checkLayout(tester, 's200', 2.0);
    await settleProbes(tester);
    store.dispose();
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('library tabs all reachable: History rows + Downloads body',
      (tester) async {
    final store = await makeStore();
    await settleProbes(tester);
    await seedGuestData(store, 'tabs');
    await pumpLibrary(tester, store, textScale: 1.0);

    // History tab: grouped rows render. No Continue Reading slider
    // duplicates them in Library anymore (v1.8.6).
    expect(find.text('Continue Reading'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('library-tab-History')));
    await tester.pump(const Duration(milliseconds: 300));
    await scrollTo(tester, find.text('History tabs 0'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('History tabs 0'), findsWidgets);
    expect(find.textContaining('LAST READ'), findsWidgets);

    // Downloads tab: the header button switches to the body
    // (DownloadsScreen mounts). NOTE: the downloaded chapter title
    // is NOT asserted here — DownloadsScreen clears its loading
    // shimmer in an init().then() callback on the cached
    // DownloadManager init future, and that callback never fires
    // inside the testWidgets fake-async zone (the shimmer stays up
    // through 30+ pumps and real-async windows alike), so the
    // chapter list cannot be observed in a widget test. No existing
    // test exercises DownloadsScreen either; the chapter content is
    // covered by the QA gate's 'audit2 downloads populated' shot.
    // What this test proves is the tab itself: the pill is tappable
    // and its body mounts.
    await tester.tap(find.byKey(const ValueKey('library-tab-Downloads')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(DownloadsScreen), findsOneWidget);
    // Header card stays visible on the Downloads tab (v1.8.6).
    expect(find.byKey(const ValueKey('library-tab-Bookmarks')),
        findsOneWidget);

    // Back to Bookmarks: this test's grid titles are intact.
    await tester.tap(find.byKey(const ValueKey('library-tab-Bookmarks')));
    await tester.pump(const Duration(milliseconds: 300));
    for (final title in _gridTitles) {
      await scrollTo(tester, find.text('$title (tabs)'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('$title (tabs)'), findsOneWidget);
    }

    await settleProbes(tester);
    store.dispose();
  }, timeout: const Timeout(Duration(minutes: 2)));
}
