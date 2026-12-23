/// Landing-page preview screenshots (v1.4.1, after the APK).
///
/// Renders the REAL app screens at phone size (1080x1920) and captures
/// them as goldens, which are then copied to landing/previews/ as
/// home.png / browse.png / detail.png / reader.png / library.png.
///
/// Rules (user, 2026-11-08):
/// - SAFE mode only, no adult content anywhere.
/// - No errors, no missing things: every cover actually loads (no logo
///   fallback tiles, no broken images), no empty states, no skeletons,
///   no clipped text, no broken layouts.
/// - Real app UI from the v1.4.1 build — real screens, not mockups.
///
/// How the "real but reliable" tension is resolved:
/// - The screens, the shell, the image loader and the catalog pipeline
///   are all the real app code (MainShell, HomeScreen, BrowseScreen,
///   DetailScreen, ReaderScreen, LibraryScreen, ScrapedImage).
/// - Content is curated, not random: the titles are REAL live titles
///   whose covers were verified to return HTTP 200 from this VM
///   (probe_covers_test.dart, 22/24 live). Covers are fetched LIVE
///   from the real hosts and decoded for real — the harness only picks
///   WHICH titles, it never draws a fake cover.
/// - Tokenised cover/page URLs (fmcdn, katana page tokens) are resolved
///   LIVE in setUpAll, never hardcoded, so they cannot expire.
/// - The widget-test binding stubs HttpClient to 400, so real HTTP is
///   restored (HttpOverrides.global = null) and every cover/page is
///   warmed into the image cache with precacheImage BEFORE the screen
///   pumps (a stream created in the fake-async zone stalls forever —
///   see detail_screen_test.dart).
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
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
import 'package:xcomix/image_scraper.dart';
import 'package:xcomix/main.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/detail.dart';
import 'package:xcomix/screens/reader.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

/// Verified-good covers (HTTP 200 from this VM, probe 2026-11-08).
/// Stable hosts only — no tokenised fmcdn URLs here (those are resolved
/// live in setUpAll). The detail URLs are never fetched by the harness
/// (no taps); they only need a well-formed slug.
const _shotTitles = <(String, String, String, String)>[
  // (source, title, coverUrl, detailUrl)
  (
    'katana',
    'Sakamoto Days',
    'https://mangakatana.com/imgs/cover/09c/1d/d62e0.jpg',
    'https://mangakatana.com/manga/sakamoto-days',
  ),
  (
    'katana',
    'Magic Emperor',
    'https://mangakatana.com/imgs/cover/04e/5a/f7731.jpg',
    'https://mangakatana.com/manga/magic-emperor',
  ),
  (
    'katana',
    'Villain Classroom',
    'https://mangakatana.com/imgs/cover/09c/25/3b8af.jpg',
    'https://mangakatana.com/manga/villain-classroom',
  ),
  (
    'manganato',
    'Return of the Dragon Girlfriend',
    'https://img-r1.2xstorage.com/thumb/return-of-the-dragon-girlfriend.webp',
    'https://manganato.com/manga-return-of-the-dragon-girlfriend',
  ),
  (
    'manganato',
    'Rise of the Limitless Necromancer',
    'https://img-r1.2xstorage.com/thumb/rise-of-the-limitless-necromancer.webp',
    'https://manganato.com/manga-rise-of-the-limitless-necromancer',
  ),
  (
    'manganato',
    'My Former Disciples Are Obsessed with Me',
    'https://img-r1.2xstorage.com/thumb/my-former-disciples-are-obsessed-with-me.webp',
    'https://manganato.com/manga-my-former-disciples-are-obsessed-with-me',
  ),
  (
    'manhuahot',
    'My Beloved Fool',
    'https://manhuahot.com/wp-content/uploads/2022/10/06-125x180.jpg',
    'https://manhuahot.com/manga/my-beloved-fool/',
  ),
  (
    'manhuahot',
    'I Became a God in a Horror Game',
    'https://manhuahot.com/wp-content/uploads/2026/04/I-Became-a-God-in-a-Horror-Game-125x180.jpg',
    'https://manhuahot.com/manga/i-became-a-god-in-a-horror-game/',
  ),
  (
    'manhuahot',
    'Seize My Boyfriend',
    'https://manhuahot.com/wp-content/uploads/2021/08/Untitled-1-copy-2-125x180.jpg',
    'https://manhuahot.com/manga/seize-my-boyfriend/',
  ),
  (
    'mangatown',
    'Golden Kamui',
    'https://adsmg.mangatown.com/3/2019/8/22/4f8c1b65df3a47b6.png',
    'https://www.mangatown.com/manga/golden_kamui',
  ),
  (
    'mangatown',
    'Cardcaptor Sakura - Clear Card Arc',
    'https://adsmg.mangatown.com/3/2019/8/22/50c077f15d164225.png',
    'https://www.mangatown.com/manga/cardcaptor_sakura_clear_card_arc',
  ),
  (
    'mangatown',
    'Youkoso Jitsuryoku Shijou Shugi no Kyoushitsu e',
    'https://adsmg.mangatown.com/3/2019/8/22/3061b48feb504dbc.png',
    'https://www.mangatown.com/manga/youkoso_jitsuryoku_shijou_shugi_no_kyoushitsu_e',
  ),
];

