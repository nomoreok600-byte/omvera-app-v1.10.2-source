/// Library v1.4.8 regression tests (Agent B, Items 4 + 5).
///
/// Item 4 — the "READING" status pill on library cards: the old pill
/// was a full-size NeonPill (13dp text + 14x8 padding) that filled
/// most of a ~115dp grid card and read as huge. It is now a micro
/// pill (10dp, 1.15x scaler clamp, tight padding). These tests
/// measure the rendered pill text at 1.0x and at a 2.0x system font:
/// the effective height must stay small at both scales, and the
/// screen must not overflow at 2.0x.
///
/// Item 5 — reading statuses: the filter chips (All / Reading /
/// Plan to Read / Complete / Dropped with counts), the status picker
/// (tap the pill, or long-press the card), and local persistence
/// across a fresh store instance.
///
/// Harness mirrors test/library_layout_test.dart (fake path provider
/// so DownloadManager reads/writes inside a temp dir, fake wakelock,
/// mocked secure-storage channel, real fonts so goldens render
/// glyphs). Guest user throughout: no server, no network.
///
/// Goldens (view with your own eyes after generating):
/// test/goldens/library_status/scale100.png, scale200.png
/// Run with: flutter test test/library_status_test.dart
/// Regenerate goldens: flutter test --update-goldens test/library_status_test.dart
import 'dart:io';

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

