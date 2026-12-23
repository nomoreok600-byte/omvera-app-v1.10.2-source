// v1.7.4 — Audit-pass fixes: search cross-page dedup, filter-sheet
// Retry for a failed genre load, and the Random button's missing
// deadline.
//
// USER (2026-12-03 ~01:46 + ~01:54): "Fix other issues bug you can
// find level no bugs ... Fix anything that is an problem even its
// Small." The audit found these three real bugs (plus two unbounded
// awaits fixed with one-liners — see the notes):
//
// (1) SEARCH REPEATS TITLES ON SCROLL. Search shared the Latest
//     duplication pattern v1.7.2 fixed for Home Latest: the sites'
//     own search pages overlap, so `_searchMore` appended the same
//     manga key again on the next page. The fix mirrors v1.7.2 —
//     `_seenIds` dedups appends, and a page of pure duplicates
//     advances to the next catalog page (bounded 4 attempts) instead
//     of stopping early.
// (2) FILTER SHEET DEAD END (v1.5.2 B15, never fixed). A failed
//     genre load left the sheet with only "Genres could not be
//     loaded" and no way back — `_loadGenres` only ran in initState.
//     The sheet now has a Retry that re-runs the load in place.
// (3) RANDOM HAD NO DEADLINE. `_goRandom` awaited
//     `catalog.random()` with no timeout — the catalog's stacked
//     fallback chain can run for minutes, and the button sat on its
//     loading spinner with no way back. Now `.timeout(60s)`; the
//     catch shows the friendly SnackBar and resets the button.
//
// What these tests lock in:
// (1) a scripted overlapping search: page 1 repeats 24 of page 0
//     and adds 24 new, page 2 is pure duplicates, page 3 adds 10
//     new — the grid ends with 82 UNIQUE cards, never a repeat;
// (2) genre load fails once, then succeeds: the sheet shows Retry,
//     tapping it shows the genre chips in place;
// (3) a `random()` that never completes: after 61 s of fake time
//     the button is back and the friendly SnackBar shows.
//
// The second unbounded await (`_reresolve` in home.dart, the
// background Continue-card cover refresh) has no dedicated test:
// it is the same one-line `.timeout(90s)` pattern as the Random
// fix, and driving it needs a hanging detail fetch behind a
// Continue card — noted in V174-ASSEMBLY-NOTES.md, not guessed at.
//
// Run with: flutter test test/v174_audit_fixes_test.dart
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
import 'package:xcomix/main.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/browse.dart';
import 'package:xcomix/screens/search.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';
import 'package:xcomix/widgets.dart';

Manga _manga(String id, String title) => Manga(
      id: id,
      slug: id.split('--').last,
      title: title,
      coverUrl: '',
      status: 'Ongoing',
      type: 'Manga',
      isAdult: false,
    );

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
}

class _TestStore extends AppStore {
  final CatalogService _fake;
  _TestStore(this._fake);

  @override
  CatalogService get catalog => _fake;
}

/// Scripted catalog search: [scriptedPages] keyed by the catalog page
/// number the screen asks for (page 0 = first search).
class _PagedSearchCatalog extends CatalogService {
  _PagedSearchCatalog(this.scriptedPages);

  final Map<int, List<Manga>> scriptedPages;

  /// Catalog pages the screen asked for, in order — proves which
  /// pages the dedup loop actually fetched.
  final List<int> calls = [];

  @override
  Future<
      ({
        List<Manga> items,
        int total,
        bool partial,
        List<String> failedSources,
      })> search(
    String q, {
    int page = 0,
    int limit = 48,
    bool adult = false,
  }) async {
    calls.add(page);
    final items = scriptedPages[page] ?? const <Manga>[];
    return (
      items: items,
      total: items.length,
      partial: false,
      failedSources: const <String>[],
    );
  }
}

/// Source whose genre list fails on the first call, then succeeds.
/// Titles always load, so the Browse grid is usable throughout.
class _RetryGenreSource implements SourceClient {
  int genreCalls = 0;

  @override
  String get key => 'katana';
  @override
  String get origin => 'https://retry-fake.invalid';
  @override
  bool get isAdult => false;
  @override
  String get defaultType => 'Manga';

  List<ListItem> get _items => [
        ListItem(
            url: '$origin/manga/alpha',
            title: 'Alpha',
            coverUrl: '',
            status: 'Ongoing',
            genres: const []),
        ListItem(
            url: '$origin/manga/beta',
            title: 'Beta',
            coverUrl: '',
            status: 'Ongoing',
            genres: const []),
      ];

  @override
  Future<List<ListItem>> latest({int page = 1}) async =>
      page == 1 ? _items : [];
  @override
  Future<List<ListItem>> popular() async => _items;
  @override
  Future<List<ListItem>> completed({int page = 1}) async => _items;
  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async => _items;
  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async =>
      _items;

  @override
  Future<List<Genre>> genreList() async {
    genreCalls++;
    if (genreCalls == 1) throw StateError('fake genre failure');
    return [
      Genre(
          id: 'katana--action',
          name: 'Action',
          slug: 'action',
          partition: 'safe',
          isAdult: false),
      Genre(
          id: 'katana--romance',
          name: 'Romance',
          slug: 'romance',
          partition: 'safe',
          isAdult: false),
    ];
  }