List<ListItem> _itemsFor(String source) => _shotTitles
    .where((t) => t.$1 == source)
    .map((t) => ListItem(url: t.$4, title: t.$2, coverUrl: t.$3))
    .toList();

/// Live data resolved once in setUpAll (real zone, real HTTP):
/// fresh Berserk cover (fmcdn token), One Piece detail + ch1 pages.
late MangaDetail _berserkLive;
late MangaDetail _onePieceLive;
late List<String> _onePiecePageUrls;
late List<Uint8List> _onePiecePageFiles;
late Directory tmpDocs;

class _ShotSource implements SourceClient {
  final String _key;
  final String _origin;
  _ShotSource(this._key, this._origin);

  @override
  String get key => _key;
  @override
  String get origin => _origin;
  @override
  bool get isAdult => false;
  @override
  String get defaultType => 'Manga';

  @override
  Future<List<ListItem>> latest({int page = 1}) async => _itemsFor(_key);
  @override
  Future<List<ListItem>> popular() async => _itemsFor(_key);
  @override
  Future<List<ListItem>> completed({int page = 1}) async => _itemsFor(_key);
  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async =>
      _itemsFor(_key);
  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async =>
      _itemsFor(_key);
  @override
  Future<List<Genre>> genreList() async => [
        Genre(
            id: 'action',
            name: 'Action',
            slug: 'action',
            partition: 'safe',
            isAdult: false),
        Genre(
            id: 'adventure',
            name: 'Adventure',
            slug: 'adventure',
            partition: 'safe',
            isAdult: false),
        Genre(
            id: 'fantasy',
            name: 'Fantasy',
            slug: 'fantasy',
            partition: 'safe',
            isAdult: false),
        Genre(
            id: 'romance',
            name: 'Romance',
            slug: 'romance',
            partition: 'safe',
            isAdult: false),
      ];
  @override
  Future<MangaDetail> detail(String detailUrl) async {
    if (detailUrl.contains('berserk_of_gluttony')) return _berserkLive;
    if (detailUrl.contains('one-piece')) return _onePieceLive;
    return _berserkLive;
  }

  @override
  Future<List<String>> chapterPages(String chapterUrl, String mangaUrl) async {
    // Only ch1's pages exist in the shot catalog. Any other chapter
    // (e.g. the reader warming the NEXT chapter) throws so the
    // caller falls back instead of precaching 5 tokenised katana
    // page URLs that time out in this VM's test env.
    if (chapterUrl.endsWith('/c1')) return _onePiecePageUrls;
    throw StateError('no pages in shot catalog for $chapterUrl');
  }
}