// ---------------------------------------------------------------------------
// Fakes (mirrors library_layout_test.dart)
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
    tmpDocs = await Directory.systemTemp.createTemp('xcomix-libstatus-test-');
    PathProviderPlatform.instance = _FakePathProvider(tmpDocs.path);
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
  /// font applies it.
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
    // Let the staggered Entrance animations finish.
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 300));
    }
  }

  Future<void> seedBookmarks(AppStore store, String tag, int count) async {
    for (var i = 0; i < count; i++) {
      await store.toggleGuestBookmark(
          mangaFor('$tag-b$i', 'Lib Title $tag $i'));
    }
  }

  /// Scroll the Library screen's outer scrollable until [target]
  /// exists (the 3-column SliverGrid only builds on-screen cards).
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
  /// The filter row is a sliver, not pinned: after scrolling down
  /// the grid it is unmounted, so a filter chip can only be tapped
  /// after scrolling back.
  Future<void> scrollTop(WidgetTester tester) async {
    final outerScrollable = find.descendant(
      of: find.byType(LibraryScreen),
      matching: find.byType(Scrollable),
    ).first;
    tester.state<ScrollableState>(outerScrollable).position.jumpTo(0);
    await tester.pump(const Duration(milliseconds: 100));
  }

  // -------------------------------------------------------------------------
  // Item 4 — status pill stays a micro pill at 1.0x and 2.0x.
  // -------------------------------------------------------------------------

  testWidgets('status pill text is 10dp and stays small at 2.0x font scale',
      (tester) async {
    final store = await makeStore();
    await settleProbes(tester);
    await seedBookmarks(store, 'pill', 3);
    await pumpLibrary(tester, store, textScale: 1.0);

    // Count dynamically: the mocked SharedPreferences is shared across
    // tests in this file, so earlier tests' bookmarks may be present.
    final pillCount = store.guestBookmarkMangas().length;
    expect(find.text('READING'), findsNWidgets(pillCount));
    final pillText =
        tester.widget<Text>(find.text('READING').first);
    expect(pillText.style?.fontSize, 10,
        reason: 'status pill text must be pinned to 10dp, not 13dp');
    final rect100 = tester.getRect(find.text('READING').first);
    // ignore: avoid_print
    print('PILL 1.0x rect: $rect100');
    expect(rect100.height, lessThanOrEqualTo(16),
        reason: 'pill text height at 1.0x must stay micro');
    expect(rect100.width, lessThanOrEqualTo(100),
        reason: 'pill must not fill the ~115dp card width');
    expect(tester.takeException(), isNull);

    // Same screen at a 2.0x system font: the 1.15x clamp must hold
    // the pill to ~11.5dp effective — an unclamped pill would render
    // at ~20dp text / ~28px tall.
    await pumpLibrary(tester, store, textScale: 2.0);
    expect(find.text('READING'), findsNWidgets(pillCount));
    final rect200 = tester.getRect(find.text('READING').first);
    // ignore: avoid_print
    print('PILL 2.0x rect: $rect200');
    expect(rect200.height, lessThanOrEqualTo(18),
        reason: 'pill text height at 2.0x must stay micro (clamped)');
    expect(rect200.width, lessThanOrEqualTo(110),
        reason: 'pill must still fit its card at 2.0x');
    expect(tester.takeException(), isNull,
        reason: 'no overflow at 2.0x font scale');

    await settleProbes(tester);
    store.dispose();
  }, timeout: const Timeout(Duration(minutes: 2)));

  // -------------------------------------------------------------------------
  // Item 5 — filter chips, picker (pill tap + long-press), persistence.
  // -------------------------------------------------------------------------

  testWidgets('filter chips, status picker and persistence (guest)',
      (tester) async {
    final store = await makeStore();
    await settleProbes(tester);
    await seedBookmarks(store, 'flt', 4);
    await pumpLibrary(tester, store, textScale: 1.0);

    // Filter chips with counts. Counts are dynamic: the mocked
    // SharedPreferences is shared across tests in this file, so the
    // pill test's bookmarks are present too — only the deltas from
    // this test's four titles are asserted exactly.
    final total = store.guestBookmarkMangas().length;
    expect(find.text('All ($total)'), findsOneWidget);
    expect(find.text('Reading ($total)'), findsOneWidget);
    expect(find.text('Plan to Read (0)'), findsOneWidget);
    // v1.8.7: chips live in ONE horizontal slider row — Complete /
    // Dropped start off-screen right; slide the row to reveal them.
    await tester.drag(
        find.byKey(const ValueKey('library-status-chip-slider')),
        const Offset(-320, 0));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Complete (0)'), findsOneWidget);
    expect(find.text('Dropped (0)'), findsOneWidget);
    await tester.drag(
        find.byKey(const ValueKey('library-status-chip-slider')),
        const Offset(320, 0));
    await tester.pump(const Duration(milliseconds: 400));

    // An empty filter shows the plain note, not the grid.
    await tester.tap(find.text('Plan to Read (0)'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('No Plan to Read titles yet.'),
        findsOneWidget);
    expect(find.text('READING'), findsNothing);
    // Selecting Plan centred it in the slider; slide back for All.
    await tester.drag(
        find.byKey(const ValueKey('library-status-chip-slider')),
        const Offset(320, 0));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('All ($total)'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('READING'), findsNWidgets(total));

    // Tap the pill -> picker -> pick Complete. The first READING pill
    // belongs to an earlier test's title; the assertions below only
    // use counts and the status map, so that is fine.
    await tester.tap(find.text('READING').first);
    // Two pumps: the sheet's slide-in is still mid-animation after
    // one 500ms pump (options below the viewport, taps miss).
    for (var i = 0; i < 2; i++) {
      await tester.pump(const Duration(milliseconds: 300));
    }
    expect(find.text('Reading status'), findsOneWidget);
    expect(find.text('Plan to Read'), findsWidgets);
    await tester.tap(find.text('Complete').first);
    for (var i = 0; i < 2; i++) {
      await tester.pump(const Duration(milliseconds: 300));
    }
    expect(find.text('Reading status'), findsNothing);
    expect(find.text('COMPLETE'), findsOneWidget);
    expect(find.text('Complete (1)'), findsOneWidget);
    expect(find.text('Reading (${total - 1})'), findsOneWidget);

    // Long-press another card -> picker -> pick Dropped.
    await scrollTo(tester, find.text('Lib Title flt 1'));
    await tester.longPress(find.text('Lib Title flt 1').first);
    for (var i = 0; i < 2; i++) {
      await tester.pump(const Duration(milliseconds: 300));
    }
    expect(find.text('Reading status'), findsOneWidget);
    await tester.tap(find.text('Dropped').first);
    for (var i = 0; i < 2; i++) {
      await tester.pump(const Duration(milliseconds: 300));
    }
    expect(find.text('DROPPED'), findsOneWidget);
    await tester.drag(
        find.byKey(const ValueKey('library-status-chip-slider')),
        const Offset(-320, 0));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Dropped (1)'), findsOneWidget);

    // Filter to Complete: only the completed title shows. Which title
    // that is depends on test order (the first READING pill tapped
    // above belongs to the first bookmark in the store), so read it
    // from the store instead of hard-coding the tag.
    final completedTitle = store
        .guestBookmarkEntries()
        .firstWhere((e) => e.status == 'complete')
        .manga
        .title;
    // The long-press step scrolled the grid down; the filter row is
    // a sliver, so scroll back to the top before tapping its chip.
    await scrollTop(tester);
    await tester.ensureVisible(find.text('Complete (1)'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Complete (1)'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('COMPLETE'), findsOneWidget);
    expect(find.text(completedTitle), findsOneWidget);
    expect(find.text('Lib Title flt 1'), findsNothing);

    // Persistence: a fresh store over the same prefs still reports
    // the chosen statuses (local persistence is the source of truth).
    final fresh = await makeStore();
    final freshEntries = fresh.guestBookmarkEntries();
    expect(freshEntries.where((e) => e.status == 'complete').length, 1);
    expect(freshEntries.where((e) => e.status == 'dropped').length, 1);
    expect(
        freshEntries
            .firstWhere((e) => e.manga.id == 'katana--flt-b1')
            .status,
        'dropped');
    expect(
        freshEntries
            .firstWhere((e) => e.manga.id == 'katana--flt-b2')
            .status,
        'reading',
        reason: 'untouched bookmarks keep reading');
    fresh.dispose();

    await settleProbes(tester);
    store.dispose();
  }, timeout: const Timeout(Duration(minutes: 2)));

  // -------------------------------------------------------------------------
  // Goldens — view with your own eyes (pill size, filter row).
  // -------------------------------------------------------------------------

  testWidgets('golden: library bookmarks at 1.0x and 2.0x', (tester) async {
    final store = await makeStore();
    await settleProbes(tester);
    await seedBookmarks(store, 'gld', 6);
    await pumpLibrary(tester, store, textScale: 1.0);
    expect(find.text('READING'), findsWidgets);
    await expectLater(
      find.byType(LibraryScreen),
      matchesGoldenFile('goldens/library_status/scale100.png'),
    );
    await pumpLibrary(tester, store, textScale: 2.0);
    expect(find.text('READING'), findsWidgets);
    await expectLater(
      find.byType(LibraryScreen),
      matchesGoldenFile('goldens/library_status/scale200.png'),
    );
    await settleProbes(tester);
    store.dispose();
  }, timeout: const Timeout(Duration(minutes: 2)));
}
