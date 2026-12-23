// v1.9.0 WEBNOVELS goldens (Safe, phone width): You switcher,
// Novel Home/Browse/Detail/Reader/Library. Fake novel source, no
// network, no source names anywhere user-facing.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/fx.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/novels/novel_downloads.dart';
import 'package:xcomix/novels/novel_reader.dart';
import 'package:xcomix/novels/novel_sources.dart';
import 'package:xcomix/screens/browse.dart';
import 'package:xcomix/screens/detail.dart';
import 'package:xcomix/screens/home.dart';
import 'package:xcomix/screens/library.dart';
import 'package:xcomix/screens/you.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

import 'audit_part2_harness.dart';

class _FakePathProvider extends PathProviderPlatform {
  _FakePathProvider(this.docsPath);
  final String docsPath;
  @override
  Future<String?> getApplicationDocumentsPath() async => docsPath;
  @override
  Future<String?> getTemporaryPath() async => docsPath;
}

const _titles = [
  'Shadow Slave',
  'Lord of the Mysteries',
  'Reverend Insanity',
  'The Beginning After the End',
  'Omniscient Reader',
  'Martial World',
  'Warlock of the Magus World',
  'A Will Eternal',
  'I Shall Seal the Heavens',
  'Renegade Immortal',
  'Perfect World',
  'Coiling Dragon',
];

ListItem _item(int i) => ListItem(
      url: 'https://example.invalid/novel-$i.html',
      title: _titles[i % _titles.length],
      status: i % 4 == 0 ? 'Completed' : 'Ongoing',
      genres: const ['Action', 'Fantasy'],
      latestChapter: '${300 + i * 17}',
    );

class _NovelSource implements SourceClient, NovelTextSource {
  @override
  String get key => 'fwn-net';
  @override
  String get origin => 'https://example.invalid';
  @override
  bool get isAdult => false;
  @override
  String get defaultType => 'Novel';

  List<ListItem> _page(int page) =>
      [for (var i = 0; i < 22; i++) _item((page - 1) * 22 + i)];

  @override
  Future<List<ListItem>> latest({int page = 1}) async => _page(page);
  @override
  Future<List<ListItem>> popular() async => _page(1);
  Future<List<ListItem>> popularPage(int page) async => _page(page);
  @override
  Future<List<ListItem>> completed({int page = 1}) async =>
      _page(page).where((i) => i.status == 'Completed').toList();
  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async => _page(1);
  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async =>
      _page(page);
  @override
  Future<List<Genre>> genreList() async => novelGenreList(key);
  @override
  Future<MangaDetail> detail(String detailUrl) async {
    final manga = Manga.direct(
      id: 'fwn-net--shadow-slave',
      slug: 'shadow-slave',
      title: 'Shadow Slave',
      coverUrl: '',
      status: 'Ongoing',
      type: 'Novel',
      isAdult: false,
      source: 'fwn-net',
      sourceUrl: detailUrl,
      genres: const ['Action', 'Fantasy', 'Adventure'],
    );
    return MangaDetail(
      manga: manga,
      author: 'Guiltythree',
      synopsis:
          'Growing up in poverty, Sunny never expected anything good from '
          'life. However, even he did not anticipate being chosen by the '
          'Nightmare Spell and becoming one of the Awakened.',
      genres: [
        Genre(id: 'a', name: 'Action', slug: 'Action', partition: 'safe', isAdult: false),
        Genre(id: 'f', name: 'Fantasy', slug: 'Fantasy', partition: 'safe', isAdult: false),
      ],
      ratingCount: 0,
      chapters: [
        for (var i = 1; i <= 120; i++)
          Chapter(
            id: 'https://example.invalid/shadow-slave/chapter-$i.html',
            mangaId: manga.id,
            number: '$i',
            title: 'Chapter $i: Nightmare $i',
          ),
      ],
    );
  }

  @override
  Future<List<String>> chapterPages(String chapterUrl, String mangaUrl) async =>
      const [];
  @override
  Future<List<String>> chapterParagraphs(
          String chapterUrl, String mangaUrl) async =>
      [
        for (var i = 0; i < 24; i++)
          'The shadows moved like living things around Sunny, and for '
              'the first time in his life he understood that the '
              'darkness was not empty. Paragraph $i of the nightmare.'
      ];
  @override
  String detailUrlForSlug(String slug) =>
      'https://example.invalid/$slug.html';
}

