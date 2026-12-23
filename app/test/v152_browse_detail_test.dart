// v1.5.2 — Browse / Search / Detail audit regressions (Fix Agent B).
//
// Every test here reproduces a defect found by auditing the v1.5.1 tree
// BEFORE fixing it, and must FAIL on the old tree and PASS on the new
// tree (verified by temporarily reverting each fix — see the report).
// The last group (HentaiDB) is verification, not a regression: the
// v1.5.1 gate fix is already in the tree, and these tests lock it in
// through the real CatalogService with fakes (the VM gets 403 from the
// live site, so no live verification is claimed here).
//
// Run with:
//   TMPDIR=~/workspace/.tmp-flutter-b flutter test test/v152_browse_detail_test.dart
import 'dart:async';
import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/downloads.dart';
import 'package:xcomix/image_scraper.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/browse.dart';
import 'package:xcomix/screens/detail.dart';
import 'package:xcomix/screens/search.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';
import 'package:xcomix/widgets.dart';

// ---------------------------------------------------------------------------
// Shared helpers (top level — Dart has no local classes)
// ---------------------------------------------------------------------------

Manga _title(
  String title, {
  String type = 'Manga',
  String status = 'Ongoing',
  List<String> genres = const [],
  int views = 0,
  bool isAdult = false,
}) {
  final slug = title.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-');
  return Manga(
    id: '${isAdult ? 'hentaifox' : 'katana'}--$slug',
    slug: slug,
    title: title,
    coverUrl: '',
    status: status,
    type: type,
    isAdult: isAdult,
    genres: genres,
    views: views,
  );
}

Genre _genre(String name, String slug, {String partition = 'safe'}) => Genre(
      id: 'x--$slug',
      name: name,
      slug: slug,
      partition: partition,
      isAdult: partition == 'adult',
    );

ListItem _item(String source, String n) => ListItem(
      title: '$source title $n',
      url: 'https://fake-$source.invalid/t$n',
      coverUrl: '',
    );

/// AppStore whose catalog is injected.
class _TestStore extends AppStore {
  final CatalogService _fake;
  _TestStore(this._fake);

  @override
  CatalogService get catalog => _fake;
}

class _FakePathProvider extends PathProviderPlatform {
  final String docsPath;
  _FakePathProvider(this.docsPath);

  @override
  Future<String?> getApplicationDocumentsPath() async => docsPath;

  @override
  Future<String?> getTemporaryPath() async => docsPath;
}

Widget _shell(Widget child) {
  return MaterialApp(
    theme: XcomixTheme.themeFor(false),
    home: Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        title: const Text('Test'),
      ),
      body: child,
    ),
  );
}

