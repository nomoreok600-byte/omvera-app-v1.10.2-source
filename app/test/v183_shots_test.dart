// v1.8.3 visual verification renders (phone width 390):
//  - detail Safe with the new action row + "More like this" row
//  - detail Adult action row (ember accent, 4-fact info grid 2x2)
// (You stats + chapter-comments renders were viewed during
// development; their behaviour is pinned by you_screen_test and
// v183_features_test — importing You here OOMs the test compiler.)
// Goldens are viewed with human eyes; regenerate with
//   flutter test test/v183_shots_test.dart --update-goldens
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/detail.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

MangaDetail _detail({required bool adult}) {
  final manga = makeManga(
    source: adult ? 'buddy' : 'katana',
    sourceUrl: 'https://example.com/manga/clever-cleaning-life',
    title: 'Clever Cleaning Life of the Retired Hunter',
    status: 'Ongoing',
    type: 'Manhwa',
    isAdult: adult,
    genres: const ['Action', 'Fantasy'],
  );
  return MangaDetail(
    manga: manga,
    genres: [
      Genre(
          id: 'action',
          name: 'Action',
          slug: 'action',
          partition: 'safe',
          isAdult: false,
          count: 0),
      Genre(
          id: 'fantasy',
          name: 'Fantasy',
          slug: 'fantasy',
          partition: 'safe',
          isAdult: false,
          count: 0),
    ],
    chapters: [
      for (var i = 1; i <= 12; i++)
        Chapter(
          id: '${manga.id}--ch-$i',
          mangaId: manga.id,
          number: '$i',
          title: 'Chapter $i',
        ),
    ],
    author: 'A. Writer',
    artists: const ['B. Artist'],
    demographic: 'Shounen',
    synopsis: 'A retired hunter opens a cleaning shop and discovers '
        'that every stain hides a story worth scrubbing clean.',
    ratingCount: 0,
  );
}

class _FakeSource implements SourceClient {
  final MangaDetail canned;
  _FakeSource(this.canned);
  @override
  String get key => canned.manga.source;
  @override
  String get origin => 'https://example.com';
  @override
  bool get isAdult => canned.manga.isAdult;
  @override
  String get defaultType => 'Manhwa';
  @override
  Future<List<ListItem>> latest({int page = 1}) async => [];
  @override
  Future<List<ListItem>> popular() async => [];
  @override
  Future<List<ListItem>> completed({int page = 1}) async => [];
  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async => [];
  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async => [
        for (var i = 1; i <= 6; i++)
          ListItem(
            url: 'https://example.com/manga/similar-$i',
            title: 'Similar Series Number $i With A Long Title',
            genres: const ['Action', 'Fantasy'],
            latestChapter: '${40 + i}',
          ),
      ];
  @override
  Future<List<Genre>> genreList() async => canned.genres;
  @override
  Future<MangaDetail> detail(String detailUrl) async => canned;
  @override
  Future<List<String>> chapterPages(String chapterUrl, String mangaUrl) async =>
      [];
}

class _FakeStore extends AppStore {
  final MangaDetail canned;
  final bool adultMode;
  _FakeStore(this.canned, {this.adultMode = false});
  @override
  CatalogService get catalog => CatalogService(
        safeSources: [_FakeSource(_detail(adult: false))],
        adultSources: [_FakeSource(_detail(adult: true))],
      );
  @override
  bool get adult => adultMode;
  @override
  bool get offline => false;
}

class _FakePathProvider extends PathProviderPlatform {
  final String docsPath;
  _FakePathProvider(this.docsPath);
  @override
  Future<String?> getApplicationDocumentsPath() async => docsPath;
  @override
  Future<String?> getTemporaryPath() async => docsPath;
}

void main() {
  setUpAll(() async {
    final tmp = await Directory.systemTemp.createTemp('xcomix-v183-');
    PathProviderPlatform.instance = _FakePathProvider(tmp.path);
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
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Future<AppStore> pumpDetail(WidgetTester tester, {required bool adult}) async {
    phone(tester);
    final canned = _detail(adult: adult);
    final store = _FakeStore(canned, adultMode: adult);
    await store.init();
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(adult),
          home: DetailScreen(manga: canned.manga),
        ),
      ),
    );
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 200));
      if (find.text('Start Reading').evaluate().isNotEmpty) break;
    }
    expect(find.text('Start Reading'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    return store;
  }

  Future<void> settle(WidgetTester tester, AppStore store) async {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(seconds: 2));
    });
    await tester.pump(const Duration(seconds: 20));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(seconds: 2));
    });
    await tester.pump(const Duration(seconds: 20));
    store.dispose();
  }

  testWidgets('v183 detail safe action row', (tester) async {
    final store = await pumpDetail(tester, adult: false);
    await expectLater(find.byType(DetailScreen),
        matchesGoldenFile('goldens/v183_detail_safe.png'));
    await settle(tester, store);
  });

  testWidgets('v183 detail safe similar row', (tester) async {
    final store = await pumpDetail(tester, adult: false);
    // Similar loads after detail and sits below the chapter list
    // (lazy sliver): scroll until it builds.
    await tester.pump(const Duration(seconds: 2));
    await tester.scrollUntilVisible(find.text('More like this'), 300);
    expect(find.text('More like this'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 500));
    await expectLater(find.byType(DetailScreen),
        matchesGoldenFile('goldens/v183_detail_similar.png'));
    await settle(tester, store);
  });

  testWidgets('v183 detail adult action row', (tester) async {
    final store = await pumpDetail(tester, adult: true);
    await expectLater(find.byType(DetailScreen),
        matchesGoldenFile('goldens/v183_detail_adult.png'));
    await settle(tester, store);
  });

}