  @override
  Future<MangaDetail> detail(String detailUrl) async => MangaDetail(
        manga: makeManga(source: key, sourceUrl: detailUrl, title: 'Alpha'),
        genres: const [],
        chapters: const [],
        author: '',
        synopsis: '',
        ratingCount: 0,
      );

  @override
  Future<List<String>> chapterPages(
          String chapterUrl, String mangaUrl) async =>
      [];
}

/// Minimal healthy source (copied from audit_part1_fixes_test.dart's
/// `_FakeSource`) for the MainShell pump in the Random test.
class _AuditFakeSource implements SourceClient {
  final bool adult;
  _AuditFakeSource({this.adult = false});

  @override
  String get key => adult ? 'buddy' : 'katana';
  @override
  String get origin => 'https://fake.invalid';
  @override
  bool get isAdult => adult;
  @override
  String get defaultType => 'Manga';

  List<ListItem> get _items => [
        ListItem(
            url: '$origin/manga/${adult ? 'adult-one' : 'safe-one'}',
            title: adult ? 'Adult One' : 'Safe One'),
        ListItem(
            url: '$origin/manga/${adult ? 'adult-two' : 'safe-two'}',
            title: adult ? 'Adult Two' : 'Safe Two'),
      ];

  @override
  Future<List<ListItem>> latest({int page = 1}) async => _items;
  @override
  Future<List<ListItem>> popular() async => _items;
  @override
  Future<List<ListItem>> completed({int page = 1}) async => _items;
  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async => _items
      .where((i) => i.title.toLowerCase().contains(q.toLowerCase()))
      .toList();
  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async =>
      _items;
  @override
  Future<List<Genre>> genreList() async => [
        Genre(
            id: 'action',
            name: 'Action',
            slug: 'action',
            partition: 'safe',
            isAdult: false),
        Genre(
            id: 'romance-a',
            name: 'Romance',
            slug: 'romance',
            partition: 'adult',
            isAdult: true),
      ];
  @override
  Future<MangaDetail> detail(String detailUrl) async => MangaDetail(
        manga: makeManga(
            source: key,
            sourceUrl: detailUrl,
            title: adult ? 'Adult One' : 'Safe One',
            isAdult: adult),
        genres: const [],
        chapters: [
          Chapter(
              id: '$detailUrl/c1',
              mangaId: 'x',
              number: '1',
              title: 'Chapter 1'),
        ],
        author: '',
        synopsis: '',
        ratingCount: 0,
      );
  @override
  Future<List<String>> chapterPages(String chapterUrl, String mangaUrl) async =>
      ['$origin/pages/1.jpg'];
}

/// Catalog whose `random()` never completes — a pick that stalls
/// forever, the way a hung source chain stalls on a slow connection.
class _HangingRandomCatalog extends CatalogService {
  _HangingRandomCatalog()
      : super(
          safeSources: [_AuditFakeSource()],
          adultSources: [_AuditFakeSource(adult: true)],
        );

