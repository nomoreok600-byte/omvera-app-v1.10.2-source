// v1.8.7: previous frosted-glass bottom nav restored, tap current
// tab icon scrolls to top (only when deep), Home hero = ALL
// trending (no genre limit) separate from Trending Romance rail,
// Library status chips in ONE horizontal slider row.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus_platform_interface/wakelock_plus_platform_interface.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/downloads.dart';
import 'package:xcomix/fx.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/home.dart';
import 'package:xcomix/screens/library.dart';
import 'package:xcomix/screens/splash.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

class _FakePathProvider extends PathProviderPlatform {
  _FakePathProvider(this.docsPath);
  final String docsPath;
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

class _Source implements SourceClient {
  _Source(this.adult);
  final bool adult;
  String get _tag => adult ? 'Adult' : 'Safe';
  @override
  String get key => adult ? 'adult-v187' : 'safe-v187';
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
  Future<List<ListItem>> popular() async => _list('Trending', 1, 60);
  @override
  Future<List<ListItem>> completed({int page = 1}) async =>
      page <= 3 ? _list('Complete', (page - 1) * 30 + 1, 30) : const [];
  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async => const [];
  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async =>
      page <= 2 ? _list('Romance', (page - 1) * 24 + 1, 24) : const [];
  @override
  Future<List<Genre>> genreList() async => [
        Genre(
          id: '${adult ? 'adult' : 'safe'}--romance',
          name: 'Romance',
          slug: 'romance',
          partition: adult ? 'adult' : 'safe',
          isAdult: adult,
        ),
      ];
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

class _MixedSource implements SourceClient {
  _MixedSource(this.adult);
  final bool adult;
  @override
  String get key => adult ? 'adult-mixed' : 'safe-mixed';
  @override
  String get origin => 'https://example.com';
  @override
  bool get isAdult => adult;
  @override
  String get defaultType => 'Manga';

  ListItem _it(String slug, String title,
          {String status = '', List<String> genres = const []}) =>
      ListItem(
        url: 'https://example.com/title/$slug',
        title: title,
        status: status,
        genres: genres,
      );

  @override
  Future<List<ListItem>> latest({int page = 1}) async => const [];
  @override
  Future<List<ListItem>> popular() async => const [];
  @override
  Future<List<ListItem>> completed({int page = 1}) async {
    // Page 1 mostly ongoing (listing ignored its filter), page 2
    // genuinely completed: fill-up must backfill, never pad.
    if (page == 1) {
      return [
        _it('ongoing-1', 'Ongoing One', status: 'Ongoing'),
        _it('done-1', 'Done One', status: 'Completed'),
        _it('unknown-1', 'Unknown One'),
      ];
    }
    if (page == 2) {
      return [
        _it('done-2', 'Done Two', status: 'Completed'),
        _it('done-3', 'Done Three', status: 'Completed'),
      ];
    }
    return const [];
  }

  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async => const [];
  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async {
    if (page == 1) {
      return [
        _it('action-1', 'Action One', genres: const ['Drama', 'Action']),
        _it('romance-1', 'Romance One', genres: const ['Romance', 'Drama']),
        _it('nometa-1', 'No Meta One'),
      ];
    }
    if (page == 2) {
      return [
        _it('romance-2', 'Romance Two', genres: const ['romance']),
        _it('romance-3', 'Romance Three', genres: const ['Romance']),
      ];
    }
    return const [];
  }

  @override
  Future<List<Genre>> genreList() async => [
        Genre(
          id: '${adult ? 'adult' : 'safe'}--romance',
          name: 'Romance',
          slug: 'romance',
          partition: adult ? 'adult' : 'safe',
          isAdult: adult,
        ),
      ];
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

Manga _manga(String slug, String title) => Manga(
      id: 'katana--$slug',
      slug: slug,
      title: title,
      coverUrl: '',
      status: 'Ongoing',
      type: 'Manga',
      isAdult: false,
      latestChapter: '12',
      genres: const ['Romance'],
    );

void main() {
  late Directory tmpDocs;

  setUpAll(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null,
    );
    WakelockPlusPlatformInterface.instance = _FakeWakelock();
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
    tmpDocs = await Directory.systemTemp.createTemp('xcomix-v187-test-');
    PathProviderPlatform.instance = _FakePathProvider(tmpDocs.path);
  });

