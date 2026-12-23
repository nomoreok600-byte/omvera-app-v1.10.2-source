// v1.5.1 — VISUAL PROOF (gate scratch).
//
// Renders the adult Browse grid with a REAL genre applied at true
// phone width (390 dp) and captures goldens the gate VIEWED by hand
// (test/goldens/v151/*.png). The goldens are eyeballed, not just
// asserted: the point is a human looking at the grid and confirming
// a full page of titles, and the partial-results notice state.
//
// Widget tests cannot do live network (TestWidgetsFlutterBinding
// mocks dart:io HttpClient to return 400), so test 1 is
// fixture-driven: test/v151_live_fixture_test.dart fetched the REAL
// Anal listings from nhentai-to + hentaifox (live, minutes before
// this render) into test/fixtures/v151_anal_live.json, and the stub
// sources below serve those REAL titles through the REAL catalog
// merge + fill-up + slug mapping. HentaiDB's genre list fails live
// (403), so its stub throws too — the render is partial and the
// notice shows, exactly like the live load.
//
// (1) LIVE-data adult genre 'Anal' grid — real titles, real genre
//     applied through the filter sheet, full 48-item page from 2
//     sources, partial notice up (hentaidb failed).
// (2) Partial notice, deterministic — real CatalogService with stub
//     safe sources (one healthy, one failing), no pageFetch seam.
//
// Run with:
//   flutter test test/v151_live_fixture_test.dart   # first, to (re)fetch
//   flutter test --update-goldens test/v151_visual_proof_test.dart
// (first run generates the goldens; re-run without the flag to
// compare, or just view the PNGs.)
import 'dart:convert';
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

/// One real listing item from the live fixture.
ListItem _fixtureItem(Map<String, dynamic> j) => ListItem(
      url: j['url'] as String,
      title: j['title'] as String,
      coverUrl: (j['coverUrl'] as String?) ?? '',
      status: (j['status'] as String?) ?? 'Ongoing',
    );

/// Adult source serving REAL titles from the live fixture.
/// [pages] is {'page1': [...], 'page2': [...]} (ListItem lists).
/// [genreListThrows] mirrors the live failure (hentaidb's tag index
/// 403s); [hasGenre] false mirrors a source with no such genre
/// (buddy has no 'anal' — its list succeeds and lacks it).
class _FixtureAdultSource implements SourceClient {
  final String _key;
  final Map<int, List<ListItem>> pages;
  final bool genreListThrows;
  final bool hasGenre;

  _FixtureAdultSource(
    this._key, {
    required this.pages,
    this.genreListThrows = false,
    this.hasGenre = true,
  });

  @override
  String get key => _key;
  @override
  String get origin => 'https://fixture-$_key.invalid';
  @override
  bool get isAdult => true;
  @override
  String get defaultType => 'Gallery';

  @override
  Future<List<ListItem>> latest({int page = 1}) async {
    if (genreListThrows) throw StateError('fixture $_key latest fails');
    return page == 1 ? pages[1]!.take(3).toList() : const [];
  }

  @override
  Future<List<ListItem>> popular() async => [];
  @override
  Future<List<ListItem>> completed({int page = 1}) async => [];
  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async => [];
  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async {
    if (genreListThrows) throw StateError('fixture $_key browseGenre fails');
    return pages[page] ?? const [];
  }

  @override
  Future<List<Genre>> genreList() async {
    if (genreListThrows) throw StateError('fixture $_key genreList fails');
    return [
      if (hasGenre)
        Genre(
          id: '$_key--anal',
          name: 'Anal',
          slug: 'anal',
          partition: 'adult',
          isAdult: true,
        )
      else
        Genre(
          id: '$_key--harem',
          name: 'Harem',
          slug: 'harem',
          partition: 'adult',
          isAdult: true,
        ),
    ];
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
  Future<List<String>> chapterPages(
          String chapterUrl, String mangaUrl) async =>
      ['$origin/pages/1.jpg'];
}

/// Minimal safe source for the deterministic partial render (test 2).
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
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async =>
      [];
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
  Future<List<String>> chapterPages(
          String chapterUrl, String mangaUrl) async =>
      ['$origin/pages/1.jpg'];
}

class _RealStore extends AppStore {
  final CatalogService _fake;
  _RealStore(this._fake);
  @override
  CatalogService get catalog => _fake;
}

/// Live Anal fixture, loaded in setUpAll (NOT in a testWidgets body:
/// real dart:io reads never complete inside the widget test's
/// fake-async zone).
late Map<String, dynamic> _fixture;
late Map<String, dynamic> _fixtureSources;