  @override
  Future<Manga> random({bool adult = false}) => Completer<Manga>().future;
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
    tmpDocs = await Directory.systemTemp.createTemp('xcomix-v174-audit-');
    PathProviderPlatform.instance = _FakePathProvider(tmpDocs.path);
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
  });

  void setPhone(WidgetTester tester) {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Future<void> settleProbes(WidgetTester tester) async {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
  }

  Future<void> settleStore(WidgetTester tester, AppStore store) async {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(seconds: 2));
    });
    await tester.pump(const Duration(seconds: 6));
    store.dispose();
  }

  Future<void> settleAndDispose(WidgetTester tester, AppStore store) async {
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(seconds: 2));
    });
    await tester.pump(const Duration(seconds: 6));
    store.dispose();
  }

  List<String> cardIds(WidgetTester tester) => tester
      .widgetList<MangaCard>(find.byType(MangaCard))
      .map((c) => c.manga.id)
      .toList();

  // ------------------------------------------------------------------
  // (1) Search cross-page dedup
  // ------------------------------------------------------------------
  testWidgets('search: overlapping pages never repeat a title; a '
      'pure-duplicate page advances', (tester) async {
    // Page 0: 48 titles. Page 1: 24 repeats of page 0 + 24 new.
    // Page 2: 48 pure duplicates (full page — must advance, not
    // stop). Page 3: 10 new (partial page — ends the run).
    //
    // NOTE: GridView.builder only builds the visible cards (~12 at
    // 390dp), so the test cannot count 48 cards with a finder. It
    // sweeps the grid top-to-bottom instead, collecting the manga
    // ids built at each step: a repeated title would appear twice
    // in one viewport (per-step duplicate) and in the union.
    List<Manga> pageItems(int from, int to) => [
          for (var i = from; i <= to; i++) _manga('katana--t$i', 'Title $i'),
        ];
    final catalog = _PagedSearchCatalog({
      0: pageItems(0, 47),
      1: [...pageItems(24, 47), ...pageItems(48, 71)],
      2: pageItems(0, 47),
      3: pageItems(72, 81),
    });
    setPhone(tester);
    final store = _TestStore(catalog);
    await store.init();
    await settleProbes(tester);
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: const Scaffold(body: SearchScreen()),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    await tester.enterText(find.byType(TextField), 'test');
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 300));
    expect(cardIds(tester), isNotEmpty,
        reason: 'page 0 renders its first titles');
    expect(catalog.calls, [0], reason: 'only the first search ran so far');

    final seen = <String>{};

    /// Sweep the grid top-to-bottom, collecting every card id built
    /// along the way. Scrolling triggers the loads as it goes (the
    /// list grows under the sweep), so the intermediate page counts
    /// can't be observed separately — the proof is the exact call
    /// sequence plus the final unique union.
    for (var i = 0; i < 20; i++) {
      final ids = cardIds(tester);
      expect(ids.toSet(), hasLength(ids.length),
          reason: 'no duplicate card in one viewport (step $i)');
      seen.addAll(ids);
      await tester.drag(find.byType(GridView), const Offset(0, -500));
      await tester.pump(const Duration(milliseconds: 200));
    }
    // One last collect at the resting position (bottom).
    final ids = cardIds(tester);
    expect(ids.toSet(), hasLength(ids.length),
        reason: 'no duplicate card in the final viewport');
    seen.addAll(ids);

    expect(catalog.calls, [0, 1, 2, 3],
        reason: 'page 1 fetched on scroll; the pure-duplicate page 2 '
            'was skipped by advancing to page 3, not stopped on');
    expect(seen, hasLength(82),
        reason: '48 + 24 + 10 unique titles; page 1 repeats and the '
            'pure-duplicate page contributed nothing');
    await settleStore(tester, store);
  });

  // ------------------------------------------------------------------
  // (2) Filter-sheet Retry for a failed genre load
  // ------------------------------------------------------------------
  testWidgets('filter sheet: Retry reloads genres after a failed load',
      (tester) async {
    final source = _RetryGenreSource();
    final store = _TestStore(CatalogService(
      safeSources: [source],
      adultSources: [source],
    ));
    await store.init();
    setPhone(tester);
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: Scaffold(
            appBar: AppBar(
              backgroundColor: Colors.transparent,
              elevation: 0,
              title: const Text('Browse'),
            ),
            body: const BrowseScreen(),
          ),
        ),
      ),
    );
    // Fake catalog answers instantly; a few pumps for the async
    // loads to land and the grid to build.
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 200));
      if (find.byType(MangaCard).evaluate().isNotEmpty) break;
    }
    expect(find.text('Alpha'), findsWidgets,
        reason: 'titles load independently of the failed genre load');
    expect(source.genreCalls, 1,
        reason: 'initState ran the genre load once and it failed');

    await tester.tap(find.byKey(const Key('browse-filter-button')));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    final sheet = find.byKey(const Key('browse-filter-sheet'));
    expect(sheet, findsOneWidget);
    expect(
        find.descendant(
            of: sheet,
            matching: find.text('Genres could not be loaded. Titles still '
                'load without a genre filter.')),
        findsOneWidget,
        reason: 'the failed load shows the honest note, not a dead sheet');
    await tester.tap(
        find.descendant(of: sheet, matching: find.text('Retry')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.descendant(of: sheet, matching: find.text('Action')),
        findsOneWidget,
        reason: 'Retry re-runs the load and the chips appear in place');
    expect(find.descendant(of: sheet, matching: find.text('Romance')),
        findsOneWidget);
    expect(source.genreCalls, 2, reason: 'Retry re-ran the genre load');
    await settleStore(tester, store);
  });

  // ------------------------------------------------------------------
  // (3) Random button timeout
  // ------------------------------------------------------------------
  testWidgets('random: a pick that never completes times out at 60 s '
      'and the button resets', (tester) async {
    setPhone(tester);
    final store = _TestStore(_HangingRandomCatalog());
    await store.init();
    await store.setMode(ContentMode.safe);
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: const MainShell(),
        ),
      ),
    );
    var shown = false;
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 300));
      if (find.text('Safe One').evaluate().isNotEmpty) {
        shown = true;
        break;
      }
    }
    expect(shown, isTrue, reason: 'home must show titles');
    expect(find.byTooltip('Random'), findsOneWidget);

    await tester.tap(find.byTooltip('Random'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byTooltip('Random'), findsNothing,
        reason: 'while the pick hangs the button shows its loading state');

    // The 60 s deadline fires in fake time; the catch shows the
    // friendly SnackBar and resets the button.
    await tester.pump(const Duration(seconds: 61));
    expect(find.text('Could not load a random title. Please try again.'),
        findsOneWidget,
        reason: 'a hung random pick ends with the friendly message, '
            'never a permanent spinner or the raw exception');
    expect(find.byTooltip('Random'), findsOneWidget,
        reason: 'the button resets so the user can tap again');
    await settleAndDispose(tester, store);
  }, timeout: const Timeout(Duration(minutes: 2)));
}