  void phone(WidgetTester tester) {
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  testWidgets('tap current tab: deep scroll goes top, near top untouched',
      (tester) async {
    phone(tester);
    final controller = ScrollController();
    TabScrollTop.register(0, controller);
    addTearDown(() {
      TabScrollTop.unregister(0, controller);
      controller.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView.builder(
            controller: controller,
            itemCount: 200,
            itemBuilder: (_, i) => SizedBox(height: 60, child: Text('Row $i')),
          ),
        ),
      ),
    );
    await tester.pump();
    // Near top (top section still visible): no-op.
    controller.jumpTo(120);
    await tester.pump();
    expect(TabScrollTop.request(0), isFalse);
    await tester.pump(const Duration(milliseconds: 600));
    expect(controller.offset, 120);
    // Deep: smooth-scrolls to top.
    controller.jumpTo(4000);
    await tester.pump();
    expect(TabScrollTop.request(0), isTrue);
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(controller.offset, 0);
  });

  for (final adult in [false, true]) {
    testWidgets('bottom nav ${adult ? 'adult' : 'safe'}: frosted glass',
        (tester) async {
      phone(tester);
      await tester.pumpWidget(
        MaterialApp(
          theme: XcomixTheme.themeFor(adult),
          home: Scaffold(
            backgroundColor:
                adult ? XcomixTheme.adultBackground : XcomixTheme.background,
            body: const AuroraBackground(child: SizedBox.expand()),
            bottomNavigationBar:
                GlassNavBar(index: 0, msgUnread: 0, onTap: (_) {}),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(BackdropFilter), findsOneWidget,
          reason: 'previous frosted-glass nav restored');
      expect(find.text('Home'), findsOneWidget);
      expect(find.text('Library'), findsOneWidget);
      await expectLater(
        find.byType(GlassNavBar),
        matchesGoldenFile(
            'goldens/v187_bottom_nav_${adult ? 'adult' : 'safe'}.png'),
      );
    });

    testWidgets(
        'home ${adult ? 'adult' : 'safe'}: hero is ALL trending, '
        'romance rail stays romance', (tester) async {
      phone(tester);
      clearHomeModeCacheForTest();
      SharedPreferences.setMockInitialValues({});
      final catalog = CatalogService(
        safeSources: [_Source(false)],
        adultSources: [_Source(true)],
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
      final tag = adult ? 'Adult' : 'Safe';
      // Hero slide 1 = general trending, NOT the romance rail top.
      expect(find.text('$tag Trending 1'), findsOneWidget,
          reason: 'hero fed by all-genre trending');
      // Romance rail still romance-only.
      expect(
          find.descendant(
            of: find.byKey(const ValueKey('home-section-romance')),
            matching: find.text('$tag Romance 1'),
          ),
          findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(seconds: 1));
      });
      await tester.pump(const Duration(seconds: 6));
      store.dispose();
    });
  }

  testWidgets('library status chips: one horizontal slider row',
      (tester) async {
    phone(tester);
    SharedPreferences.setMockInitialValues({});
    final store = AppStore();
    await store.init();
    for (final m in [
      _manga('alpha', 'Safe Alpha'),
      _manga('beta', 'Safe Beta'),
      _manga('gamma', 'Safe Gamma'),
    ]) {
      await store.toggleGuestBookmark(m);
    }
    await tester.runAsync(() async {
      await DownloadManager.instance.init();
    });
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: Scaffold(body: LibraryScreen(onGoBrowse: () {})),
        ),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    await tester.tap(find.byKey(const ValueKey('library-tab-Bookmarks')));
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    final slider = find.byKey(const ValueKey('library-status-chip-slider'));
    expect(slider, findsOneWidget);
    final listView = tester.widget<ListView>(slider);
    expect(listView.scrollDirection, Axis.horizontal);
    // All chips on ONE row: same vertical centre.
    final allY = tester.getCenter(find.text('All (3)')).dy;
    final readingY = tester.getCenter(find.text('Reading (3)')).dy;
    expect((allY - readingY).abs(), lessThan(2));
    // Slide the row: last chip becomes reachable + tappable.
    await tester.drag(slider, const Offset(-320, 0));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(find.text('Dropped (0)'), findsOneWidget);
    final droppedY = tester.getCenter(find.text('Dropped (0)')).dy;
    expect((allY - droppedY).abs(), lessThan(2),
        reason: 'still the same single row after sliding');
    await tester.tap(find.text('Dropped (0)'));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(find.textContaining('No Dropped titles yet'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(seconds: 1));
    });
    await tester.pump(const Duration(seconds: 5));
    store.dispose();
  });