void main() {
  late Directory docs;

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
    HttpOverrides.global = AuditHttpOverrides();
    docs = await Directory.systemTemp.createTemp('v190_shots_');
    PathProviderPlatform.instance = _FakePathProvider(docs.path);
  });

  tearDownAll(() async {
    HttpOverrides.global = null;
    await docs.delete(recursive: true);
  });

  Future<AuditStore> novelStore(WidgetTester tester) async {
    final store = AuditStore(
      signedIn: true,
      adult: false,
      user: const {
        'id': 'me',
        'username': 'rifat',
        'email': 'rifat@example.com',
      },
      catalog: CatalogService(
          safeSources: [_NovelSource()], adultSources: const []),
      bookmarks: [
        Manga.direct(
          id: 'fwn-net--shadow-slave',
          slug: 'shadow-slave',
          title: 'Shadow Slave',
          coverUrl: '',
          status: 'Ongoing',
          type: 'Novel',
          isAdult: false,
          source: 'fwn-net',
          sourceUrl: 'https://example.invalid/shadow-slave.html',
        ),
      ],
    );
    await tester.runAsync(() async {
      await store.init();
      await store.setMediaMode(MediaMode.novels);
    });
    return store;
  }

  Future<void> shot(WidgetTester tester, String name, Widget home,
      {bool runAsyncPump = false}) async {
    auditSetPhone(tester);
    final store = await novelStore(tester);
    final app = ChangeNotifierProvider<AppStore>.value(
      value: store,
      child: MaterialApp(
        theme: XcomixTheme.themeFor(false),
        home: AuroraBackground(child: home),
      ),
    );
    if (runAsyncPump) {
      await tester.runAsync(() async {
        await tester.pumpWidget(app);
        await Future<void>.delayed(const Duration(milliseconds: 700));
      });
    } else {
      await tester.pumpWidget(app);
    }
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump(const Duration(milliseconds: 350));
    await auditSettleFrames(tester);
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/v190/$name.png'),
    );
  }

  testWidgets('you switcher novels', (tester) async {
    await shot(tester, 'you-switcher-novels',
        const Scaffold(body: YouScreen()));
  });

  testWidgets('novel home', (tester) async {
    await shot(tester, 'novel-home',
        Scaffold(body: HomeScreen(onGoBrowse: () {})));
  });

  testWidgets('novel browse', (tester) async {
    await shot(
        tester, 'novel-browse', const Scaffold(body: BrowseScreen()));
  });

  testWidgets('novel detail', (tester) async {
    final manga = Manga.direct(
      id: 'fwn-net--shadow-slave',
      slug: 'shadow-slave',
      title: 'Shadow Slave',
      coverUrl: '',
      status: 'Ongoing',
      type: 'Novel',
      isAdult: false,
      source: 'fwn-net',
      sourceUrl: 'https://example.invalid/shadow-slave.html',
    );
    await shot(tester, 'novel-detail', DetailScreen(manga: manga));
  });

  testWidgets('novel reader', (tester) async {
    NovelDownloads.instance.resetForTest();
    final manga = Manga.direct(
      id: 'fwn-net--shadow-slave',
      slug: 'shadow-slave',
      title: 'Shadow Slave',
      coverUrl: '',
      status: 'Ongoing',
      type: 'Novel',
      isAdult: false,
      source: 'fwn-net',
      sourceUrl: 'https://example.invalid/shadow-slave.html',
    );
    final chapters = [
      for (var i = 1; i <= 3; i++)
        Chapter(
          id: 'https://example.invalid/shadow-slave/chapter-$i.html',
          mangaId: manga.id,
          number: '$i',
          title: 'Chapter $i: Nightmare $i',
        ),
    ];
    await tester.runAsync(() => NovelDownloads.instance
        .downloadChapters(manga, [chapters.first],
            fetch: (_) async => [
                  for (var i = 0; i < 24; i++)
                    'The shadows moved like living things around Sunny, '
                        'and for the first time in his life he understood '
                        'that the darkness was not empty. Paragraph $i.'
                ]));
    await shot(
      tester,
      'novel-reader',
      NovelReaderScreen(
          manga: manga, chapter: chapters.first, allChapters: chapters),
      runAsyncPump: true,
    );
  });

  testWidgets('novel library', (tester) async {
    await shot(tester, 'novel-library',
        const Scaffold(body: LibraryScreen()));
  });
}