Future<void> _settleStore(WidgetTester tester, AppStore store) async {
  await tester.runAsync(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  await tester.pump(const Duration(seconds: 6));
  await tester.runAsync(() async {
    await Future<void>.delayed(const Duration(milliseconds: 300));
  });
  store.dispose();
}

/// Scripted page fetch (the BrowseScreen.pageFetch seam).
class _ScriptedFetch {
  final Map<String, ({List<Manga> items, bool hasMore, bool partial})>
      scriptedPages;
  _ScriptedFetch({required this.scriptedPages});

  Future<({List<Manga> items, bool hasMore, bool partial})> call({
    required AppStore store,
    required int page,
    required String? genre,
  }) async {
    final p = scriptedPages['${genre ?? ''}|$page'] ??
        (items: <Manga>[], hasMore: false, partial: false);
    return p;
  }
}

/// Catalog that answers genres() partition-aware, exactly like the
/// real CatalogService does: genres(adult: false) returns ONLY safe
/// sources' genres, genres(adult: true) ONLY adult sources' genres.
/// browse/browsePage throw: page loads go through the seam.
class _PartitionGenresCatalog extends CatalogService {
  final List<Genre> safeGenres;
  final List<Genre> adultGenres;
  _PartitionGenresCatalog({
    required this.safeGenres,
    required this.adultGenres,
  });

  @override
  Future<List<Genre>> genres({bool adult = false}) async =>
      adult ? adultGenres : safeGenres;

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

/// Catalog whose search() is fully scripted: per-query completers for
/// the stale-result test, per-page lists for load-more, and an
/// `adult` recorder for the chooser test.
class _ScriptedSearchCatalog extends CatalogService {
  final Map<String, Completer<List<Manga>>> pending = {};
  final List<Manga> Function(String q, int page)? pagesFor;
  final List<bool> adultSeen = [];
  List<Manga> Function(String q)? instantFor;

  _ScriptedSearchCatalog({this.pagesFor});

  @override
  // v1.5.2 sequenced item 3: search() now returns
  // ({items, total, partial, failedSources}) — this scripted
  // override returns the new record with partial: false (a scripted
  // search never fails a source), so the file still compiles and the
  // S1–S4 tests keep their behaviour.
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
    adultSeen.add(adult);
    final held = pending[q];
    if (held != null) {
      final items = await held.future;
      return (
        items: items,
        total: items.length,
        partial: false,
        failedSources: const <String>[]
      );
    }
    if (pagesFor != null) {
      final items = pagesFor!(q, page);
      return (
        items: items,
        total: items.length,
        partial: false,
        failedSources: const <String>[]
      );
    }
    final items = instantFor?.call(q) ?? const <Manga>[];
    return (
      items: items,
      total: items.length,
      partial: false,
      failedSources: const <String>[]
    );
  }
}

const _foxCoverThumb = 'https://i3.hentaifox.com/005/4224636/thumb.jpg';
const _foxCoverFull = 'https://i3.hentaifox.com/005/4224636/cover.jpg';
const _foxDetailUrl = 'https://hentaifox.com/gallery/4224636/';
const _longTitle =
    'A Very Long Title That Keeps Going On And On Past Fifty Characters X';

MangaDetail _cannedDetail({int chapters = 60, String? title}) {
  final manga = makeManga(
    source: 'hentaifox',
    sourceUrl: title == null
        ? _foxDetailUrl
        : 'https://hentaifox.com/gallery/${title.length}999/',
    title: title ?? _longTitle,
    coverUrl: _foxCoverThumb,
    status: 'Ongoing',
    type: 'Gallery',
    isAdult: true,
  );
  return MangaDetail(
    manga: manga,
    genres: const [],
    chapters: List<Chapter>.generate(
      chapters,
      (i) => Chapter(
        id: '$_foxDetailUrl${i + 1}/',
        mangaId: manga.id,
        number: '${i + 1}',
        title: 'Chapter ${i + 1}',
      ),
    ),
    author: 'Some Author',
    synopsis: 'A synopsis.',
    ratingCount: 0,
  );
}

class _DetailSource implements SourceClient {
  final MangaDetail canned;
  _DetailSource(this.canned);

  @override
  String get key => 'hentaifox';
  @override
  String get origin => 'https://hentaifox.com';
  @override
  bool get isAdult => true;
  @override
  String get defaultType => 'Gallery';

  @override
  Future<List<ListItem>> latest({int page = 1}) async => [];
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
  Future<MangaDetail> detail(String detailUrl) async => canned;
  @override
  Future<List<String>> chapterPages(String chapterUrl, String mangaUrl) async =>
      [];
}

/// Minimal SourceClient fake with per-method scripted behaviour.
class _FakeSource implements SourceClient {
  @override
  final String key;
  @override
  final String origin;
  @override
  final bool isAdult;
  @override
  final String defaultType;
  int searchCalls = 0;
  int searchFailuresLeft;
  final bool searchNeverCompletes;
  final List<ListItem> searchItems;
  final List<Genre> genreEntries;
  final bool genreListFails;
  final Map<String, List<ListItem>> genrePages;
  final List<String> browseGenreSlugs = [];
  int browseGenreCalls = 0;

  _FakeSource(
    this.key, {
    this.searchFailuresLeft = 0,
    this.searchNeverCompletes = false,
    this.searchItems = const [],
    this.genreEntries = const [],
    this.genreListFails = false,
    this.genrePages = const {},
    bool adult = false,
    String type = 'Manga',
  })  : origin = 'https://fake-$key.invalid',
        isAdult = adult,
        defaultType = type;

  @override
  Future<List<ListItem>> latest({int page = 1}) async => [];
  @override
  Future<List<ListItem>> popular() async => [];
  @override
  Future<List<ListItem>> completed({int page = 1}) async => [];
  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async {
    searchCalls++;
    if (searchNeverCompletes) {
      return Completer<List<ListItem>>().future;
    }
    if (searchFailuresLeft > 0) {
      searchFailuresLeft--;
      throw StateError('fake search failure for $key');
    }
    return searchItems;
  }

  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async {
    browseGenreCalls++;
    browseGenreSlugs.add(genre);
    return genrePages['$genre/$page'] ?? const [];
  }

  @override
  Future<List<Genre>> genreList() async {
    if (genreListFails) throw StateError('fake genreList failure $key');
    return genreEntries;
  }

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
      [];
}

/// Source whose browseGenre always fails (the live HentaiDB 403), but
/// whose genreList also fails — so the catalog treats it as unknown.
class _FailingGenreSource implements SourceClient {
  @override
  final String key;
  int browseGenreCalls = 0;
  _FailingGenreSource(this.key);

  @override
  String get origin => 'https://fake-$key.invalid';
  @override
  bool get isAdult => true;
  @override
  String get defaultType => 'Gallery';

  @override
  Future<List<ListItem>> latest({int page = 1}) async => [];
  @override
  Future<List<ListItem>> popular() async => [];
  @override
  Future<List<ListItem>> completed({int page = 1}) async => [];
  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async => [];
  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async {
    browseGenreCalls++;
    throw StateError('fake 403 for $key');
  }

  @override
  Future<List<Genre>> genreList() async =>
      throw StateError('fake genreList failure $key');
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
      [];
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
    tmpDocs = await Directory.systemTemp.createTemp('xcomix-v152-test-');
    PathProviderPlatform.instance = _FakePathProvider(tmpDocs.path);
    await DownloadManager.instance.init();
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

  Future<_TestStore> pumpBrowse(
    WidgetTester tester, {
    required _ScriptedFetch fetch,
    required CatalogService catalog,
    bool adultMode = false,
    String? browseContent,
  }) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = _TestStore(catalog);
    await store.init();
    if (adultMode) {
      await store.setMode(ContentMode.adult);
      if (browseContent != null) {
        await store.setBrowseContent(browseContent);
      }
    }
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: _shell(BrowseScreen(pageFetch: fetch.call)),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    await tester.pump(const Duration(seconds: 1));
    return store;
  }

  Finder sheetFinder() => find.byKey(const Key('browse-filter-sheet'));

  Future<void> openSheet(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('browse-filter-button')));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    expect(sheetFinder(), findsOneWidget);
  }

  Future<_TestStore> pumpSearch(
    WidgetTester tester, {
    required CatalogService catalog,
    bool adultMode = false,
    String? browseContent,
  }) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = _TestStore(catalog);
    await store.init();
    if (adultMode) {
      await store.setMode(ContentMode.adult);
      if (browseContent != null) {
        await store.setBrowseContent(browseContent);
      }
    }
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: _shell(const SearchScreen()),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    return store;
  }

  Future<_TestStore> pumpDetail(
    WidgetTester tester, {
    int chapters = 60,
    String? title,
  }) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final canned = _cannedDetail(chapters: chapters, title: title);
    final store = _TestStore(CatalogService(
      safeSources: [_DetailSource(canned)],
      adultSources: [_DetailSource(canned)],
    ));
    await store.init();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: DetailScreen(manga: canned.manga),
        ),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    await tester.pump(const Duration(seconds: 1));
    return store;
  }

  group('browse (v1.5.2)', () {
    testWidgets(
        '(B1) adult mode + Safe chooser: safe genres are offered in the '
        'filter sheet', (tester) async {
      // Reproduces the v1.5.1 defect: _loadGenres called
      // genres(adult: store.adult) only, so in adult app mode the
      // merged list held adult genres only and _visibleGenres for the
      // Safe chooser was empty — the sheet said "Genres could not be
      // loaded" and no safe genre could ever be picked.
      final store = await pumpBrowse(
        tester,
        fetch: _ScriptedFetch(scriptedPages: {
          '|0': (items: <Manga>[], hasMore: false, partial: false),
        }),
        catalog: _PartitionGenresCatalog(
          safeGenres: [_genre('Action', 'action')],
          adultGenres: [_genre('Anal', 'anal', partition: 'adult')],
        ),
        adultMode: true,
        browseContent: 'safe',
      );
      await openSheet(tester);
      expect(find.descendant(of: sheetFinder(), matching: find.text('Action')),
          findsOneWidget,
          reason: 'Safe chooser in adult mode must offer safe genres');
      expect(find.descendant(of: sheetFinder(), matching: find.text('Anal')),
          findsNothing,
          reason: 'Safe chooser must not offer adult genres');
      await _settleStore(tester, store);
    });

    testWidgets('(B2) genre-filtered "Most popular" actually sorts by views',
        (tester) async {
      // Reproduces the v1.5.1 defect: with included genres the
      // catalog serves its genre listing in its own order and the
      // screen never sorted it, so the "Most popular" pill was a lie
      // — the grid stayed in listing order.
      final store = await pumpBrowse(
        tester,
        fetch: _ScriptedFetch(scriptedPages: {
          '|0': (items: <Manga>[], hasMore: false, partial: false),
          'action|0': (
            items: [
              _title('Quiet One', views: 10),
              _title('Popular Hit', views: 500),
              _title('Mid Title', views: 100),
            ],
            hasMore: false,
            partial: false,
          ),
        }),
        catalog: _PartitionGenresCatalog(
          safeGenres: [_genre('Action', 'action')],
          adultGenres: const [],
        ),
      );
      await openSheet(tester);
      await tester.tap(
          find.descendant(of: sheetFinder(), matching: find.text('Action')));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.descendant(
          of: sheetFinder(), matching: find.text('Most popular')));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.descendant(
          of: sheetFinder(), matching: find.textContaining('Apply')));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      await tester.pump(const Duration(seconds: 1));
      final cards = tester
          .widgetList<MangaCard>(find.byType(MangaCard))
          .map((c) => c.manga.title)
          .toList();
      expect(cards, isNotEmpty);
      expect(cards.first, 'Popular Hit',
          reason: 'Most popular must put the highest-views title first');
      expect(cards, ['Popular Hit', 'Mid Title', 'Quiet One']);
      await _settleStore(tester, store);
    });
  });

  group('search (v1.5.2)', () {
    testWidgets('(S1) a slow earlier query never overwrites a later one',
        (tester) async {
      // Reproduces the v1.5.1 defect: _search had no generation
      // guard, so when "alpha" (slow) resolved after "beta" (fast),
      // the grid showed alpha's results for beta's query.
      final catalog = _ScriptedSearchCatalog();
      catalog.pending['alpha'] = Completer<List<Manga>>();
      catalog.instantFor =
          (q) => q == 'beta' ? [_title('Beta Title')] : const <Manga>[];
      final store = await pumpSearch(tester, catalog: catalog);
      await tester.enterText(find.byType(TextField), 'alpha');
      await tester.pump(const Duration(milliseconds: 600));
      await tester.enterText(find.byType(TextField), 'beta');
      await tester.pump(const Duration(milliseconds: 600));
      // Beta already resolved; now the stale alpha response lands.
      catalog.pending['alpha']!.complete([_title('Alpha Title')]);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Beta Title'), findsOneWidget,
          reason: 'the latest query wins');
      expect(find.text('Alpha Title'), findsNothing,
          reason: 'the stale alpha response must be dropped');
      await _settleStore(tester, store);
    });

    testWidgets(
        '(S2) adult mode + Safe browse chooser searches safe titles only',
        (tester) async {
      // Reproduces the v1.5.1 defect: SearchScreen passed
      // adult: store.adult unconditionally, so in adult app mode
      // search was adult-only even when the Browse chooser was on
      // Safe — safe titles were unsearchable.
      final catalog = _ScriptedSearchCatalog();
      catalog.instantFor = (q) => [_title('Safe Hit')];
      final store = await pumpSearch(
        tester,
        catalog: catalog,
        adultMode: true,
        browseContent: 'safe',
      );
      await tester.enterText(find.byType(TextField), 'safe hit');
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Safe Hit'), findsOneWidget);
      expect(catalog.adultSeen, isNotEmpty);
      expect(catalog.adultSeen.last, isFalse,
          reason: 'Safe chooser must search the safe partition');
      await _settleStore(tester, store);
    });

    testWidgets('(S3) search pages beyond the first 48 results',
        (tester) async {
      // Reproduces the v1.5.1 defect: SearchScreen fetched page 0
      // only (limit 48) with no load-more, so a query with more than
      // 48 matches silently truncated.
      final catalog = _ScriptedSearchCatalog(pagesFor: (q, page) {
        if (page == 0) {
          return List.generate(48, (i) => _title('Result ${i + 1}'));
        }
        return [_title('Result 49'), _title('Result 50')];
      });
      final store = await pumpSearch(tester, catalog: catalog);
      await tester.enterText(find.byType(TextField), 'result');
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Result 1'), findsOneWidget);
      await tester.drag(find.byType(GridView), const Offset(0, -6000));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.drag(find.byType(GridView), const Offset(0, -6000));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 300));
      }
      expect(find.text('Result 49'), findsOneWidget,
          reason: 'scrolling must load the next search page');
      await _settleStore(tester, store);
    });

    testWidgets('(S4) SearchScreen builds on a store that never ran init()',
        (tester) async {
      // Regression for the v1.5.2 S2 fix: reading store.browseContent
      // in didChangeDependencies threw LateInitializationError on the
      // first build when the store's prefs were never initialised
      // (the audit harness pumps SearchScreen on a bare AppStore),
      // leaving the screen blank — no hint, no results. The chooser
      // read must degrade to "unknown" instead of crashing.
      final catalog = _ScriptedSearchCatalog();
      final store = _TestStore(catalog);
      // Deliberately NO store.init() — _prefs is still late-unassigned.
      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        ChangeNotifierProvider<AppStore>.value(
          value: store,
          child: _shell(const SearchScreen()),
        ),
      );
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Type at least 2 characters to search.'), findsOneWidget,
          reason: 'the screen must render its hint, not a build error');
      await _settleStore(tester, store);
    });
  });

  group('detail (v1.5.2)', () {
    testWidgets('(D1) hero uses the full-size cover, not the thumbnail',
        (tester) async {
      // Reproduces the v1.5.1 defect: DetailScreen._heroSliver fed
      // m.coverUrl straight to ScrapedImage, while Home's hero uses
      // heroCoverUrl() — a HentaiFox thumb.jpg (or a ManhuaHot
      // -175x238 thumb) was stretched full-bleed across the 400px
      // hero instead of the full cover.
      final store = await pumpDetail(tester);
      final images = tester.widgetList<ScrapedImage>(find.byType(ScrapedImage));
      expect(images, isNotEmpty, reason: 'hero must render a cover');
      for (final w in images) {
        expect(w.url, _foxCoverFull,
            reason: 'hero must use heroCoverUrl (thumb -> cover)');
      }
      await _settleStore(tester, store);
    });

    testWidgets('(D2) long hero title steps down instead of staying 28dp',
        (tester) async {
      // Reproduces the v1.5.1 defect: the detail hero title used
      // displayLarge (28dp) at every length, while Home's hero steps
      // down (19 / 17 / 16dp) so long titles fit without ellipsis.
      final store = await pumpDetail(tester);
      final heroTitle = tester.widget<Text>(find.descendant(
          of: find.byType(FlexibleSpaceBar), matching: find.text(_longTitle)));
      expect(heroTitle.style?.fontSize, 16,
          reason: 'a >48-char hero title must step down to 16dp');
      await _settleStore(tester, store);
    });

    testWidgets('(D3) chapter list can be sorted oldest-first', (tester) async {
      // Reproduces the v1.5.1 defect: chapters were newest-first only
      // with no sort control at all — a reader wanting to start from
      // chapter 1 had to scroll to the bottom of a long list.
      final store = await pumpDetail(tester, chapters: 60);
      // '60' appears in the info grid AND as the first chapter row
      // (v1.8.3 action row moved the grid into the built window).
      expect(find.text('60'), findsWidgets,
          reason: 'default order is newest-first');
      expect(find.text('1'), findsNothing,
          reason: 'chapter 1 is outside the first 50-row window');
      // The Chapters header sits below the fold at phone height.
      await tester.ensureVisible(find.byKey(const Key('detail-chapter-sort')));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byKey(const Key('detail-chapter-sort')));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('1'), findsOneWidget,
          reason: 'oldest-first must show chapter 1 first');
      await _settleStore(tester, store);
    });

    testWidgets('(D4) a bookmarked title gets a reading-status picker',
        (tester) async {
      // Reproduces the v1.5.1 defect: the detail screen only had
      // Add to library — the reading status (Reading / Plan to Read /
      // Complete / Dropped) could only be changed from the Library
      // tab, never where the user actually reads the title.
      final store = await pumpDetail(tester, chapters: 3);
      await tester.tap(find.byKey(const Key('detail-bookmark-button')));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.bySemanticsLabel('In your library'), findsOneWidget);
      expect(find.byKey(const Key('detail-reading-status')), findsOneWidget,
          reason: 'bookmarking must reveal the reading-status control');
      await tester.tap(find.byKey(const Key('detail-reading-status')));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byKey(const Key('detail-status-sheet')), findsOneWidget);
      await tester.tap(find.descendant(
          of: find.byKey(const Key('detail-status-sheet')),
          matching: find.text('Complete')));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('COMPLETE'), findsOneWidget,
          reason: 'picking Complete must update the status pill');
      await _settleStore(tester, store);
    });

    testWidgets('(D5) share copies the title link', (tester) async {
      // Reproduces the v1.5.1 defect: the detail screen had NO share
      // affordance at all — no way to copy or send the title's link.
      final clipboardCalls = <MethodCall>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          clipboardCalls.add(call);
          return null;
        },
      );
      addTearDown(() => tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null));
      final store = await pumpDetail(tester, chapters: 3);
      await tester.tap(find.byKey(const Key('detail-share-button')));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Link copied'), findsOneWidget);
      expect(
          clipboardCalls.any((c) =>
              c.method == 'Clipboard.setData' &&
              (c.arguments as Map)['text'] == _foxDetailUrl),
          isTrue,
          reason: 'share must copy the title link to the clipboard');
      await _settleStore(tester, store);
    });

    testWidgets('(D6) bookmark toggle works (follow equivalent)',
        (tester) async {
      // Audit check: the detail "follow" is the bookmark toggle
      // (Add to library / In your library). It must flip state and
      // stay flipped after the reader returns. Uses its own title:
      // the guest bookmark from (D4) persists across tests in this
      // file (SharedPreferences mock), so the default title would
      // already be bookmarked here.
      final store = await pumpDetail(tester,
          chapters: 3, title: 'A Different Title For The Toggle Test');
      await tester.tap(find.byKey(const Key('detail-bookmark-button')));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.bySemanticsLabel('In your library'), findsOneWidget);
      await tester.tap(find.byKey(const Key('detail-bookmark-button')));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.bySemanticsLabel('Add to library'), findsOneWidget);
      await _settleStore(tester, store);
    });
  });

  group('catalog search retry + hentaidb (v1.5.2)', () {
    test('(C1) search retries a failing source once instead of dropping it',
        () async {
      // Reproduces the v1.5.1 defect: catalog.search used _guarded
      // (no retry), while browsePage got _guardedWithRetry — one
      // transient search failure silently dropped that source.
      final oldBackoff = catalogBrowseRetryBackoff;
      catalogBrowseRetryBackoff = Duration.zero;
      try {
        final flaky = _FakeSource('katana',
            searchFailuresLeft: 1, searchItems: [_item('katana', '1')]);
        final healthy =
            _FakeSource('manganato', searchItems: [_item('manganato', '1')]);
        final catalog = CatalogService(
          safeSources: [flaky, healthy],
          adultSources: const [],
        );
        final r = await catalog.search('one piece');
        expect(r.items.map((m) => m.title),
            containsAll(['katana title 1', 'manganato title 1']),
            reason: 'the retried source must contribute its results');
        expect(flaky.searchCalls, 2,
            reason: 'one retry after the first failure');
        expect(healthy.searchCalls, 1);
      } finally {
        catalogBrowseRetryBackoff = oldBackoff;
      }
    });

    test(
        '(C2) search still returns the healthy sources when one keeps '
        'failing (and retries it once)', () async {
      final oldBackoff = catalogBrowseRetryBackoff;
      catalogBrowseRetryBackoff = Duration.zero;
      try {
        final failing = _FakeSource('katana', searchFailuresLeft: 99);
        final healthy =
            _FakeSource('manganato', searchItems: [_item('manganato', '1')]);
        final catalog = CatalogService(
          safeSources: [failing, healthy],
          adultSources: const [],
        );
        final r = await catalog.search('one piece');
        expect(r.items.map((m) => m.title), ['manganato title 1']);
        expect(failing.searchCalls, 2,
            reason: 'exactly one retry, then fail-skip');
      } finally {
        catalogBrowseRetryBackoff = oldBackoff;
      }
    });

    test(
        '(C3) a stalled search never resolves on its own — no budget '
        'may pre-empt the 60 s screen deadline', () {
      // Regression for the v1.5.2 C1 change. Two earlier shapes of
      // the search retry both broke the stuck-search contract: the
      // 50 s browse budget made the catalog throw
      // CatalogUnavailableException at 50 s (wrong error copy), and
      // a 65 s budget left its timer pending past teardown. Search
      // therefore retries immediately with no budget timer: a stall
      // stays pending indefinitely and only the screen's 60 s
      // timeout ends it.
      final stalled = _FakeSource('katana', searchNeverCompletes: true);
      final catalog = CatalogService(
        safeSources: [stalled],
        adultSources: const [],
      );
      fakeAsync((async) {
        Object? error;
        var done = false;
        // Await in a closure instead of Future.then(onError: ...):
        // then's onError handler must return a value of the future's
        // record type, which a bare error capture cannot do.
        unawaited(() async {
          try {
            await catalog.search('test');
            done = true;
          } catch (e) {
            error = e;
            done = true;
          }
        }());
        async.elapse(const Duration(seconds: 70));
        expect(done, isFalse,
            reason: 'a stalled search must still be pending past both '
                'the 50 s browse budget and the 60 s screen deadline — '
                'only the screen timeout may end it');
        expect(error, isNull);
        async.elapse(const Duration(seconds: 300));
        expect(done, isFalse,
            reason: 'no budget timer may ever resolve a stall');
      });
    });

    test(
        '(H1) hentaidb genreObj path: a failed genre list means '
        'unknown/verbatim, never silently skipped', () async {
      // Verification of the v1.5.1 gate fix (catalog.dart
      // _resolveGenreSlugs): hentaidb's genreList() fails, so it is
      // absent from the merged genre's slugsBySource — but that
      // absence proves nothing, so browsePage must send it the
      // verbatim slug instead of skipping it.
      final oldBackoff = catalogBrowseRetryBackoff;
      catalogBrowseRetryBackoff = Duration.zero;
      try {
        Genre anal(String source) => Genre(
              id: '$source--anal',
              name: 'Anal',
              slug: 'anal',
              partition: 'adult',
              isAdult: true,
            );
        final hentaidb = _FakeSource('hentaidb',
            genreListFails: true,
            genrePages: {
              'anal/1': [_item('hentaidb', '1'), _item('hentaidb', '2')],
            },
            adult: true,
            type: 'Gallery');
        final catalog = CatalogService(
          safeSources: const [],
          adultSources: [
            _FakeSource('nhentai-to',
                genreEntries: [anal('nhentai-to')],
                adult: true,
                type: 'Gallery'),
            _FakeSource('hentaifox',
                genreEntries: [anal('hentaifox')],
                adult: true,
                type: 'Gallery'),
            hentaidb,
            _FakeSource('buddy',
                genreEntries: [anal('buddy')], adult: true, type: 'Manhwa'),
          ],
        );
        final genres = await catalog.genres(adult: true);
        final genreObj = genres.firstWhere((g) => g.slug == 'anal');
        expect(genreObj.slugsBySource.containsKey('hentaidb'), isFalse,
            reason: 'failed genre list: hentaidb has no recorded slug');
        final r = await catalog.browsePage(
          page: 0,
          limit: 48,
          genre: 'anal',
          adult: true,
          genreObj: genreObj,
        );
        expect(hentaidb.browseGenreSlugs, contains('anal'),
            reason: 'hentaidb must be attempted with the verbatim slug');
        expect(r.items.any((m) => m.source == 'hentaidb'), isTrue,
            reason: 'hentaidb titles must reach the grid when it answers');
        expect(r.partial, isFalse);
      } finally {
        catalogBrowseRetryBackoff = oldBackoff;
      }
    });

    test(
        '(H2) hentaidb that keeps failing is retried once and reported '
        'as partial, without discarding the others', () async {
      // Verification of the v1.5.1 gate fix: browseGenre failure is
      // retried once inside _guardedWithRetry and the page is
      // partial:true with hentaidb in failedSources.
      final oldBackoff = catalogBrowseRetryBackoff;
      catalogBrowseRetryBackoff = Duration.zero;
      try {
        Genre anal(String source) => Genre(
              id: '$source--anal',
              name: 'Anal',
              slug: 'anal',
              partition: 'adult',
              isAdult: true,
            );
        final failingDb = _FailingGenreSource('hentaidb');
        final catalog = CatalogService(
          safeSources: const [],
          adultSources: [
            _FakeSource('nhentai-to',
                genreEntries: [anal('nhentai-to')],
                genrePages: {
                  'anal/1': [_item('nhentai-to', '1')],
                },
                adult: true,
                type: 'Gallery'),
            _FakeSource('hentaifox',
                genreEntries: [anal('hentaifox')],
                genrePages: {
                  'anal/1': [_item('hentaifox', '1')],
                },
                adult: true,
                type: 'Gallery'),
            failingDb,
            _FakeSource('buddy',
                genreEntries: [anal('buddy')],
                genrePages: {
                  'anal/1': [_item('buddy', '1')],
                },
                adult: true,
                type: 'Manhwa'),
          ],
        );
        // Prime the failed-genre-list set so hentaidb is "unknown"
        // (its genreList fails inside genres()).
        await catalog.genres(adult: true);
        final genreObj = Genre(
          id: 'x--anal',
          name: 'Anal',
          slug: 'anal',
          partition: 'adult',
          isAdult: true,
          slugsBySource: {
            'nhentai-to': 'anal',
            'hentaifox': 'anal',
            'buddy': 'anal',
          },
        );
        final r = await catalog.browsePage(
          page: 0,
          limit: 48,
          genre: 'anal',
          adult: true,
          genreObj: genreObj,
        );
        expect(r.partial, isTrue,
            reason: 'a failed source must mark the page partial');
        expect(r.failedSources, contains('hentaidb'));
        expect(failingDb.browseGenreCalls, 2,
            reason: 'exactly one retry for the failing source');
        expect(r.items.map((m) => m.source),
            containsAll(['nhentai-to', 'hentaifox', 'buddy']),
            reason: 'the healthy sources still contribute');
      } finally {
        catalogBrowseRetryBackoff = oldBackoff;
      }
    });
  });
}
