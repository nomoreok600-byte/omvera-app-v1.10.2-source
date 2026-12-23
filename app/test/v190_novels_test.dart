// v1.9.0 WEBNOVELS: media switcher persistence + no-18+ in novels,
// extractor parsing per source family, reader settings/position
// resume, novel downloads offline round-trip, library partition.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/novels/media_switcher.dart';
import 'package:xcomix/novels/novel_downloads.dart';
import 'package:xcomix/novels/novel_reader.dart';
import 'package:xcomix/novels/novel_sources.dart';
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

Manga _novel(String id, String title) => Manga(
      id: id,
      slug: 'shadow-slave',
      title: title,
      coverUrl: '',
      status: 'Ongoing',
      type: 'Novel',
      source: 'fwn-net',
      isAdult: false,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('media switcher + no 18+ in novels', () {
    test('switch persists; novels force Safe; manga mode restored',
        () async {
      SharedPreferences.setMockInitialValues({'xcomix_adult': '1'});
      final store = AppStore();
      await store.init();
      expect(store.isNovel, isFalse);
      expect(store.adult, isTrue);

      await store.setMediaMode(MediaMode.novels);
      expect(store.isNovel, isTrue);
      expect(store.adult, isFalse, reason: 'no 18+ in novels');
      expect(store.mangaAdult, isTrue, reason: 'stored manga mode kept');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('xcomix_media_mode'), 'novels');

      await store.setMediaMode(MediaMode.manga);
      expect(store.adult, isTrue, reason: 'manga mode restored');

      // Relaunch in novels: persisted choice loads.
      SharedPreferences.setMockInitialValues(
          {'xcomix_adult': '1', 'xcomix_media_mode': 'novels'});
      final store2 = AppStore();
      await store2.init();
      expect(store2.isNovel, isTrue);
      expect(store2.adult, isFalse);
    });

    testWidgets('switcher shows two boxes, tap switches whole app',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = AppStore();
      await tester.runAsync(() => store.init());
      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: store,
          child: MaterialApp(
            theme: XcomixTheme.themeFor(false),
            home: const Scaffold(body: MediaSwitcher()),
          ),
        ),
      );
      expect(find.text('Manga'), findsOneWidget);
      expect(find.text('Novels'), findsOneWidget);
      await tester.tap(find.text('Novels'));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      expect(store.isNovel, isTrue);
      await tester.tap(find.text('Manga'));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      expect(store.isNovel, isFalse);
    });
  });

  group('extractor parsing', () {
    test('fwn cards: adult genres dropped, Full = Completed', () {
      const html = '''
<div class="li-row"><div class="pic"><a href="/shadow-slave.html"><img src="/covers/ss.jpg"></a></div>
<h3 class="tit"><a href="/shadow-slave.html">Shadow Slave</a></h3>
<div class="core"><span>4.5</span></div>
<div class="desc"><p class="item"><span class="s1">Web Novel</span></p>
<p class="item"><a href="/genre/Action">Action</a><a href="/genre/Fantasy">Fantasy</a></p>
<p class="item"><span class="s1">3268 Chapters</span></p></div></div>
<div class="li-row"><div class="pic"><a href="/done-one.html"><img src="/covers/d.jpg"></a></div>
<h3 class="tit"><a href="/done-one.html">Done One</a></h3>
<div class="core"><span>0.0</span></div>
<div class="desc"><p class="item"><a href="/genre/Romance">Romance</a></p>
<p class="item"><span class="s2">Full</span><span class="s1">120 Chapters</span></p></div></div>
<div class="li-row"><div class="pic"><a href="/smut.html"><img src="/covers/s.jpg"></a></div>
<h3 class="tit"><a href="/smut.html">Smut Tale</a></h3>
<div class="desc"><p class="item"><a href="/genre/Adult">Adult</a></p>
<p class="item"><span class="s1">9 Chapters</span></p></div></div>''';
      final items = parseFwnCards(html, 'https://freewebnovel.net');
      expect(items.map((i) => i.title), ['Shadow Slave', 'Done One']);
      expect(items.first.latestChapter, '3268');
      expect(items.first.genres, containsAll(['Action', 'Fantasy']));
      expect(items.last.status, 'Completed');
    });

    test('chapter option list: all chapters, numbers parsed', () {
      const html = '''
<select><option value="/shadow-slave/chapter-1-nightmare-begins.html">Chapter 1: Nightmare Begins</option>
<option value="/shadow-slave/chapter-2.html">Chapter 2</option>
<option value="/shadow-slave/3-third.html">Chapter 3: Third</option></select>''';
      final chapters =
          parseFwnChapterRows(html, 'https://freewebnovel.net');
      expect(chapters, hasLength(3));
      expect(chapters.map((c) => novelChapterNumber(c.title)),
          ['1', '2', '3']);
      expect(chapters.first.url,
          'https://freewebnovel.net/shadow-slave/chapter-1-nightmare-begins.html');
    });

    test('chapter text: clean paragraphs, junk stripped', () {
      const html = '''
<html><body><nav>Home Latest</nav>
<div id="chapter-content" class="chapter-c">
<p>Chapter 1: Nightmare Begins</p>
<p>Sunny woke in the dark.</p>
<p>Translator: someone</p>
<p>He counted the shadows, slowly.</p>
</div><footer>ads</footer></body></html>''';
      final paras = parseNovelParagraphs(html);
      expect(paras, ['Sunny woke in the dark.', 'He counted the shadows, slowly.']);
    });

    test('novelweb content normalization: html and plain text', () {
      expect(normalizeNovelContent('<p>One.</p><p>Two.</p>'),
          ['One.', 'Two.']);
      expect(normalizeNovelContent('One.\r\n\r\nTwo.'), ['One.', 'Two.']);
    });

    test('genre taxonomy has no adult genres', () {
      for (final g in kNovelGenres) {
        expect(kNovelAdultGenres.contains(g), isFalse, reason: g);
      }
      expect(kNovelGenres, contains('Romance'));
    });

    test('novel ids recognized; manga ids untouched', () {
      expect(isNovelId('fwn-net--shadow-slave'), isTrue);
      expect(isNovelId('novelweb--abc'), isTrue);
      expect(isNovelId('katana--one-piece'), isFalse);
    });
  });

  group('novel downloads offline round-trip', () {
    test('download, read back, delete', () async {
      final dir = await Directory.systemTemp.createTemp('novel_dl_');
      PathProviderPlatform.instance = _FakePathProvider(dir.path);
      NovelDownloads.instance.resetForTest();
      final dl = NovelDownloads.instance;
      await dl.init();
      final manga = _novel('fwn-net--shadow-slave', 'Shadow Slave');
      final chapter = Chapter(
          id: 'https://freewebnovel.net/shadow-slave/chapter-1.html',
          mangaId: manga.id,
          number: '1',
          title: 'Chapter 1');
      final result = await dl.downloadChapters(manga, [chapter],
          fetch: (_) async => ['First para.', 'Second para.']);
      expect(result.done, 1);
      expect(result.failed, 0);
      expect(dl.isDownloaded(chapter.id), isTrue);
      expect(await dl.paragraphsFor(chapter.id),
          ['First para.', 'Second para.']);
      final offline = dl.offlineDetailFor(manga.id);
      expect(offline, isNotNull);
      expect(offline!.chapters, hasLength(1));
      await dl.deleteChapter(chapter.id);
      expect(dl.isDownloaded(chapter.id), isFalse);
      await dir.delete(recursive: true);
    });
  });

  group('library partition', () {
    test('guest bookmarks partitioned by media', () async {
      final mangaJson = jsonEncode(Manga(
        id: 'katana--one-piece',
        slug: 'one-piece',
        title: 'One Piece',
        coverUrl: '',
        status: 'Ongoing',
        type: 'Manga',
        source: 'katana',
        isAdult: false,
      ).toJson());
      final novelJson =
          jsonEncode(_novel('fwn-net--shadow-slave', 'Shadow Slave').toJson());
      SharedPreferences.setMockInitialValues({
        'xcomix_guest_bookmarks': [mangaJson, novelJson],
      });
      final store = AppStore();
      await store.init();
      expect(store.guestBookmarkMangas().map((m) => m.title), ['One Piece']);
      await store.setMediaMode(MediaMode.novels);
      expect(store.guestBookmarkMangas().map((m) => m.title), ['Shadow Slave']);
    });
  });

  group('reader', () {
    testWidgets('renders paragraphs; settings sheet opens', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final dir = (await tester
          .runAsync(() => Directory.systemTemp.createTemp('novel_reader_')))!;
      PathProviderPlatform.instance = _FakePathProvider(dir.path);
      final store = AppStore();
      await tester.runAsync(() => store.init());
      final manga = _novel('fwn-net--shadow-slave', 'Shadow Slave');
      final chapter = Chapter(
          id: 'https://freewebnovel.net/shadow-slave/chapter-1.html',
          mangaId: manga.id,
          number: '1',
          title: 'Chapter 1');
      // Pre-download so the reader opens offline instantly.
      NovelDownloads.instance.resetForTest();
      await tester.runAsync(() => NovelDownloads.instance
          .downloadChapters(manga, [chapter],
          fetch: (_) async => [
                for (var i = 0; i < 30; i++)
                  'Paragraph $i of the nightmare, long enough to fill '
                      'the page with clean readable text for the test.'
              ]));
      await tester.runAsync(() async {
        await tester.pumpWidget(
          ChangeNotifierProvider.value(
            value: store,
            child: MaterialApp(
              theme: XcomixTheme.themeFor(false),
              home: NovelReaderScreen(
                  manga: manga,
                  chapter: chapter,
                  allChapters: [
                    chapter,
                    Chapter(
                        id: 'https://freewebnovel.net/shadow-slave/chapter-2.html',
                        mangaId: manga.id,
                        number: '2',
                        title: 'Chapter 2'),
                  ]),
            ),
          ),
        );
        // Reader load does real file IO (downloaded paragraphs).
        await Future<void>.delayed(const Duration(milliseconds: 600));
      });
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.textContaining('Paragraph 0'), findsWidgets);
      // Tap center to show chrome, open settings.
      await tester.tapAt(const Offset(200, 400));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byIcon(Icons.text_fields), findsOneWidget);
      await tester.tap(find.byIcon(Icons.text_fields));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Font size'), findsOneWidget);
      expect(find.text('Sepia'), findsOneWidget);
      await tester.runAsync(() => dir.delete(recursive: true));
    });
  });
}
