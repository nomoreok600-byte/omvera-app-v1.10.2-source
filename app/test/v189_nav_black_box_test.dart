// v1.8.9: black box behind the floating bottom nav (user video).
// The shell Scaffold had no extendBody, so the body stopped above
// the bottomNavigationBar slot and the slot painted the solid
// scaffold background as a black rectangle around the glass pill.
// Now: extendBody + extendBodyBehindAppBar, aurora/content run
// full-screen behind nav and header, tab scrollables carry
// kFloatingNavClearance bottom padding.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus_platform_interface/wakelock_plus_platform_interface.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/fx.dart';
import 'package:xcomix/main.dart';
import 'package:xcomix/models.dart';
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
  String get key => adult ? 'adult-v189' : 'safe-v189';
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

class _LoggedInStore extends _Store {
  _LoggedInStore({required super.adultMode, required super.catalog});
  @override
  bool get loggedIn => true;
}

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
    tmpDocs = await Directory.systemTemp.createTemp('xcomix-v189-test-');
    PathProviderPlatform.instance = _FakePathProvider(tmpDocs.path);
  });

  void phone(WidgetTester tester) {
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  for (final adult in [false, true]) {
    testWidgets(
        'shell ${adult ? 'adult' : 'safe'}: body extends behind nav, '
        'no black box, content under glass', (tester) async {
      phone(tester);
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
            home: const MainShell(),
          ),
        ),
      );
      for (var i = 0; i < 16; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      // The shell Scaffold must extend behind nav + header.
      final scaffold = tester.widget<Scaffold>(
        find.ancestor(
          of: find.byType(GlassNavBar),
          matching: find.byType(Scaffold),
        ),
      );
      expect(scaffold.extendBody, isTrue,
          reason: 'body must run behind the floating nav (no black box)');
      expect(scaffold.extendBodyBehindAppBar, isTrue,
          reason: 'aurora must run behind the transparent header');
      expect(find.byType(BackdropFilter), findsWidgets);
      // Aurora fills the whole screen, including behind the nav.
      final auroraSize = tester.getSize(find.byType(AuroraBackground).first);
      expect(auroraSize.height, 844);
      // Scroll Home mid-content: cards pass under the nav glass.
      await tester.drag(
          find.byType(CustomScrollView).first, const Offset(0, -900));
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await expectLater(
        find.byType(MainShell),
        matchesGoldenFile(
            'goldens/v189_home_nav_${adult ? 'adult' : 'safe'}.png'),
      );
      // Browse + Library tabs render with the same floating nav.
      await tester.tap(find.text('Browse'));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await expectLater(
        find.byType(MainShell),
        matchesGoldenFile(
            'goldens/v189_browse_nav_${adult ? 'adult' : 'safe'}.png'),
      );
      await tester.tap(find.text('Library'));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await expectLater(
        find.byType(MainShell),
        matchesGoldenFile(
            'goldens/v189_library_nav_${adult ? 'adult' : 'safe'}.png'),
      );
      store.dispose();
    });
  }

  test('history: one entry per series, latest chapter, count = series',
      () async {
    SharedPreferences.setMockInitialValues({});
    final catalog = CatalogService(
      safeSources: [_Source(false)],
      adultSources: [_Source(true)],
    );
    final store = _LoggedInStore(adultMode: false, catalog: catalog);
    await store.init();
    HistoryEntry row(String id, String ch, String at, {bool? adult}) =>
        HistoryEntry(
          mangaId: id,
          chapterId: ch,
          updatedAt: at,
          title: 'Damn Reincarnation',
          slug: 'damn-reincarnation',
          coverUrl: '',
          isAdult: adult ?? false,
        );
    await store.setCachedServerData(history: [
      row('katana--damn', 'katana--damn--chapter-98', '2026-12-14T08:00:00'),
      row('katana--damn', 'katana--damn--chapter-103', '2026-12-14T08:30:00'),
      row('katana--damn', 'katana--damn--chapter-100', '2026-12-14T08:10:00'),
      row('katana--other', 'katana--other--chapter-5', '2026-12-14T09:00:00'),
      row('buddy--adult', 'buddy--adult--chapter-1', '2026-12-14T09:30:00',
          adult: true),
    ]);
    final grouped = store.groupedServerHistoryEntries();
    expect(grouped.length, 2, reason: 'safe series only, collapsed');
    expect(grouped.first.mangaId, 'katana--other', reason: 'recency order');
    expect(grouped.last.chapterId, 'katana--damn--chapter-103',
        reason: 'latest chapter shown');
    expect(store.libraryHistoryCount, 2, reason: 'count = series');
    // Raw rows retained for read-state resolution.
    expect(store.serverHistoryEntries().length, 4);
    store.dispose();
  });

  test('dedupeHistoryBySeries: same-timestamp bulk mirror, higher chapter', () {
    HistoryEntry row(String ch) => HistoryEntry(
          mangaId: 'katana--damn',
          chapterId: ch,
          updatedAt: '2026-12-14T08:37:00',
          title: 'Damn Reincarnation',
          slug: 'damn-reincarnation',
          coverUrl: '',
          isAdult: false,
        );
    final out = dedupeHistoryBySeries([
      row('katana--damn--chapter-98'),
      row('katana--damn--chapter-103'),
      row('katana--damn--chapter-101'),
    ]);
    expect(out.length, 1);
    expect(out.single.chapterId, 'katana--damn--chapter-103');
  });
}