void main() {
  setUpAll(() async {
    final fixtureFile = File('test/fixtures/v151_anal_live.json');
    if (!fixtureFile.existsSync()) {
      throw StateError(
          'run flutter test test/v151_live_fixture_test.dart first to '
          'fetch the live Anal fixture');
    }
    _fixture =
        jsonDecode(await fixtureFile.readAsString()) as Map<String, dynamic>;
    _fixtureSources = _fixture['sources'] as Map<String, dynamic>;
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
        ByteData.view((await File('test/fonts/MaterialIcons-Regular.otf')
                    .readAsBytes())
                .buffer),
      ),
    );
    await iconLoader.load();
  });

  void setPhoneSize(WidgetTester tester) {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Widget shell(Widget child, {required bool adult}) {
    return MaterialApp(
      theme: XcomixTheme.themeFor(adult),
      home: Scaffold(
        backgroundColor:
            adult ? XcomixTheme.adultBackground : XcomixTheme.background,
        body: child,
      ),
    );
  }

  /// Warm the app logo asset into the image cache BEFORE the screen
  /// pumps (mirrors safe_adult_chooser_test.dart): the fallback cover
  /// tiles paint `assets/logo.png`; its decode is real-async, so
  /// without this the logo sometimes hasn't painted when the golden
  /// is captured and the diff varies run to run. Precaching makes
  /// the logo paint on the first frame, deterministically.
  Future<void> warmLogo(WidgetTester tester) async {
    late BuildContext ctx;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (c) {
            ctx = c;
            return const SizedBox();
          },
        ),
      ),
    );
    await tester.runAsync(() async {
      await precacheImage(const AssetImage('assets/logo.png'), ctx);
    });
  }

  Finder optionLabel(String label) => find.byWidgetPredicate(
        (w) =>
            w is Text &&
            w.data == label &&
            (w.style?.fontSize ?? 14) > 11,
      );

  Finder sheetFinder() => find.byKey(const Key('browse-filter-sheet'));

  /// Pump until [cond] is true (fake-time pumps only — stub loads
  /// are instant; the 300 ms retry backoff is fake time too).
  Future<bool> pumpUntil(
    WidgetTester tester,
    bool Function() cond, {
    int maxPumps = 40,
  }) async {
    for (var i = 0; i < maxPumps; i++) {
      await tester.pump(const Duration(milliseconds: 200));
      if (cond()) return true;
    }
    return cond();
  }

  testWidgets('LIVE-data adult genre Anal grid at 390dp', (tester) async {
    final sources = _fixtureSources;
    Map<int, List<ListItem>> pagesFor(String key) {
      final pages = <int, List<ListItem>>{};
      final s = sources[key] as Map<String, dynamic>;
      for (final entry in s.entries) {
        final page = int.parse(entry.key.replaceFirst('page', ''));
        final v = entry.value;
        pages[page] = v is List
            ? [
                for (final j in v)
                  _fixtureItem(j as Map<String, dynamic>),
              ]
            : const [];
      }
      return pages;
    }

    final catalog = CatalogService(adultSources: [
      _FixtureAdultSource('nhentai-to', pages: pagesFor('nhentai-to')),
      _FixtureAdultSource('hentaifox', pages: pagesFor('hentaifox')),
      _FixtureAdultSource('hentaidb',
          pages: const {}, genreListThrows: true),
      _FixtureAdultSource('buddy', pages: const {}, hasGenre: false),
    ]);
    setPhoneSize(tester);
    await warmLogo(tester);
    final store = _RealStore(catalog);
    await store.init();
    await store.setMode(ContentMode.adult);
    await store.setBrowseContent(null);
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: shell(const BrowseScreen(), adult: true),
      ),
    );
    expect(
      await pumpUntil(
          tester,
          () => find
              .text('What do you want to browse?')
              .evaluate()
              .isNotEmpty),
      isTrue,
      reason: 'adult browse chooser must appear',
    );
    await tester.tap(optionLabel('18+').first);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('What do you want to browse?'), findsNothing,
        reason: 'chooser must go away after picking 18+');
    await pumpUntil(
        tester, () => find.byType(GridView).evaluate().isNotEmpty);

    // Open the filter sheet and include the Anal genre.
    await tester.tap(find.byKey(const Key('browse-filter-button')));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    expect(sheetFinder(), findsOneWidget);
    final analChip = find.descendant(
      of: sheetFinder(),
      matching: find.textContaining(RegExp(r'^anal$', caseSensitive: false)),
    );
    await tester.scrollUntilVisible(analChip.first, 500,
        scrollable: find.descendant(
            of: sheetFinder(), matching: find.byType(Scrollable)).first);
    await tester.tap(analChip.first);
    await tester.pump(const Duration(milliseconds: 300));
    // The chip scroll moved the Apply button off-screen (below the
    // 844 viewport); bring it back into view before tapping it.
    final applyButton = find.descendant(
        of: sheetFinder(), matching: find.textContaining('Apply'));
    await tester.scrollUntilVisible(applyButton, 500,
        scrollable: find.descendant(
            of: sheetFinder(), matching: find.byType(Scrollable)).first);
    await tester.tap(applyButton);
    // Genre load through the real catalog: fill-up fetches p1+p2
    // from both healthy sources; hentaidb is attempted (verbatim
    // slug — its genre list failed) and fails, so partial=true.
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    await tester.pump(const Duration(seconds: 1));

    // A REAL title from the live fixture must be on screen.
    // A fetched page may be an error object (e.g. nhentai 522 at
    // fetch time) — the fixture format records those, so take the
    // first title from the first page that actually holds items
    // instead of hard-casting page1 to a List (which threw a
    // TypeError on the 17:57 fixture whose nhentai page1 errored).
    String? firstTitle;
    for (final key in ['nhentai-to', 'hentaifox']) {
      final s = sources[key] as Map<String, dynamic>;
      for (final pageKey in ['page1', 'page2']) {
        final v = s[pageKey];
        if (v is List && v.isNotEmpty) {
          firstTitle = (v.first as Map<String, dynamic>)['title'] as String;
          break;
        }
      }
      if (firstTitle != null) break;
    }
    expect(firstTitle, isNotNull,
        reason: 'fixture must hold at least one real Anal title');
    expect(find.text(firstTitle!), findsWidgets,
        reason: 'a real live-fetched Anal title must be in the grid');
    // v1.8.5: hentaidb failed inside a successful browsePage()
    // call, but partial failure is invisible — no banner.
    expect(find.byKey(const Key('browse-partial-notice')), findsNothing);
    expect(find.text("Some results couldn't be loaded"), findsNothing);

    // The merged page behind the grid must be full (48) and
    // multi-source — same assertion as the live catalog test, now
    // through the genreObj path the screen itself uses.
    // runAsync: the catalog's retry-backoff timer is fake time in a
    // widget test and only fires while pumping; awaiting browsePage()
    // directly in the body (no concurrent pump) hangs forever.
    final check = (await tester.runAsync(() async {
      final genres = await catalog.genres(adult: true);
      final anal = genres.firstWhere((g) => g.name == 'Anal');
      return catalog.browsePage(
        page: 0,
        limit: 48,
        genre: 'anal',
        genreObj: anal,
        adult: true,
        adultOnly: true,
      );
    }))!;
    final bySource = <String, int>{};
    for (final m in check.items) {
      bySource[m.source] = (bySource[m.source] ?? 0) + 1;
    }
    // ignore: avoid_print
    print('VISUAL-PROOF fixture anal: ${check.items.length} items, '
        'bySource=$bySource, hasMore=${check.hasMore}, '
        'partial=${check.partial}, failed=${check.failedSources}');
    expect(check.items.length, 48,
        reason: 'genre Anal must fill a full 48-item page');
    expect(bySource.length, 2,
        reason: 'genre Anal page must mix 2 sources');
    expect(check.hasMore, isTrue);
    expect(check.partial, isTrue);
    expect(check.failedSources, ['hentaidb']);

    // Pump a few frames before the capture: without them the golden
    // can catch a stale frame (grid built but not yet painted — the
    // first capture came out with an empty grid area).
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    await expectLater(
      find.byType(BrowseScreen),
      matchesGoldenFile('goldens/v151/adult_browse_anal_live.png'),
    );
    store.dispose();
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('partial failure renders clean, no notice (stubbed sources)',
      (tester) async {
    setPhoneSize(tester);
    await warmLogo(tester);
    final healthy = _FakeSafeSource('fake-healthy', items: [
      for (var i = 0; i < 5; i++)
        ListItem(
          url: 'https://fake-healthy.invalid/manga/healthy-$i',
          title: 'Healthy Title ${i + 1}',
        ),
    ]);
    final dead = _FakeSafeSource('fake-dead', latestFails: true);
    final store =
        _RealStore(CatalogService(safeSources: [healthy, dead]));
    await store.init();
    // The mock prefs persist across tests in this file: test 1 set
    // adult mode, so reset explicitly — otherwise init() reads
    // adult and the stub SAFE sources are never used.
    await store.setMode(ContentMode.safe);
    await store.setBrowseContent(null);
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: shell(const BrowseScreen(), adult: false),
      ),
    );
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    await tester.pump(const Duration(seconds: 1));
    expect(find.byKey(const Key('browse-partial-notice')), findsNothing);
    expect(find.text("Some results couldn't be loaded"), findsNothing);
    expect(find.text('Healthy Title 1'), findsWidgets);
    await expectLater(
      find.byType(BrowseScreen),
      matchesGoldenFile('goldens/v151/browse_partial_notice.png'),
    );
    store.dispose();
  }, timeout: const Timeout(Duration(minutes: 2)));
}
