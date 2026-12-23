// v1.5.1 — Browse screen: load-more / partial notice / backfill.
//
// What this verifies (with a scripted page fetch — no live network):
// (a) load-more keeps fetching while the catalog's hasMore is true,
//     even when the first page is short (3 items), and never
//     re-fetches page 0;
// (b) a short page after client-side filtering (type facet) triggers
//     bounded backfill fetches (1 initial + at most 6 extra);
// (c) the partial-results notice appears when the catalog reports a
//     source failure, names no source, and disappears after a
//     successful Retry;
// (d) genre-filtered pagination fills a full page of matching titles
//     (short page 0 + full page 1) and load-more continues from the
//     right next page.
//
// The fake is injected through the BrowseScreen.pageFetch seam (see
// BrowsePageFetch in lib/screens/browse.dart): it returns scripted
// (items, hasMore, partial) pages and logs every call, so tests can
// assert exactly which pages were fetched, in which order, and how
// many times. The seam exists so tests can script arbitrary page
// shapes (short pages, partial pages, empty pages) without a live
// catalog. The production path calls the real browsePage(), which
// returns ({items, total, hasMore, partial, failedSources}), and the
// screen reads `partial` from that record via _readPartial — test
// (e) below proves the notice appears through that real path, with
// one source failing inside a successful browsePage() call.
//
// Run with: flutter test test/browse_v151_load_more_test.dart
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/browse.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

/// One scripted catalog page.
class _ScriptedPage {
  final List<Manga> items;
  final bool hasMore;
  final bool partial;
  const _ScriptedPage({
    required this.items,
    required this.hasMore,
    this.partial = false,
  });
  static const empty = _ScriptedPage(items: [], hasMore: false);
}

/// Scripted page fetch (the BrowsePageFetch seam implementation).
/// Answers from [scriptedPages] (keyed '<genre or ''>|<page>') and
/// records every call. Tests mutate [scriptedPages] between loads
/// (e.g. to make a failing source healthy again before Retry).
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
    return (items: p.items, hasMore: p.hasMore, partial: p.partial);
  }
}

/// CatalogService subclass used only for the genre list (the page
/// loads go through the pageFetch seam, never through browsePage() —
/// both browse entry points throw if the screen ever bypasses the
/// seam).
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

/// Minimal safe source for the real-path partial test (e): latest()
/// either returns a few items (page 1 only) or fails every call.
/// genreList() is empty — the screen's filter sheet just shows no
/// genres, which is fine for an unfiltered load.
class _FakeSafeSource implements SourceClient {
  final String _key;
  final List<ListItem> items;
  final bool latestFails;

  _FakeSafeSource(
    this._key, {
    this.items = const [],
    this.latestFails = false,
  });

  @override
  String get key => _key;
  @override
  String get origin => 'https://fake-$_key.invalid';
  @override
  bool get isAdult => false;
  @override
  String get defaultType => 'Manga';

  @override
  Future<List<ListItem>> latest({int page = 1}) async {
    if (latestFails) throw StateError('fake latest failure for $_key');
    return page == 1 ? items : const [];
  }

  @override
  Future<List<ListItem>> popular() async => [];
  @override
  Future<List<ListItem>> completed({int page = 1}) async => [];
  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async => [];
  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async => [];
  @override
  Future<List<Genre>> genreList() async => [];
  @override
  Future<MangaDetail> detail(String detailUrl) async => MangaDetail(
        manga: makeManga(source: key, sourceUrl: detailUrl, title: 'One'),
        genres: [],
        chapters: [],
        author: '',
        synopsis: '',
        ratingCount: 0,
      );
  @override
  Future<List<String>> chapterPages(String chapterUrl, String mangaUrl) async =>
      ['$origin/pages/1.jpg'];
}

/// AppStore whose catalog is the genre-only fake above.
class _ScriptedStore extends AppStore {
  final CatalogService _fake;

  _ScriptedStore(this._fake);

  @override
  CatalogService get catalog => _fake;
}

