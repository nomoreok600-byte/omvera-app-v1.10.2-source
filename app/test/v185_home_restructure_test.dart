// v1.8.5/v1.8.6: Home restructure (Trending Romance/Complete
// rails above the
// endless Latest grid), See-all endless grids, rail failure
// isolation, mode partition, and scroll-smoothness guarantees
// (append does not rebuild existing cards; covers decode-capped;
// no backdrop/image blur in shared chrome).
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/fx.dart';
import 'package:xcomix/image_scraper.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/browse.dart';
import 'package:xcomix/screens/home.dart';
import 'package:xcomix/screens/home_section.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';
import 'package:xcomix/widgets.dart';

List<Genre> _genres(bool adult) => [
      Genre(
        id: '${adult ? 'adult' : 'safe'}--romance',
        name: 'Romance',
        slug: 'romance',
        partition: adult ? 'adult' : 'safe',
        isAdult: adult,
      ),
      Genre(
        id: '${adult ? 'adult' : 'safe'}--action',
        name: 'Action',
        slug: 'action',
        partition: adult ? 'adult' : 'safe',
        isAdult: adult,
      ),
    ];

class _Source implements SourceClient {
  _Source(this.adult, {this.popularFailures = 0, this.romanceFailures = 0});
  final bool adult;
  int popularFailures;
  int romanceFailures;
  int popularCalls = 0;
  int completedCalls = 0;

  String get _tag => adult ? 'Adult' : 'Safe';

  @override
  String get key => adult ? 'adult-v185' : 'safe-v185';
  @override
  String get origin => 'https://example.com';
  @override
  bool get isAdult => adult;
  @override
  String get defaultType => adult ? 'Gallery' : 'Manga';

  List<ListItem> _list(String prefix, int start, int count) => [
        for (var i = start; i < start + count; i++)
          ListItem(
            url: 'https://example.com/title/${prefix.toLowerCase()}-$i',
            title: '$_tag $prefix $i',
            latestChapter: '${10 + i}',
            status: prefix == 'Complete' ? 'Completed' : 'Ongoing',
            genres: const ['Romance', 'Action'],
          ),
      ];

  @override
  Future<List<ListItem>> latest({int page = 1}) async =>
      page <= 3 ? _list('Latest', (page - 1) * 24 + 1, 24) : const [];
  @override
  Future<List<ListItem>> popular() async {
    popularCalls++;
    if (popularFailures > 0) {
      popularFailures--;
      throw Exception('popular down');
    }
    return _list('Trending', 1, 60);
  }

  @override
  Future<List<ListItem>> completed({int page = 1}) async {
    completedCalls++;
    return page <= 3 ? _list('Complete', (page - 1) * 30 + 1, 30) : const [];
  }

  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async => const [];
  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async {
    if (romanceFailures > 0) {
      romanceFailures--;
      throw Exception('romance down');
    }
    return page <= 2 ? _list('Romance', (page - 1) * 24 + 1, 24) : const [];
  }
  @override
  Future<List<Genre>> genreList() async => _genres(adult);
  @override
  Future<MangaDetail> detail(String detailUrl) async => MangaDetail(
        manga: makeManga(source: key, sourceUrl: detailUrl, title: 'One'),
        genres: const [],
        chapters: const [],
        author: '',
        synopsis: '',
        ratingCount: 0,
      );
  @override
  Future<List<String>> chapterPages(String chapterUrl, String mangaUrl) async =>
      const [];
}

class _Store extends AppStore {
  _Store({required this.adultMode, required CatalogService catalog})
      : _catalog = catalog;
  final bool adultMode;
  final CatalogService _catalog;
  @override
  CatalogService get catalog => _catalog;
  @override
  bool get adult => adultMode;
  @override
  bool get offline => false;
  @override
  String? get browseContent => adultMode ? 'adult' : 'safe';
}

Manga _manga(String id) => Manga(
      id: id,
      slug: id,
      title: 'Title $id',
      coverUrl: 'https://example.com/$id.jpg',
      status: 'Ongoing',
      type: 'Manga',
      isAdult: false,
      latestChapter: '3',
      genres: const [],
    );

