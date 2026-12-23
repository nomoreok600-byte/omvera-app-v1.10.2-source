// v1.4.9 regression tests — You/Library counts (Issue 1), the
// Library 0/0/0 flash (Issue 2), and the profile Library route
// (Issue 11).
//
// Issue 1: the You screen counted the LOCAL guest lists while the
// Library screen counted the SERVER lists, so a signed-in user saw
// "0 Library / 10 History" on You and "7 / 17" in the Library (adult:
// "0 / 2" while the user had 2 adult bookmarks). Both screens now
// read AppStore.libraryBookmarkCount / libraryHistoryCount — the
// cached server lists when logged in, the local guest lists when
// logged out, mode-filtered either way.
//
// Issue 2: the Library screen kept its own per-instance server lists,
// so every open started at null and flashed 0/0/0 + skeletons. The
// lists now live in the store's persisted cache: with a cache, the
// first build already shows the real counts and grid, even while the
// background refresh is still running.
//
// Issue 11: the profile's Library entry pushed a second LibraryScreen
// with no Scaffold (its InkWell tiles threw "No Material widget
// found" and rendered as error widgets on white, with no AppBar or
// bottom nav). It now switches to the Library TAB; the push fallback
// (only reachable where no tab bar exists) is Scaffold-wrapped.
//
// Run with: flutter test test/v149_you_library_counts_test.dart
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
import 'package:xcomix/downloads.dart';
import 'package:xcomix/fx.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/library.dart';
import 'package:xcomix/screens/you.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';
import 'package:xcomix/widgets.dart';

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

/// Signed-in store whose server lists are canned. The cache is seeded
/// via the real setCachedServerData; the server fetch can be stalled
/// (a never-completing future) to prove the UI never waits for it.
class _V149Store extends AppStore {
  bool _adult = false;
  final List<LibraryEntry> lib;
  final List<HistoryEntry> hist;
  Completer<List<LibraryEntry>>? libStall;
  Completer<List<HistoryEntry>>? histStall;

  _V149Store({required this.lib, required this.hist});

  @override
  bool get loggedIn => true;

  @override
  Map<String, dynamic>? get user =>
      {'username': 'rifat100', 'email': 'rifat100@example.com'};

  @override
  bool get adult => _adult;

  @override
  ContentMode get mode => _adult ? ContentMode.adult : ContentMode.safe;

  @override
  Future<void> setMode(ContentMode m) async {
    _adult = m == ContentMode.adult;
    notifyListeners();
  }

  @override
  List<Manga> guestBookmarkMangas() => <Manga>[];

  @override
  List<({Manga manga, String chapterId})> continueReading() =>
      <({Manga manga, String chapterId})>[];

  @override
  Future<List<LibraryEntry>> serverLibrary() async =>
      libStall != null ? libStall!.future : List.of(lib);

  @override
  Future<List<HistoryEntry>> serverHistory() async =>
      histStall != null ? histStall!.future : List.of(hist);

  @override
  void noteLoadFailed() {}
}

Manga _m(String slug, String title, {bool adult = false}) => makeManga(
      source: adult ? 'buddy' : 'katana',
      sourceUrl: 'https://up-fake.invalid/manga/$slug',
      title: title,
      coverUrl: '',
      isAdult: adult,
    );

/// rifat100's shape from the v1.4.9 frames: 7 safe bookmarks, 2 adult
/// bookmarks; 17 safe history rows, 3 adult history rows. (Smaller
/// than the real 17-row list is unnecessary — the counts are what
/// matter, so the full row counts are used.)
List<LibraryEntry> _libEntries() => [
      for (var i = 1; i <= 7; i++)
        LibraryEntry(
            id: 'katana--safe-$i',
            status: 'reading',
            manga: _m('safe-$i', 'Safe Title $i')),
      for (var i = 1; i <= 2; i++)
        LibraryEntry(
            id: 'buddy--adult-$i',
            status: 'reading',
            manga: _m('adult-$i', 'Adult Title $i', adult: true)),
    ];

List<HistoryEntry> _histEntries() => [
      for (var i = 1; i <= 17; i++)
        HistoryEntry(
            mangaId: 'katana--safe-${(i % 7) + 1}',
            chapterId: 'c$i',
            title: 'Safe Title ${(i % 7) + 1}',
            slug: 'safe-${(i % 7) + 1}',
            coverUrl: '',
            isAdult: false),
      for (var i = 1; i <= 3; i++)
        HistoryEntry(
            mangaId: 'buddy--adult-${(i % 2) + 1}',
            chapterId: 'c$i',
            title: 'Adult Title ${(i % 2) + 1}',
            slug: 'adult-${(i % 2) + 1}',
            coverUrl: '',
            isAdult: true),
    ];

Future<_V149Store> _seededStore() async {
  final store = _V149Store(lib: _libEntries(), hist: _histEntries());
  await store.setCachedServerData(
      library: _libEntries(), history: _histEntries());
  return store;
}

