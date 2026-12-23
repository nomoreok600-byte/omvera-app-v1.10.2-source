import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/browse.dart';
import 'package:xcomix/screens/home.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/sources/manga_source.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

Manga _manga(String title, {bool adult = false}) {
  final slug = title.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-');
  return Manga(
    id: '${adult ? 'adult' : 'safe'}--$slug',
    slug: slug,
    title: title,
    coverUrl: '',
    status: 'Ongoing',
    type: adult ? 'Gallery' : 'Manga',
    isAdult: adult,
    latestChapter: '12',
    genres: const ['Romance'],
  );
}

List<Manga> _items(String prefix, int count, {bool adult = false}) =>
    [for (var i = 1; i <= count; i++) _manga('$prefix $i', adult: adult)];

List<Genre> _genres(bool adult) => [
      for (var i = 1; i <= 30; i++)
        Genre(
          id: '${adult ? 'adult' : 'safe'}--genre-$i',
          name: i == 1
              ? 'Action'
              : i == 2
                  ? 'Romance'
                  : 'Genre $i',
          slug: i == 1
              ? 'action'
              : i == 2
                  ? 'romance'
                  : 'genre-$i',
          partition: adult ? 'adult' : 'safe',
          isAdult: adult,
        ),
    ];

class _GenreCatalog extends CatalogService {
  @override
  Future<List<Genre>> genres({bool adult = false}) async => _genres(adult);
}

class _Store extends AppStore {
  _Store({required this.adultMode, CatalogService? catalog})
      : _catalog = catalog ?? _GenreCatalog();
  final bool adultMode;
  final CatalogService _catalog;
  @override
  CatalogService get catalog => _catalog;
  @override
  bool get adult => adultMode;
  @override
  String? get browseContent => adultMode ? 'adult' : 'safe';
  @override
  bool get offline => false;
}

class _HomeSource implements SourceClient {
  _HomeSource(this.adult);
  final bool adult;
  @override
  String get key => adult ? 'adult-home' : 'safe-home';
  @override
  String get origin => 'https://example.com';
  @override
  bool get isAdult => adult;
  @override
  String get defaultType => adult ? 'Gallery' : 'Manga';
  List<ListItem> _list(String prefix, int page, int count) => [
        for (var i = 1; i <= count; i++)
          ListItem(
            url: 'https://example.com/title/$prefix-$page-$i',
            title: '$prefix Series $page-$i',
            latestChapter: '${20 + i}',
            genres: const ['Action', 'Romance'],
          ),
      ];
  @override
  Future<List<ListItem>> latest({int page = 1}) async =>
      page <= 3 ? _list('Latest', page, 16) : const [];
  @override
  Future<List<ListItem>> popular() async => _list('Popular', 1, 8);
  @override
  Future<List<ListItem>> completed({int page = 1}) async =>
      _list('Complete', 1, 6);
  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async => const [];
  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async =>
      _list('Romance', page, 8);
  @override
  Future<List<Genre>> genreList() async => _genres(adult);
  List<SourceFilter> getFilterList() => const [];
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

  Future<_Store> pumpBrowse(
    WidgetTester tester, {
    required bool adult,
    required BrowsePageFetch fetch,
  }) async {
    phone(tester);
    clearHomeModeCacheForTest();
    final store = _Store(adultMode: adult);
    await store.init();
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(adult),
          home: Scaffold(body: BrowseScreen(pageFetch: fetch)),
        ),
      ),
    );
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    // Let placeholder logo assets finish loading so goldens do not
    // depend on parallel-suite timing.
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    await tester.pump(const Duration(milliseconds: 500));
    return store;
  }

  Future<void> settle(WidgetTester tester, AppStore store) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(seconds: 2));
    });
    await tester.pump(const Duration(seconds: 6));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    store.dispose();
  }

  testWidgets('adult browse short pages auto-fill to a clean end',
      (tester) async {
    final calls = <int>[];
    final store = await pumpBrowse(
      tester,
      adult: true,
      fetch: ({required store, required page, required genre}) async {
        calls.add(page);
        return (
          items: _items('Adult Page $page', 6, adult: true),
          hasMore: page < 2,
          partial: false,
        );
      },
    );
    expect(calls, [0, 1, 2]);
    expect(find.text("You've reached the end"), findsOneWidget);
    expect(find.text('Adult Page 0 1'), findsOneWidget);
    await settle(tester, store);
  });

  testWidgets('zero-progress load-more silently retries and recovers',
      (tester) async {
    var recovered = false;
    final store = await pumpBrowse(
      tester,
      adult: false,
      fetch: ({required store, required page, required genre}) async {
        if (page == 0) {
          return (items: _items('First', 48), hasMore: true, partial: false);
        }
        if (!recovered) {
          return (items: _items('First', 48), hasMore: true, partial: false);
        }
        return (items: _items('Recovered', 6), hasMore: false, partial: false);
      },
    );
    await tester.scrollUntilVisible(
      find.text('First 48'),
      600,
      scrollable: find.byType(Scrollable).first,
    );
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    // v1.8.5: no Retry button over content; silent auto-retry.
    expect(find.byKey(const Key('browse-load-more-retry')), findsNothing);
    expect(find.text("Couldn't load more titles."), findsNothing);
    recovered = true;
    await tester.pump(const Duration(seconds: 11));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    await tester.scrollUntilVisible(
      find.text('Recovered 1'),
      400,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Recovered 1'), findsOneWidget);
    await settle(tester, store);
  });

  testWidgets('adult genre sheet is searchable and selected genre loads',
      (tester) async {
    final store = await pumpBrowse(
      tester,
      adult: true,
      fetch: ({required store, required page, required genre}) async => (
        items: _items(genre == 'action' ? 'Action Adult' : 'Adult', 18,
            adult: true),
        hasMore: false,
        partial: false,
      ),
    );
    await tester.tap(find.byKey(const Key('browse-filter-button')));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byKey(const Key('browse-genre-search')), findsOneWidget);
    await tester.enterText(find.byKey(const Key('browse-genre-search')), 'act');
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Action'), findsOneWidget);
    expect(find.text('Romance'), findsNothing);
    await tester.tap(find.text('Action'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.textContaining('Apply'));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(find.text('Action Adult 1'), findsOneWidget);
    await expectLater(
      find.byType(BrowseScreen),
      matchesGoldenFile('goldens/v184_browse_adult_genre.png'),
    );
    await settle(tester, store);
  });

  testWidgets('safe browse golden', (tester) async {
    final store = await pumpBrowse(
      tester,
      adult: false,
      fetch: ({required store, required page, required genre}) async => (
        items: _items('Safe Latest', 48),
        hasMore: false,
        partial: false,
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    await expectLater(
      find.byType(BrowseScreen),
      matchesGoldenFile('goldens/v184_browse_safe.png'),
    );
    await settle(tester, store);
  });

  for (final adult in [false, true]) {
    testWidgets('home latest ${adult ? 'adult' : 'safe'} golden',
        (tester) async {
      phone(tester);
      clearHomeModeCacheForTest();
      final catalog = CatalogService(
        safeSources: [_HomeSource(false)],
        adultSources: [_HomeSource(true)],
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
      await tester.scrollUntilVisible(
        find.text('Latest'),
        500,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pump(const Duration(milliseconds: 500));
      await expectLater(
        find.byType(HomeScreen),
        matchesGoldenFile(
            'goldens/v184_home_latest_${adult ? 'adult' : 'safe'}.png'),
      );
      await settle(tester, store);
    });
  }
}