Manga _titled(String id, String title) => Manga(
      id: id,
      slug: id,
      title: title,
      coverUrl: '',
      status: 'Ongoing',
      type: 'Manga',
      isAdult: false,
      latestChapter: '3',
      genres: const [],
    );

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null,
    );
    for (final family in ['Roboto', 'MaterialIcons']) {
      final loader = FontLoader(family);
      final files = family == 'Roboto'
          ? [
              'test/fonts/Roboto-Regular.ttf',
              'test/fonts/Roboto-Medium.ttf',
              'test/fonts/Roboto-Bold.ttf',
            ]
          : ['test/fonts/MaterialIcons-Regular.otf'];
      for (final file in files) {
        final bytes = await File(file).readAsBytes();
        loader.addFont(Future.value(ByteData.view(bytes.buffer)));
      }
      await loader.load();
    }
  });

  void phone(WidgetTester tester) {
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Future<_Store> pumpHome(
    WidgetTester tester, {
    required bool adult,
    _Source? safeSource,
    _Source? adultSource,
  }) async {
    phone(tester);
    clearHomeModeCacheForTest();
    final catalog = CatalogService(
      safeSources: [safeSource ?? _Source(false)],
      adultSources: [adultSource ?? _Source(true)],
    );
    final store = _Store(adultMode: adult, catalog: catalog);
    await store.init();
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(adult),
          home: Scaffold(body: HomeScreen(onGoBrowse: () {})),
        ),
      ),
    );
    for (var i = 0; i < 16; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    return store;
  }

  Future<void> settle(WidgetTester tester, AppStore store) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(seconds: 2));
    });
    await tester.pump(const Duration(seconds: 6));
    store.dispose();
  }

  test('popularPage fetches front page once and paginates buffer', () async {
    final source = _Source(false);
    final catalog = CatalogService(safeSources: [source], adultSources: []);
    final p0 = await catalog.popularPage(
        page: 0, limit: 48, cursorScope: 'test-trending');
    expect(p0.items.length, 48);
    expect(p0.hasMore, isTrue);
    final p1 = await catalog.popularPage(
        page: 1, limit: 48, cursorScope: 'test-trending');
    expect(p1.items.length, 12);
    expect(p1.hasMore, isFalse);
    expect(source.popularCalls, 1,
        reason: 'front page must not be refetched as a fake page 2');
    final ids = [...p0.items, ...p1.items].map((m) => m.id).toSet();
    expect(ids.length, 60, reason: 'no duplicates across pages');
  });

  test('completedPage paginates real source pages to an honest end', () async {
    final source = _Source(true);
    final catalog = CatalogService(safeSources: [], adultSources: [source]);
    final p0 = await catalog.completedPage(
        page: 0, limit: 48, adult: true, cursorScope: 'test-complete');
    expect(p0.items.length, 48);
    expect(p0.items.every((m) => m.isAdult), isTrue);
    final p1 = await catalog.completedPage(
        page: 1, limit: 48, adult: true, cursorScope: 'test-complete');
    expect(p1.items.length, 42);
    expect(p1.hasMore, isFalse);
    final ids = [...p0.items, ...p1.items].map((m) => m.id).toSet();
    expect(ids.length, 90);
  });

  for (final adult in [false, true]) {
    testWidgets(
        'home ${adult ? 'adult' : 'safe'}: rails above Latest, reachable',
        (tester) async {
      final store = await pumpHome(tester, adult: adult);
      final tag = adult ? 'Adult' : 'Safe';
      final other = adult ? 'Safe' : 'Adult';
      // v1.8.6: ONE trending rail — Trending Romance. No plain
      // Trending header anywhere on Home.
      expect(find.text('Trending'), findsNothing);
      expect(find.byKey(const ValueKey('home-section-trending')),
          findsNothing);
      expect(
          find.byKey(const ValueKey('home-section-romance')), findsOneWidget);
      expect(
          find.byKey(const ValueKey('home-section-complete')), findsOneWidget);
      expect(find.text('Trending Romance'), findsOneWidget);
      expect(find.text('Complete'), findsOneWidget);
      // Mode partition: only this mode's titles on screen.
      expect(find.textContaining('$other Romance'), findsNothing);
      expect(find.textContaining('$tag Romance'), findsWidgets);
      // Order by position: Trending Romance < Complete < Latest.
      double y(Finder f) => tester.getTopLeft(f).dy;
      final romanceY = y(find.byKey(const ValueKey('home-section-romance')));
      final completeY = y(find.byKey(const ValueKey('home-section-complete')));
      expect(romanceY < completeY, isTrue);
      await tester.scrollUntilVisible(
        find.text('Latest'),
        500,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.textContaining('$tag Latest'), findsWidgets);
      await settle(tester, store);
    });

    testWidgets('home ${adult ? 'adult' : 'safe'} golden', (tester) async {
      final store = await pumpHome(tester, adult: adult);
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 500));
      });
      await tester.pump(const Duration(milliseconds: 500));
      await expectLater(
        find.byType(HomeScreen),
        matchesGoldenFile('goldens/v185_home_${adult ? 'adult' : 'safe'}.png'),
      );
      await settle(tester, store);
    });
  }

  testWidgets('Trending Romance See all opens endless grid, reaches end',
      (tester) async {
    final store = await pumpHome(tester, adult: false);
    final seeAll = find.descendant(
      of: find.byKey(const ValueKey('home-section-romance')),
      matching: find.text('See all'),
    );
    await tester.ensureVisible(seeAll);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(seeAll);
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    expect(find.byType(HomeSectionScreen), findsOneWidget);
    expect(find.text('Safe Romance 1'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text("You've reached the end"),
      800,
      scrollable: find.byType(Scrollable).last,
    );
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    expect(find.text("You've reached the end"), findsOneWidget);
    await settle(tester, store);
  });

  testWidgets('Complete See all paginates beyond first page', (tester) async {
    final store = await pumpHome(tester, adult: true);
    final seeAll = find.descendant(
      of: find.byKey(const ValueKey('home-section-complete')),
      matching: find.text('See all'),
    );
    await tester.ensureVisible(seeAll);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(seeAll);
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    expect(find.text('Adult Complete 1'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Adult Complete 90'),
      800,
      scrollable: find.byType(Scrollable).last,
    );
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    expect(find.text('Adult Complete 90'), findsOneWidget);
    await settle(tester, store);
  });

  testWidgets('rail failure is invisible: Latest works, silent retry recovers',
      (tester) async {
    // Catalog retries a failed source once internally, so fail twice:
    // the rail load fails, the silent background retry then succeeds.
    final failing = _Source(false, romanceFailures: 2);
    final store = await pumpHome(tester, adult: false, safeSource: failing);
    // No banner, no Retry button over content (v1.8.5 user rule).
    expect(find.textContaining("Couldn't load"), findsNothing);
    expect(find.text('Retry'), findsNothing);
    expect(find.byKey(const ValueKey('home-section-complete')), findsOneWidget);
    // Hero falls back to Latest while romance is down (v1.8.6),
    // so the title exists in hero + grid; scroll to the grid copy.
    await tester.scrollUntilVisible(
      find.text('Safe Latest 1').last,
      600,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Safe Latest 1'), findsWidgets);
    // Silent retry fires after backoff and the rail simply appears.
    await tester.drag(find.byType(Scrollable).first, const Offset(0, 4000));
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    await tester.pump(const Duration(seconds: 11));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    expect(find.text('Trending Romance'), findsOneWidget);
    expect(find.textContaining('Safe Romance'), findsWidgets);
    await settle(tester, store);
  });

  testWidgets('browse partial failure: no banner, silent retry merges',
      (tester) async {
    phone(tester);
    final catalog = CatalogService(
        safeSources: [_Source(false)], adultSources: [_Source(true)]);
    final store = _Store(adultMode: false, catalog: catalog);
    await store.init();
    var calls = 0;
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: Scaffold(
            body: BrowseScreen(
              pageFetch: (
                  {required store, required page, required genre}) async {
                calls++;
                if (page == 0) {
                  return (
                    items: [
                      for (var i = 1; i <= 12; i++)
                        _titled('partial-$i', 'Partial Title $i'),
                    ],
                    hasMore: false,
                    partial: true,
                  );
                }
                return (
                  items: [
                    for (var i = 1; i <= 6; i++)
                      _titled('recovered-$i', 'Recovered Title $i'),
                  ],
                  hasMore: false,
                  partial: false,
                );
              },
            ),
          ),
        ),
      ),
    );
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(find.text('Partial Title 1'), findsOneWidget);
    expect(find.text("Some results couldn't be loaded"), findsNothing);
    expect(find.byIcon(Icons.warning_amber_rounded), findsNothing);
    expect(find.text('Retry'), findsNothing);
    // Silent retry after backoff merges recovered titles in place.
    await tester.pump(const Duration(seconds: 11));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    expect(calls, greaterThanOrEqualTo(2));
    await tester.scrollUntilVisible(
      find.text('Recovered Title 1'),
      400,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Recovered Title 1'), findsOneWidget);
    await settle(tester, store);
  });

  testWidgets('browse total failure: clean error state with Retry',
      (tester) async {
    phone(tester);
    final catalog = CatalogService(
        safeSources: [_Source(false)], adultSources: [_Source(true)]);
    final store = _Store(adultMode: false, catalog: catalog);
    await store.init();
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: Scaffold(
            body: BrowseScreen(
              pageFetch: (
                      {required store, required page, required genre}) async =>
                  throw Exception('all down'),
            ),
          ),
        ),
      ),
    );
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(find.text('Could not load titles.'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    await settle(tester, store);
  });

  testWidgets('appending a page does not rebuild existing cards',
      (tester) async {
    phone(tester);
    final builds = <String, int>{};
    Widget card(Manga m) {
      builds[m.id] = (builds[m.id] ?? 0) + 1;
      return Container(key: ValueKey('card-${m.id}'), color: Colors.red);
    }

    final first = [for (var i = 1; i <= 12; i++) _manga('m$i')];
    Widget app(List<Manga> items) => MaterialApp(
          home: Scaffold(
            body: MangaGridView(
              items: items,
              onTap: (_) {},
              cardBuilderForTest: card,
            ),
          ),
        );
    await tester.pumpWidget(app(first));
    await tester.pump();
    final before = Map<String, int>.of(builds);
    expect(before.length, greaterThanOrEqualTo(9));
    final appended = [
      ...first,
      for (var i = 13; i <= 24; i++) _manga('m$i'),
    ];
    await tester.pumpWidget(app(appended));
    await tester.pump();
    for (final entry in before.entries) {
      expect(builds[entry.key], entry.value,
          reason: 'existing card ${entry.key} rebuilt on append');
    }
  });

  testWidgets('covers decode-capped; shared chrome has no blur filters',
      (tester) async {
    phone(tester);
    await tester.pumpWidget(
      MaterialApp(
        theme: XcomixTheme.themeFor(false),
        home: Scaffold(
          body: AuroraBackground(
            child: Column(
              children: [
                const GlassPanel(child: Text('panel')),
                SizedBox(
                  width: 118,
                  height: 190,
                  child: MangaCard(manga: _manga('cap'), onTap: () {}),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    final image = tester.widget<ScrapedImage>(find.byType(ScrapedImage));
    expect(image.cacheWidth, 360);
    expect(find.byType(BackdropFilter), findsNothing,
        reason: 'backdrop blur re-blurs scrolling content per frame');
    expect(find.byType(ImageFiltered), findsNothing,
        reason: 'aurora blobs must not use image blur');
    expect(find.byType(RepaintBoundary), findsWidgets);
  });
}