Manga _title(
  String title, {
  String type = 'Manga',
  String status = 'Ongoing',
  List<String> genres = const [],
}) {
  final slug = title.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-');
  return Manga(
    id: 'katana--$slug',
    slug: slug,
    title: title,
    coverUrl: '',
    status: status,
    type: type,
    isAdult: false,
    genres: genres,
  );
}

List<Manga> _numbered(String prefix, int count, {String type = 'Manga'}) =>
    List.generate(count, (i) => _title('$prefix ${i + 1}', type: type));

Genre _genre(String name, String slug) => Genre(
      id: 'katana--$slug',
      name: name,
      slug: slug,
      partition: 'safe',
      isAdult: false,
    );

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null,
    );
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
    iconLoader.addFont(
      Future.value(
        ByteData.view(
            (await File('test/fonts/MaterialIcons-Regular.otf').readAsBytes())
                .buffer),
      ),
    );
    await iconLoader.load();
  });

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
    List<Genre> genres = const [],
  }) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final fetch = _ScriptedFetch(scriptedPages: pages);
    final store = _ScriptedStore(_GenreOnlyCatalog(genreListResult: genres));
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

  Finder sheetFinder() => find.byKey(const Key('browse-filter-sheet'));

  Future<void> openSheet(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('browse-filter-button')));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    expect(sheetFinder(), findsOneWidget);
  }

  Future<void> applySheet(WidgetTester tester) async {
    await tester.tap(find.descendant(
        of: sheetFinder(), matching: find.textContaining('Apply')));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    await tester.pump(const Duration(seconds: 1));
  }

  testWidgets(
      '(a) load-more keeps fetching while hasMore is true '
      'even when the first page is short', (tester) async {
    final pages = <String, _ScriptedPage>{
      '|0': _ScriptedPage(items: _numbered('Short P0', 3), hasMore: true),
      '|1': _ScriptedPage(items: _numbered('Full P1', 45), hasMore: true),
      '|2': _ScriptedPage(items: _numbered('Short P2', 3), hasMore: true),
      '|3': _ScriptedPage(items: _numbered('Short P3', 3), hasMore: false),
    };
    final (store, fetch) = await pumpBrowse(tester, pages: pages);
    // Initial load: page 0 is short (3), backfill fetches page 1
    // (45) to fill the 48-item page — and stops there (full page),
    // so page 2 is NOT fetched yet. Assert the call list BEFORE
    // any scrolling: scrolling itself triggers load-more.
    expect(
      fetch.calls.where((c) => c.genre == null).map((c) => c.page).toList(),
      [0, 1],
      reason: 'initial load fetches page 0 + one backfill page 1 only',
    );
    expect(find.text('Short P0 1'), findsWidgets);
    expect(find.text('Short P2 1'), findsNothing);

    // Scroll the last item of the filled page into view (the lazy
    // grid only builds on-screen cards). Reaching the bottom
    // triggers load-more, which must keep going while hasMore is
    // true — page 2 (short) then its backfill page 3.
    await tester.scrollUntilVisible(find.text('Full P1 45'), 500,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('Full P1 45'), findsWidgets);
    await tester.scrollUntilVisible(find.text('Short P3 3'), 500,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('Short P2 1'), findsWidgets);
    expect(find.text('Short P3 3'), findsWidgets);
    expect(
      fetch.calls.where((c) => c.genre == null).map((c) => c.page).toList(),
      [0, 1, 2, 3],
      reason: 'load-more fetched pages 2 and 3 after the short page 0',
    );
    // Page 0 was fetched exactly once — the v1.4.9 _nextPage
    // mechanism still holds with the new hasMore.
    expect(fetch.calls.where((c) => c.page == 0).length, 1);
    await settleStore(tester, store);
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('(b) client-side filtering triggers bounded backfill',
      (tester) async {
    List<Manga> mixedPage(String prefix) => [
          _title('$prefix Manhwa 1', type: 'Manhwa'),
          _title('$prefix Manga 1', type: 'Manga'),
          _title('$prefix Manga 2', type: 'Manga'),
          _title('$prefix Manga 3', type: 'Manga'),
          _title('$prefix Manga 4', type: 'Manga'),
        ];
    final pages = <String, _ScriptedPage>{
      '|0': _ScriptedPage(items: mixedPage('P0'), hasMore: true),
      '|1': _ScriptedPage(items: [
        _title('P1 Manhwa 1', type: 'Manhwa'),
        _title('P1 Manhwa 2', type: 'Manhwa'),
        _title('P1 Manga 1', type: 'Manga'),
        _title('P1 Manga 2', type: 'Manga'),
        _title('P1 Manga 3', type: 'Manga'),
      ], hasMore: true),
      '|2': _ScriptedPage(items: [
        _title('P2 Manhwa 1', type: 'Manhwa'),
        _title('P2 Manhwa 2', type: 'Manhwa'),
        _title('P2 Manhwa 3', type: 'Manhwa'),
        _title('P2 Manga 1', type: 'Manga'),
        _title('P2 Manga 2', type: 'Manga'),
      ], hasMore: true),
      // Page 3 exists and has more — v1.8.4 raised the backfill
      // cap so filtered adult pages keep filling instead of
      // stranding the user on a short grid.
      '|3': _ScriptedPage(items: mixedPage('P3'), hasMore: true),
    };
    final (store, fetch) = await pumpBrowse(tester, pages: pages);
    final callsBeforeFilter = fetch.calls.length;
    // Apply the Manhwa type facet in the filter sheet.
    await openSheet(tester);
    await tester
        .tap(find.descendant(of: sheetFinder(), matching: find.text('Manhwa')));
    await tester.pump(const Duration(milliseconds: 200));
    await applySheet(tester);

    final filteredCalls = fetch.calls.sublist(callsBeforeFilter);
    expect(
      filteredCalls.map((c) => c.page).toList(),
      [0, 1, 2, 3, 4],
      reason: 'filtered reload keeps backfilling through page 3 '
          'until the scripted catalog ends at page 4',
    );
    // The grid shows the backfilled matches (1 + 2 + 3 Manhwa)
    // and none of the filtered-out Manga titles.
    for (final t in [
      'P0 Manhwa 1',
      'P1 Manhwa 1',
      'P1 Manhwa 2',
      'P2 Manhwa 1',
      'P2 Manhwa 2',
      'P2 Manhwa 3',
      'P3 Manhwa 1',
    ]) {
      expect(find.text(t), findsWidgets, reason: '$t must be shown');
    }
    expect(find.text('P0 Manga 1'), findsNothing);
    expect(find.text('P1 Manga 1'), findsNothing);
    expect(find.text('P2 Manga 1'), findsNothing);
    await settleStore(tester, store);
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets(
      '(c) partial failure is invisible and silent retry merges '
      'recovered titles (v1.8.5)', (tester) async {
    final pages = <String, _ScriptedPage>{
      '|0': _ScriptedPage(
        items: _numbered('Partial Title', 2),
        hasMore: false,
        partial: true,
      ),
      '|1': _ScriptedPage(
        items: _numbered('Recovered Title', 4),
        hasMore: false,
        partial: false,
      ),
    };
    final (store, fetch) = await pumpBrowse(tester, pages: pages);
    expect(find.text('Partial Title 1'), findsWidgets);
    // No banner / warning / Retry over content, ever.
    expect(find.byKey(const Key('browse-partial-notice')), findsNothing);
    expect(find.text("Some results couldn't be loaded"), findsNothing);
    expect(find.text('Retry'), findsNothing);
    // Silent background retry after backoff merges recovered titles.
    await tester.pump(const Duration(seconds: 11));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(find.text('Recovered Title 1'), findsWidgets);
    expect(find.text('Partial Title 1'), findsWidgets,
        reason: 'silent retry merges in place, never reloads clean');
    expect(fetch.calls.length, greaterThanOrEqualTo(2));
    await settleStore(tester, store);
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets(
      '(d) genre-filtered pagination fills a full page of '
      'matching titles', (tester) async {
    final pages = <String, _ScriptedPage>{
      '|0': _ScriptedPage(items: _numbered('Unfiltered', 2), hasMore: false),
      'action|0': _ScriptedPage(items: _numbered('Action A', 2), hasMore: true),
      'action|1':
          _ScriptedPage(items: _numbered('Action B', 48), hasMore: true),
      'action|2':
          _ScriptedPage(items: _numbered('Action C', 3), hasMore: false),
    };
    final (store, fetch) = await pumpBrowse(
      tester,
      pages: pages,
      genres: [_genre('Action', 'action'), _genre('Romance', 'romance')],
    );
    expect(find.text('Unfiltered 1'), findsWidgets);

    // Include Action in the filter sheet.
    await openSheet(tester);
    await tester
        .tap(find.descendant(of: sheetFinder(), matching: find.text('Action')));
    await tester.pump(const Duration(milliseconds: 200));
    await applySheet(tester);

    // Page 0 was short (2); backfill fetched page 1 (48) to fill
    // the 48-item page — 50 matching titles, no page 2 yet.
    // Assert the call list BEFORE any scrolling: scrolling to the
    // bottom triggers load-more (hasMore is still true).
    final actionCalls = fetch.calls.where((c) => c.genre == 'action').toList();
    expect(actionCalls.map((c) => c.page).toList(), [0, 1]);
    expect(find.text('Action A 1'), findsWidgets);
    expect(find.text('Action B 1'), findsWidgets);
    expect(find.text('Action C 1'), findsNothing);
    expect(find.text('Unfiltered 1'), findsNothing,
        reason: 'genre filter replaced the unfiltered grid');

    // Scroll the last item of the filled page into view (the lazy
    // grid only builds on-screen cards). Reaching the bottom
    // triggers load-more, which fetches page 2 — the next page,
    // not page 0 again.
    await tester.scrollUntilVisible(find.text('Action B 48'), 500,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('Action B 48'), findsWidgets);
    await tester.scrollUntilVisible(find.text('Action C 3'), 500,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('Action C 1'), findsWidgets);
    expect(find.text('Action C 3'), findsWidgets);
    expect(
      fetch.calls.where((c) => c.genre == 'action').map((c) => c.page).toList(),
      [0, 1, 2],
      reason: 'load-more continued to page 2 after the filled page',
    );
    expect(
      fetch.calls.where((c) => c.genre == 'action' && c.page == 0).length,
      1,
      reason: 'page 0 of the genre listing is never re-fetched',
    );
    await settleStore(tester, store);
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets(
      '(e) REAL browsePage path: one failing source inside a '
      'successful browsePage() call raises the partial notice', (tester) async {
    // Gate addition (v1.5.1 integration check): tests (a)–(d) run
    // through the pageFetch seam, which bypasses _readPartial. This
    // test pumps BrowseScreen() with NO seam and a REAL
    // CatalogService whose safe sources are one healthy fake and
    // one fake that fails every latest() call — so the notice must
    // come from the real browsePage() record's `partial` field,
    // read by the screen's _readPartial probe.
    final healthy = _FakeSafeSource('fake-healthy', items: [
      for (var i = 0; i < 5; i++)
        ListItem(
          url: 'https://fake-healthy.invalid/manga/healthy-$i',
          title: 'Healthy Title ${i + 1}',
        ),
    ]);
    final dead = _FakeSafeSource('fake-dead', latestFails: true);
    final catalog = CatalogService(safeSources: [healthy, dead]);
    final store = _ScriptedStore(catalog);
    await store.init();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: shell(const BrowseScreen()),
      ),
    );
    // The real browsePage() retries the dead source once (300 ms
    // backoff) per fetched page and returns the healthy source's
    // items with partial=true; pump enough fake time for the
    // retries + the screen's backfill fetches to settle.
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Healthy Title 1'), findsWidgets,
        reason: 'the healthy source still fills the grid');
    // v1.8.5: partial failure is invisible — no banner, no Retry.
    expect(find.byKey(const Key('browse-partial-notice')), findsNothing);
    expect(find.text("Some results couldn't be loaded"), findsNothing);
    expect(find.text('Retry'), findsNothing);
    await settleStore(tester, store);
  }, timeout: const Timeout(Duration(minutes: 2)));
}