class _ShotStore extends AppStore {
  final CatalogService _fake;
  _ShotStore()
      : _fake = CatalogService(
          safeSources: [
            _ShotSource('katana', 'https://mangakatana.com'),
            _ShotSource('manganato', 'https://manganato.com'),
            _ShotSource('manhuahot', 'https://manhuahot.com'),
            _ShotSource('mangatown', 'https://www.mangatown.com'),
          ],
          adultSources: [],
        );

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

class _FakeWakelock extends WakelockPlusPlatformInterface {
  // The platform interface (1.3.0) only declares toggle()/enabled;
  // WakelockPlus.enable()/disable() both route through toggle().
  @override
  Future<void> toggle({required bool enable}) async {}
}

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null,
    );
    WakelockPlusPlatformInterface.instance = _FakeWakelock();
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
    // MaterialIcons (Apache-licensed, from the Flutter SDK cache) so
    // the AppBar, nav bar and reader icons render instead of showing
    // as empty squares in the test env.
    final iconLoader = FontLoader('MaterialIcons');
    final iconBytes =
        await File('test/fonts/MaterialIcons-Regular.otf').readAsBytes();
    iconLoader.addFont(Future.value(ByteData.view(iconBytes.buffer)));
    await iconLoader.load();
    tmpDocs = await Directory.systemTemp.createTemp('xcomix-shots-test-');
    PathProviderPlatform.instance = _FakePathProvider(tmpDocs.path);
    // Real HTTP for the whole file: the test binding stubs HttpClient
    // to 400 for every request.
    HttpOverrides.global = null;
    // Resolve the tokenised live data once, here in the real zone:
    // Berserk cover (fmcdn token) + One Piece detail + ch1 pages.
    final live = CatalogService();
    final berserkManga = makeManga(
      source: 'mangatown',
      sourceUrl: 'https://www.mangatown.com/manga/berserk_of_gluttony',
      title: 'Berserk of Gluttony',
    );
    _berserkLive = await live.detail(berserkManga);
    final onePieceManga = makeManga(
      source: 'katana',
      sourceUrl: 'https://mangakatana.com/manga/one-piece.49',
      title: 'One Piece',
    );
    _onePieceLive = await live.detail(onePieceManga);
    final ch1 = _onePieceLive.chapters.first;
    final pages = await live.pages(_onePieceLive.manga, ch1);
    _onePiecePageUrls = pages.pages.map((p) => p.sourceUrl).toList();
    // ignore: avoid_print
    print('SHOTS: berserk cover=${_berserkLive.manga.coverUrl} '
        'chapters=${_onePieceLive.chapters.length} '
        'pages=${_onePiecePageUrls.length}');
    expect(_berserkLive.manga.coverUrl, isNotEmpty);
    expect(_onePiecePageUrls.length, greaterThan(10));
    // Download the first 5 chapter pages with curl (real zone, proxy
    // env works here). Dart's HttpClient does NOT use the proxy env
    // vars, and direct egress to i1.mangakatana.com is blocked on
    // this VM — streamed page loads time out after 20s in tests.
    // The reader shot seeds these as a completed download instead,
    // so the pages render from local files.
    _onePiecePageFiles = <Uint8List>[];
    for (var i = 0; i < 5; i++) {
      final file = File('${tmpDocs.path}/op-page-$i.jpg');
      final result = await Process.run('curl', [
        '-s',
        '-A',
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
            '(KHTML, like Gecko) Chrome/120.0 Safari/537.36',
        '-H',
        'Referer: https://mangakatana.com/',
        '-o',
        file.path,
        _onePiecePageUrls[i],
      ]);
      expect(result.exitCode, 0, reason: 'curl failed for One Piece page $i');
      final bytes = await file.readAsBytes();
      expect(bytes.lengthInBytes, greaterThan(1000),
          reason: 'One Piece page $i downloaded empty');
      _onePiecePageFiles.add(bytes);
    }
  });

  Future<AppStore> readyStore() async {
    final store = _ShotStore();
    await store.init();
    return store;
  }

  /// Warm the image cache for [urls] BEFORE the screen pumps: a hero
  /// stream created in the fake-async zone stalls its fetch + decode
  /// forever. Warms through a throwaway context, then the screen loads
  /// synchronously from the cache.
  Future<void> warmCovers(WidgetTester tester, List<String> urls) async {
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
      // The app bar + fallback tiles paint assets/logo.png; its
      // decode is real-async and otherwise races the golden capture
      // (audit browse safe: logo in the master, absent in the test
      // render). Precaching here makes it paint on the first frame.
      try {
        await precacheImage(const AssetImage('assets/logo.png'), ctx);
      } catch (e) {
        // ignore: avoid_print
        print('SHOTS: warm logo failed: $e');
      }
      for (final url in urls) {
        try {
          await precacheImage(ScrapedImageProvider(url), ctx);
          await precacheImage(ScrapedImageProvider(url, cacheWidth: 360), ctx);
        } catch (e) {
          // ignore: avoid_print
          print('SHOTS: warm failed for $url: $e');
        }
      }
    });
  }

  /// Warm the image cache for local [paths] (FileImage) BEFORE the
  /// screen pumps — same fake-zone stall as warmCovers: a stream
  /// created in the fake-async zone never completes its file read.
  Future<void> warmFiles(WidgetTester tester, List<String> paths) async {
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
      try {
        await precacheImage(const AssetImage('assets/logo.png'), ctx);
      } catch (e) {
        // ignore: avoid_print
        print('SHOTS: warm logo failed: $e');
      }
      for (final path in paths) {
        try {
          await precacheImage(FileImage(File(path)), ctx);
        } catch (e) {
          // ignore: avoid_print
          print('SHOTS: warm file failed for $path: $e');
        }
      }
    });
  }

  /// Settle async work so no timer is left pending at teardown.
  /// MainShell's IndexedStack builds ALL tabs eagerly, so the
  /// community/messages/notifications screens each start a backend
  /// request with a 40s timeout on mount; those timers only fire in
  /// fake time, so settle must pump well past 40s after the last
  /// request could have started. (The init-time 5s DNS probe timer
  /// from AppStore.checkConnectivity is cleared the same way.)
  /// The store is disposed BEFORE the final pump window: its 30s
  /// view-events flush timer would otherwise spawn a fresh 40s
  /// request timer on every flush (a timed-out flush keeps the
  /// batch for the next flush), and the last one would outlive
  /// settle. Disposing first stops new flushes, and the final
  /// pumps let the last in-flight request's 40s timer fire.
  Future<void> settle(WidgetTester tester, AppStore store) async {
    await tester.pump(const Duration(seconds: 60));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(seconds: 2));
    });
    await tester.pump(const Duration(seconds: 60));
    store.dispose();
    await tester.pump(const Duration(seconds: 60));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(seconds: 2));
    });
    await tester.pump(const Duration(seconds: 60));
  }

  void setPhone(WidgetTester tester) {
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Widget shell(AppStore store, Widget home) {
    return ChangeNotifierProvider<AppStore>.value(
      value: store,
      child: MaterialApp(
        theme: XcomixTheme.themeFor(false),
        home: home,
      ),
    );
  }

  final allCovers = _shotTitles.map((t) => t.$3).toList();

  testWidgets('landing shot: reader', (tester) async {
    setPhone(tester);
    final store = await readyStore();
    final manga = _onePieceLive.manga;
    final chapters = _onePieceLive.chapters;
    final ch1 = chapters.first;
    // Seed the first 5 pages as a COMPLETED download (same layout
    // DownloadManager persists), so the reader renders real pages
    // from local files instead of streaming tokenised katana URLs
    // that time out in this VM's test env (direct egress to
    // i1.mangakatana.com is blocked; only the proxy works).
    // ORDER: this test runs FIRST in the file. DownloadManager.init()
    // caches its first index read for the whole file run, so if any
    // earlier test mounted MainShell (LibraryScreen calls init() in
    // initState) the seeded index would never be re-read, the reader
    // would fall back to the network URLs, and the '3 / 5' poll below
    // would never match (the full chapter has ~50 pages, not 5).
    // Real file I/O must run inside runAsync.
    final chapterDirName = sha256.convert(utf8.encode(ch1.id)).toString();
    await tester.runAsync(() async {
      final chapterDir =
          Directory('${tmpDocs.path}/downloads/${manga.slug}/$chapterDirName');
      await chapterDir.create(recursive: true);
      var total = 0;
      for (var i = 0; i < _onePiecePageFiles.length; i++) {
        final bytes = _onePiecePageFiles[i];
        total += bytes.lengthInBytes;
        await File('${chapterDir.path}/page_00${i + 1}.jpg')
            .writeAsBytes(bytes);
      }
      final entry = DownloadedChapter(
        mangaId: manga.id,
        mangaTitle: manga.title,
        mangaSlug: manga.slug,
        coverUrl: manga.coverUrl,
        chapterId: ch1.id,
        chapterNumber: ch1.number,
        chapterTitle: ch1.title,
        bytes: total,
        downloadedAt: DateTime.now(),
        pageCount: _onePiecePageFiles.length,
        isAdult: false,
        mangaSource: 'katana',
        mangaSourceUrl: manga.sourceUrl,
      );
      final indexFile = File('${tmpDocs.path}/downloads/index.json');
      await indexFile.create(recursive: true);
      await indexFile.writeAsString(jsonEncode({
        'version': 1,
        'chapters': [entry.toJson()],
        'partial': [],
      }));
      await DownloadManager.instance.init();
    });
    // Warm the seeded page files into the image cache BEFORE the
    // reader pumps (a FileImage stream created in the fake zone
    // never completes its file read).
    await warmFiles(tester, DownloadManager.instance.localPagePaths(ch1.id));
    // Paged mode, opening at page 3 (index 2 — the Romance Dawn
    // colour spread; page 1 is a mostly-blank scan page). The reader
    // reads both from prefs/store before the first pump.
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('xcomix_reader_mode', 'paged');
    await store.savePosition(ch1.id, 2);
    await tester.pumpWidget(shell(store,
        ReaderScreen(manga: manga, chapter: ch1, allChapters: chapters)));
    var shown = false;
    for (var i = 0; i < 20; i++) {
      // _loadChapter only resolves in real time, so each iteration
      // gives it a real window as well as a fake pump.
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      await tester.pump(const Duration(milliseconds: 500));
      if (find.text('3 / 5').evaluate().isNotEmpty) {
        shown = true;
        break;
      }
    }
    expect(shown, isTrue, reason: 'reader must show "3 / 5"');
    // The page itself is a local FileImage: give its real-async
    // load + decode a real window, then paint it with fake pumps.
    // (Without the runAsync window the capture shows an empty
    // black page area.)
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(seconds: 2));
    });
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 300));
    }
    await expectLater(
      find.byType(ReaderScreen),
      matchesGoldenFile('goldens/landing/reader.png'),
    );
    // Cleanup: this test runs FIRST so DownloadManager.init() reads
    // the seeded index (see the file header note below). Remove the
    // prefs it leaves behind — reader mode, saved position,
    // continue-reading — so the later shots render exactly as their
    // goldens expect. The seeded DOWNLOAD stays: the library shot's
    // Downloads section shows its cover.
    await prefs.remove('xcomix_reader_mode');
    await prefs.remove('xcomix_continue_reading/positions');
    await prefs.remove('xcomix_continue_reading');
    await tester.pumpWidget(const SizedBox());
    await settle(tester, store);
  }, timeout: const Timeout(Duration(minutes: 4)));

  testWidgets('landing shot: home', (tester) async {
    setPhone(tester);
    final store = await readyStore();
    await warmCovers(tester, allCovers);
    await tester.pumpWidget(shell(store, const MainShell()));
    var shown = false;
    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(milliseconds: 300));
      if (find.text('Sakamoto Days').evaluate().isNotEmpty) {
        shown = true;
        break;
      }
    }
    expect(shown, isTrue, reason: 'home must show titles');
    // Let the staggered Entrance animations (up to 440ms delay +
    // 450ms fade) tick through several frames — a single big pump
    // leaves them at opacity 0 in the capture.
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 300));
    }
    await expectLater(
      find.byType(MainShell),
      matchesGoldenFile('goldens/landing/home.png'),
    );
    // Unmount before settle: MainShell's 30s timer + the home hero
    // timer are cancelled by dispose(); otherwise they stay pending
    // at teardown and fail the test.
    await tester.pumpWidget(const SizedBox());
    await settle(tester, store);
  }, timeout: const Timeout(Duration(minutes: 4)));

  testWidgets('landing shot: browse', (tester) async {
    setPhone(tester);
    final store = await readyStore();
    await warmCovers(tester, allCovers);
    await tester.pumpWidget(shell(store, const MainShell()));
    await tester.tap(find.descendant(
      of: find.byType(GlassNavBar),
      matching: find.text('Browse'),
    ));
    var shown = false;
    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(milliseconds: 300));
      if (find.text('Magic Emperor').evaluate().isNotEmpty) {
        shown = true;
        break;
      }
    }
    expect(shown, isTrue, reason: 'browse must show titles');
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 300));
    }
    await expectLater(
      find.byType(MainShell),
      matchesGoldenFile('goldens/landing/browse.png'),
    );
    await tester.pumpWidget(const SizedBox());
    await settle(tester, store);
  }, timeout: const Timeout(Duration(minutes: 4)));

  testWidgets('landing shot: detail', (tester) async {
    setPhone(tester);
    final store = await readyStore();
    await warmCovers(tester, [_berserkLive.manga.coverUrl]);
    await tester
        .pumpWidget(shell(store, DetailScreen(manga: _berserkLive.manga)));
    var shown = false;
    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(milliseconds: 300));
      if (find.text('Berserk of Gluttony').evaluate().isNotEmpty &&
          find.byKey(const Key('detail-action-row')).evaluate().isNotEmpty) {
        shown = true;
        break;
      }
    }
    expect(shown, isTrue, reason: 'detail must load');
    expect(find.text('Omvera'), findsNothing,
        reason: 'the real cover must load, not the fallback');
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 300));
    }
    await expectLater(
      find.byType(DetailScreen),
      matchesGoldenFile('goldens/landing/detail.png'),
    );
    await tester.pumpWidget(const SizedBox());
    await settle(tester, store);
  }, timeout: const Timeout(Duration(minutes: 4)));

  testWidgets('landing shot: library', (tester) async {
    setPhone(tester);
    final store = await readyStore();
    // Seed 4 guest bookmarks (local, no login) so the Library tab is
    // populated, not an empty state.
    for (final t in _shotTitles.take(4)) {
      await store.toggleGuestBookmark(makeManga(
        source: t.$1,
        sourceUrl: t.$4,
        title: t.$2,
        coverUrl: t.$3,
      ));
    }
    await warmCovers(tester, [
      ..._shotTitles.take(4).map((t) => t.$3),
      // The reader test seeds a One Piece download in the shared
      // tmp dir; the Library tab's Downloads section shows its
      // cover, so warm it too or its load times out in the test.
      _onePieceLive.manga.coverUrl,
    ]);
    await tester.pumpWidget(shell(store, const MainShell()));
    await tester.tap(find.descendant(
      of: find.byType(GlassNavBar),
      matching: find.text('Library'),
    ));
    var shown = false;
    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(milliseconds: 300));
      if (find.text('Sakamoto Days').evaluate().isNotEmpty) {
        shown = true;
        break;
      }
    }
    expect(shown, isTrue, reason: 'library must show bookmarks');
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 300));
    }
    await expectLater(
      find.byType(MainShell),
      matchesGoldenFile('goldens/landing/library.png'),
    );
    await tester.pumpWidget(const SizedBox());
    await settle(tester, store);
  }, timeout: const Timeout(Duration(minutes: 4)));
}