/// Bounded pumps (ShimmerBox repeats forever, so pumpAndSettle never
/// returns).
Future<void> _pumpFrames(WidgetTester tester, {int frames = 6}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 300));
  }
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
    tmpDocs = await Directory.systemTemp.createTemp('xcomix-v149-test-');
    PathProviderPlatform.instance = _FakePathProvider(tmpDocs.path);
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
  });

  Future<void> primeDownloads(WidgetTester tester) async {
    await tester.runAsync(() async {
      await DownloadManager.instance.init();
    });
  }

  void setPhone(WidgetTester tester) {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
  }

  Widget appShell(AppStore store, Widget home) {
    return ChangeNotifierProvider<AppStore>.value(
      value: store,
      child: Material(
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: home,
        ),
      ),
    );
  }

  // -------------------------------------------------------------------------
  // Issue 1 — one source of truth, mode-aware.
  // -------------------------------------------------------------------------
  test('store counts: safe 7/7 series, adult 2/2 series (v1.8.9), from the same cache', () async {
    final store = await _seededStore();
    expect(store.libraryCountsReady, isTrue);
    expect(store.libraryBookmarkCount, 7);
    expect(store.libraryHistoryCount, 7); // 17 rows, 7 series
    await store.setMode(ContentMode.adult);
    expect(store.libraryBookmarkCount, 2);
    expect(store.libraryHistoryCount, 2); // 3 rows, 2 series
    await store.setMode(ContentMode.safe);
    expect(store.libraryBookmarkCount, 7);
    expect(store.libraryHistoryCount, 7); // 17 rows, 7 series
  });

  test('cache round-trips through LibraryEntry/HistoryEntry JSON',
      () async {
    final lib = _libEntries();
    final hist = _histEntries();
    final libBack = lib
        .map((e) => LibraryEntry.fromJson(
            jsonDecode(jsonEncode(e.toJson())) as Map<String, dynamic>))
        .toList();
    final histBack = hist
        .map((e) => HistoryEntry.fromJson(
            jsonDecode(jsonEncode(e.toJson())) as Map<String, dynamic>))
        .toList();
    expect(libBack.map((e) => e.manga.id), lib.map((e) => e.manga.id));
    expect(libBack.where((e) => e.manga.isAdult).length, 2);
    expect(histBack.map((e) => e.mangaId), hist.map((e) => e.mangaId));
    expect(histBack.where((e) => e.isAdult == true).length, 3);
  });

  testWidgets('You and Library agree in safe mode: 7 / 7',
      (tester) async {
    final store = await _seededStore();
    await primeDownloads(tester);
    setPhone(tester);

    // You screen: stat cards + Library tile.
    await tester.pumpWidget(
        appShell(store, const Scaffold(body: YouScreen())));
    await _pumpFrames(tester);
    expect(find.text('7'), findsWidgets); // bookmarks + history series
    await tester.scrollUntilVisible(find.text('7 saved titles'), 200);
    expect(find.text('7 saved titles'), findsOneWidget);
    expect(find.text('No saved titles yet'), findsNothing);

    // Library screen, same store: stat tiles + tabs agree.
    await tester.pumpWidget(
        appShell(store, const Scaffold(body: LibraryScreen())));
    await _pumpFrames(tester);
    expect(find.descendant(of: find.byKey(const ValueKey('library-tab-Bookmarks')), matching: find.text('7')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('library-tab-History')), matching: find.text('7')), findsOneWidget);
    expect(find.text('7'), findsWidgets);
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('You and Library agree in adult mode: 2 / 2',
      (tester) async {
    final store = await _seededStore();
    await store.setMode(ContentMode.adult);
    await primeDownloads(tester);
    setPhone(tester);

    await tester.pumpWidget(
        appShell(store, const Scaffold(body: YouScreen())));
    await _pumpFrames(tester);
    expect(find.text('2'), findsWidgets); // bookmarks + history series
    await tester.scrollUntilVisible(find.text('2 saved titles'), 200);
    expect(find.text('2 saved titles'), findsOneWidget);
    expect(find.text('No saved titles yet'), findsNothing);

    await tester.pumpWidget(
        appShell(store, const Scaffold(body: LibraryScreen())));
    await _pumpFrames(tester);
    expect(find.descendant(of: find.byKey(const ValueKey('library-tab-Bookmarks')), matching: find.text('2')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('library-tab-History')), matching: find.text('2')), findsOneWidget);
  }, timeout: const Timeout(Duration(minutes: 2)));

  // -------------------------------------------------------------------------
  // Issue 2 — cached data renders immediately; no 0-count flash.
  // -------------------------------------------------------------------------
  testWidgets(
      'Library with a cache shows real counts at once while the server stalls',
      (tester) async {
    final store = await _seededStore();
    // The background refresh never returns: the UI must not wait.
    store.libStall = Completer<List<LibraryEntry>>();
    store.histStall = Completer<List<HistoryEntry>>();
    await primeDownloads(tester);
    setPhone(tester);

    await tester.pumpWidget(
        appShell(store, const Scaffold(body: LibraryScreen())));
    // First frames only — the refresh is still in flight.
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.descendant(of: find.byKey(const ValueKey('library-tab-Bookmarks')), matching: find.text('7')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('library-tab-History')), matching: find.text('7')), findsOneWidget);
    expect(find.text('Bookmarks (0)'), findsNothing);
    expect(find.text('History (0)'), findsNothing);
    // No skeleton grid while cached data exists.
    expect(find.byType(ShimmerCard), findsNothing);
    // The cached grid is already on screen (the sliver grid builds
    // only the visible row lazily, so count the visible cards).
    expect(find.byType(MangaCard), findsWidgets);
    expect(find.text('Safe Title 1'), findsWidgets);
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('Library with no cache still shows the loading skeleton',
      (tester) async {
    final store = _V149Store(lib: _libEntries(), hist: _histEntries());
    store.libStall = Completer<List<LibraryEntry>>();
    store.histStall = Completer<List<HistoryEntry>>();
    await primeDownloads(tester);
    setPhone(tester);

    await tester.pumpWidget(
        appShell(store, const Scaffold(body: LibraryScreen())));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));

    // Genuinely empty first load: the skeleton is correct here.
    expect(find.byType(ShimmerCard), findsWidgets);
    expect(find.descendant(of: find.byKey(const ValueKey('library-tab-Bookmarks')), matching: find.text('0')), findsOneWidget);
  }, timeout: const Timeout(Duration(minutes: 2)));

  // -------------------------------------------------------------------------
  // Issue 11 — profile Library opens the tab, not a second copy.
  // -------------------------------------------------------------------------
  testWidgets('profile Library entry switches to the Library tab',
      (tester) async {
    final store = await _seededStore();
    await primeDownloads(tester);
    setPhone(tester);

    var index = 4; // You tab
    late StateSetter setTab;
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: Material(
          child: MaterialApp(
            theme: XcomixTheme.themeFor(false),
            home: StatefulBuilder(
              builder: (context, setState) {
                setTab = setState;
                return Scaffold(
                  body: IndexedStack(
                    index: index,
                    children: [
                      const Center(child: Text('Home tab')),
                      LibraryScreen(onGoBrowse: () {}),
                      const Center(child: Text('Social tab')),
                      const Center(child: Text('Browse tab')),
                      YouScreen(
                          onGoLibrary: () => setTab(() => index = 1)),
                    ],
                  ),
                  bottomNavigationBar: BottomNavigationBar(
                    currentIndex: index,
                    onTap: (i) => setTab(() => index = i),
                    items: const [
                      BottomNavigationBarItem(
                          icon: Icon(Icons.home), label: 'Home'),
                      BottomNavigationBarItem(
                          icon: Icon(Icons.bookmark), label: 'Library'),
                      BottomNavigationBarItem(
                          icon: Icon(Icons.groups), label: 'Social'),
                      BottomNavigationBarItem(
                          icon: Icon(Icons.grid_view), label: 'Browse'),
                      BottomNavigationBarItem(
                          icon: Icon(Icons.person), label: 'You'),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
    await _pumpFrames(tester);
    // The You tab is showing; the Library tab is not.
    expect(find.text('rifat100'), findsOneWidget);
    expect(find.text('Bookmarks (7)'), findsNothing);

    final tile = find.widgetWithText(ListTile, 'Library');
    await tester.scrollUntilVisible(tile, 200);
    await _pumpFrames(tester, frames: 2);
    await tester.tap(tile);
    await _pumpFrames(tester);

    // The SAME Library tab is now showing — no pushed route (the
    // bottom nav is still there), same counts as the You screen had.
    expect(find.descendant(of: find.byKey(const ValueKey('library-tab-Bookmarks')), matching: find.text('7')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('library-tab-History')), matching: find.text('7')), findsOneWidget);
    expect(find.text('Library'), findsWidgets); // nav label
    expect(find.byType(LibraryScreen), findsOneWidget);
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('profile Library fallback (no tab) pushes a Scaffold-wrapped copy',
      (tester) async {
    final store = await _seededStore();
    await primeDownloads(tester);
    setPhone(tester);

    await tester.pumpWidget(
        appShell(store, const Scaffold(body: YouScreen())));
    await _pumpFrames(tester);
    final tile = find.widgetWithText(ListTile, 'Library');
    await tester.scrollUntilVisible(tile, 200);
    await _pumpFrames(tester, frames: 2);
    await tester.tap(tile);
    await _pumpFrames(tester);

    // A pushed route, but a healthy one: AppBar + back button, dark
    // Scaffold behind the Library, and no "No Material" exception.
    expect(find.byType(LibraryScreen), findsOneWidget);
    expect(find.text('Library'), findsWidgets);
    expect(find.byType(AppBar), findsOneWidget);
    expect(find.byType(BackButton), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('library-tab-Bookmarks')), matching: find.text('7')), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, timeout: const Timeout(Duration(minutes: 2)));
}