  for (final adult in [false, true]) {
    testWidgets(
        'header logo ${adult ? 'adult' : 'safe'}: X spin + slide, settles',
        (tester) async {
      phone(tester);
      await tester.pumpWidget(
        MaterialApp(
          theme: XcomixTheme.themeFor(adult),
          home: Scaffold(
            backgroundColor:
                adult ? XcomixTheme.adultBackground : XcomixTheme.background,
            appBar: AppBar(
              backgroundColor: Colors.transparent,
              elevation: 0,
              title: AnimatedLogo(
                adult: adult,
                replayEvery: const Duration(minutes: 3),
              ),
            ),
            body: const SizedBox.expand(),
          ),
        ),
      );
      // Mid-animation frame: logo flipping, letters sliding in.
      await tester.pump(const Duration(milliseconds: 700));
      expect(find.byType(AnimatedLogo), findsOneWidget);
      expect(find.bySemanticsLabel('Omvera'), findsOneWidget);
      await expectLater(
        find.byType(AppBar),
        matchesGoldenFile(
            'goldens/v187_header_${adult ? 'adult' : 'safe'}.png'),
      );
      // Settles still after ~1.5s.
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      expect(find.bySemanticsLabel('Omvera'), findsOneWidget);
      await expectLater(
        find.byType(AppBar),
        matchesGoldenFile(
            'goldens/v187_header_settled_${adult ? 'adult' : 'safe'}.png'),
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('splash ${adult ? 'adult' : 'safe'}: animated logo center',
        (tester) async {
      phone(tester);
      await tester.pumpWidget(
        MaterialApp(
          theme: XcomixTheme.themeFor(adult),
          home: SplashScreen(adult: adult),
        ),
      );
      await tester.pump(const Duration(milliseconds: 700));
      expect(find.byType(AnimatedLogo), findsOneWidget);
      await expectLater(
        find.byType(SplashScreen),
        matchesGoldenFile(
            'goldens/v187_splash_${adult ? 'adult' : 'safe'}.png'),
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final adult in [false, true]) {
    test('complete ${adult ? 'adult' : 'safe'}: only completed, backfilled',
        () async {
      final catalog = CatalogService(
        safeSources: adult ? [] : [_MixedSource(false)],
        adultSources: adult ? [_MixedSource(true)] : [],
      );
      final r = await catalog.completedPage(
          page: 0, limit: 3, adult: adult, cursorScope: 'test-mixed-complete');
      expect(
          r.items.map((m) => m.title), ['Done One', 'Done Two', 'Done Three']);
      expect(r.items.every((m) => m.status == 'Completed'), isTrue);
    });

    test('romance ${adult ? 'adult' : 'safe'}: non-romance dropped, backfilled',
        () async {
      final catalog = CatalogService(
        safeSources: adult ? [] : [_MixedSource(false)],
        adultSources: adult ? [_MixedSource(true)] : [],
      );
      final r = await catalog.browsePage(
        page: 0,
        limit: 3,
        genre: 'romance',
        order: 'popular',
        adult: adult,
        cursorScope: 'test-mixed-romance',
      );
      final titles = r.items.map((m) => m.title).toList();
      expect(titles, isNot(contains('Action One')),
          reason: 'series without Romance genre must not pad the rail');
      expect(titles, containsAll(['Romance One', 'Romance Two']));
      expect(
        r.items
            .where((m) => m.genres.isNotEmpty)
            .every((m) => m.genres.any((g) => g.toLowerCase() == 'romance')),
        isTrue,
      );
    });
  }

  test('markCompleted keeps explicit ongoing, retags unknown', () {
    final out = markCompleted(const [
      ListItem(url: 'u1', title: 'A', status: 'Ongoing'),
      ListItem(url: 'u2', title: 'B'),
      ListItem(url: 'u3', title: 'C', status: 'Completed'),
    ]);
    expect(out.map((e) => e.status), ['Ongoing', 'Completed', 'Completed']);
  });
}
