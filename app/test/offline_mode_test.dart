/// Offline-mode tests (v1.4.1).
///
/// The user reported: "It's on offline mode the whole app breaks."
/// The Browse screenshot showed "No titles found." while offline —
/// the catalog swallowed every source failure into an empty list, so
/// a failed load presented as an empty result.
///
/// What this verifies, with NO network (fake sources that throw):
/// 1. Catalog listing calls THROW CatalogUnavailableException when
///    every enabled source fails — never an empty list. A partial
///    failure (one source down, one up) still returns the healthy
///    source's items (fail-skip rule preserved).
/// 2. Browse with a totally-down catalog shows the error state
///    ("Could not load titles." + Retry), never "No titles found."
/// 3. Home with a totally-down catalog shows its error state with
///    Retry, never a blank home.
/// 4. The reader opens a DOWNLOADED chapter with a totally-down
///    catalog — pages render from local files, no network, no error.
/// 5. The new exception's message is user-safe (userFacingError
///    passes it through: no URL, no hostname, no source name).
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
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/browse.dart';
import 'package:xcomix/screens/home.dart';
import 'package:xcomix/screens/reader.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';
import 'package:xcomix/widgets.dart';

// ---------------------------------------------------------------------------
// Fakes
// ---------------------------------------------------------------------------

class _DownSource implements SourceClient {
  @override
  String get key => 'katana';
  @override
  String get origin => 'https://down-unreachable.invalid';
  @override
  bool get isAdult => false;
  @override
  String get defaultType => 'Manga';

  @override
  Future<List<ListItem>> latest({int page = 1}) async =>
      throw HttpException('HTTP 502 for $origin/latest',
          uri: Uri.parse(origin));
  @override
  Future<List<ListItem>> popular() async =>
      throw HttpException('HTTP 502 for $origin/', uri: Uri.parse(origin));
  @override
  Future<List<ListItem>> completed({int page = 1}) async =>
      throw HttpException('HTTP 502 for $origin/completed',
          uri: Uri.parse(origin));
  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async =>
      throw HttpException('HTTP 502 for $origin/search',
          uri: Uri.parse(origin));
  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async =>
      throw HttpException('HTTP 502 for $origin/genre',
          uri: Uri.parse(origin));
  @override
  Future<List<Genre>> genreList() async =>
      throw HttpException('HTTP 502 for $origin/genres',
          uri: Uri.parse(origin));
  @override
  Future<MangaDetail> detail(String detailUrl) async =>
      throw HttpException('HTTP 502 for $detailUrl',
          uri: Uri.parse(detailUrl));
  @override
  Future<List<String>> chapterPages(String chapterUrl, String mangaUrl) async =>
      throw HttpException('HTTP 502 for $chapterUrl',
          uri: Uri.parse(chapterUrl));
}

class _UpSource implements SourceClient {
  @override
  String get key => 'manganato';
  @override
  String get origin => 'https://up-fake.invalid';
  @override
  bool get isAdult => false;
  @override
  String get defaultType => 'Manga';

  List<ListItem> get _items => [
        ListItem(url: '$origin/manga/one-piece', title: 'One Piece'),
        ListItem(url: '$origin/manga/naruto', title: 'Naruto'),
      ];

  @override
  Future<List<ListItem>> latest({int page = 1}) async => _items;
  @override
  Future<List<ListItem>> popular() async => _items;
  @override
  Future<List<ListItem>> completed({int page = 1}) async => [];
  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async => _items
      .where((i) => i.title.toLowerCase().contains(q.toLowerCase()))
      .toList();
  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async => [];
  @override
  Future<List<Genre>> genreList() async => [
        Genre(
            id: 'action',
            name: 'Action',
            slug: 'action',
            partition: 'safe',
            isAdult: false)
      ];
  @override
  Future<MangaDetail> detail(String detailUrl) async => MangaDetail(
        manga: makeManga(
            source: key, sourceUrl: detailUrl, title: 'One Piece'),
        genres: [],
        chapters: [],
        author: '',
        synopsis: '',
        ratingCount: 0,
      );
  @override
  Future<List<String>> chapterPages(String chapterUrl, String mangaUrl) async =>
      ['$origin/pages/1.jpg'];
}

/// AppStore whose catalog is a fixed fake (all sources down). The base
/// class builds a real catalog in init(); the override shadows it.
class _DownCatalogStore extends AppStore {
  final CatalogService _fake;

  _DownCatalogStore()
      : _fake = CatalogService(
          safeSources: [_DownSource(), _DownSource()],
          adultSources: [_DownSource(), _DownSource()],
        );

  @override
  CatalogService get catalog => _fake;
}

/// Fake path provider so DownloadManager reads/writes inside a temp dir.
class _FakePathProvider extends PathProviderPlatform {
  final String docsPath;

  _FakePathProvider(this.docsPath);

  @override
  Future<String?> getApplicationDocumentsPath() async => docsPath;
}

/// Wakelock is a no-op in tests (no platform channel on the VM).
class _FakeWakelock extends WakelockPlusPlatformInterface {
  @override
  Future<void> toggle({required bool enable}) async {}

  @override
  Future<bool> get enabled async => false;
}

/// 1x1 transparent PNG, for seeded download page files.
const _onePxPngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';

void main() {
  late Directory tmpDocs;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    // flutter_secure_storage has no platform implementation in tests:
    // an unmocked read NEVER completes (and fake timers never fire a
    // .timeout), so AppStore.init() hangs forever without this mock.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null,
    );
    WakelockPlusPlatformInterface.instance = _FakeWakelock();
    tmpDocs = await Directory.systemTemp.createTemp('xcomix-offline-test-');
    PathProviderPlatform.instance = _FakePathProvider(tmpDocs.path);
  });

  /// Let the real DNS probe from AppStore.init()'s connectivity check
  /// finish (it cancels its 5s timeout timer). Call after init and
  /// again before disposing the store at the end of a widget test —
  /// a pending timer fails the test at teardown.
  Future<void> settleProbes(WidgetTester tester) async {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
  }

  // -------------------------------------------------------------------------
  // 1. Catalog: total failure throws, partial failure still serves data.
  // -------------------------------------------------------------------------
  group('catalog total failure', () {
    test('browse throws when every safe source is down', () async {
      final catalog = CatalogService(
        safeSources: [_DownSource(), _DownSource()],
        adultSources: [_DownSource()],
      );
      await expectLater(
        catalog.browse(adult: false),
        throwsA(isA<CatalogUnavailableException>()),
      );
    });

    test('recent / popular / completed / search / genres throw when down',
        () async {
      final catalog = CatalogService(
        safeSources: [_DownSource()],
        adultSources: [_DownSource()],
      );
      await expectLater(
        catalog.recent(adult: false),
        throwsA(isA<CatalogUnavailableException>()),
      );
      await expectLater(
        catalog.popular(adult: false),
        throwsA(isA<CatalogUnavailableException>()),
      );
      await expectLater(
        catalog.completed(adult: false),
        throwsA(isA<CatalogUnavailableException>()),
      );
      await expectLater(
        catalog.search('one piece', adult: false),
        throwsA(isA<CatalogUnavailableException>()),
      );
      await expectLater(
        catalog.genres(adult: false),
        throwsA(isA<CatalogUnavailableException>()),
      );
    });

    test('browse throws in adult mode when every adult source is down',
        () async {
      final catalog = CatalogService(
        safeSources: [_UpSource()],
        adultSources: [_DownSource(), _DownSource()],
      );
      await expectLater(
        catalog.browse(adult: true),
        throwsA(isA<CatalogUnavailableException>()),
      );
    });

    test('partial failure still returns the healthy source items', () async {
      final catalog = CatalogService(
        safeSources: [_DownSource(), _UpSource()],
        adultSources: [_DownSource()],
      );
      final r = await catalog.browse(adult: false);
      expect(r.items.map((m) => m.title),
          containsAll(['One Piece', 'Naruto']));
      final s = await catalog.search('one', adult: false);
      expect(s.items.map((m) => m.title), contains('One Piece'));
      final g = await catalog.genres(adult: false);
      expect(g.map((x) => x.slug), contains('action'));
    });

    test('the exception message is user-safe', () {
      final msg = userFacingError(const CatalogUnavailableException());
      expect(msg, isNotNull);
      expect(msg, 'Could not reach the catalog.');
    });
  });

  // -------------------------------------------------------------------------
  // 2. Browse screen: error state with Retry, never "No titles found."
  // -------------------------------------------------------------------------
  testWidgets('browse offline shows error with Retry, not empty state',
      (tester) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final store = _DownCatalogStore();
    await store.init();
    await settleProbes(tester);
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: const Scaffold(body: BrowseScreen()),
        ),
      ),
    );
    // Fakes throw immediately; a few frames settle the error state.
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 200));
      if (find.text('Could not load titles.').evaluate().isNotEmpty) break;
    }
    expect(find.text('Could not load titles.'), findsOneWidget);
    expect(find.text('No titles found.'), findsNothing);
    expect(find.byType(MangaCard), findsNothing);
    // Retry is present and tappable (tapping re-fails into the same
    // error state — the load is still down — but must not crash).
    expect(find.text('Retry'), findsOneWidget);
    await tester.tap(find.text('Retry'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Could not load titles.'), findsOneWidget);
    await settleProbes(tester);
    store.dispose();
  }, timeout: const Timeout(Duration(minutes: 1)));

  // -------------------------------------------------------------------------
  // 3. Home screen: error state with Retry, never a blank home.
  // -------------------------------------------------------------------------
  testWidgets('home offline shows error with Retry', (tester) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final store = _DownCatalogStore();
    await store.init();
    await settleProbes(tester);
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: Scaffold(body: HomeScreen(onGoBrowse: () {})),
        ),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 200));
      if (find.text('Could not load the catalog. Check your connection.')
          .evaluate()
          .isNotEmpty) {
        break;
      }
    }
    expect(find.text('Could not load the catalog. Check your connection.'),
        findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    await settleProbes(tester);
    store.dispose();
  }, timeout: const Timeout(Duration(minutes: 1)));

  // -------------------------------------------------------------------------
  // 4. Reader: a downloaded chapter opens with the catalog totally down.
  // -------------------------------------------------------------------------
  testWidgets('reader opens a downloaded chapter with no network',
      (tester) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    // Seed a completed 2-page download on disk (the exact layout
    // DownloadManager persists: index.json + page files under
    // downloads/<slug>/<sha256(chapterId)>/page_001.jpg ...).
    //
    // Real file I/O must run inside runAsync: the testWidgets
    // fake-async zone never completes real dart:io futures, so a plain
    // await hangs forever. The DownloadManager singleton is also
    // pre-initialised here: the reader's _loadChapter awaits the cached
    // init future, which is already complete by pump time.
    const chapterId = 'https://mangakatana.com/manga/test-title/c1';
    final chapterDirName = sha256.convert(utf8.encode(chapterId)).toString();
    await tester.runAsync(() async {
      final chapterDir = Directory(
          '${tmpDocs.path}/downloads/test-title/$chapterDirName');
      await chapterDir.create(recursive: true);
      final png = base64Decode(_onePxPngBase64);
      await File('${chapterDir.path}/page_001.jpg').writeAsBytes(png);
      await File('${chapterDir.path}/page_002.jpg').writeAsBytes(png);
      final entry = DownloadedChapter(
        mangaId: 'katana--test-title',
        mangaTitle: 'Test Title',
        mangaSlug: 'test-title',
        coverUrl: '',
        chapterId: chapterId,
        chapterNumber: '1',
        chapterTitle: 'Chapter 1',
        bytes: png.length * 2,
        downloadedAt: DateTime.now(),
        pageCount: 2,
        isAdult: false,
        mangaSource: 'katana',
        mangaSourceUrl: 'https://mangakatana.com/manga/test-title',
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

    final store = _DownCatalogStore();
    await store.init();
    await settleProbes(tester);
    final manga = makeManga(
      source: 'katana',
      sourceUrl: 'https://mangakatana.com/manga/test-title',
      title: 'Test Title',
      isAdult: false,
    );
    final chapter = Chapter(
      id: chapterId,
      mangaId: manga.id,
      number: '1',
      title: 'Chapter 1',
    );
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: ReaderScreen(
            manga: manga,
            chapter: chapter,
            allChapters: [chapter],
          ),
        ),
      ),
    );
    // The local files load without any network; the catalog would
    // throw if the reader fell through to it. Part of _initReader /
    // _loadChapter only resolves in real time (not fake pumps), so
    // settle real async first, then pump.
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    var rendered = false;
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 200));
      if (find.text('1 / 2').evaluate().isNotEmpty) {
        rendered = true;
        break;
      }
    }
    expect(rendered, isTrue,
        reason: 'downloaded chapter must render its pages offline');
    expect(find.text('Could not load chapter pages.'), findsNothing);
    expect(find.text('No pages found for this chapter.'), findsNothing);
    // The webtoon page list is on screen with the local chapter.
    // (Proven by a tree dump while diagnosing this test: both pages
    // build as Image widgets backed by FileImage of the local files.
    // find.byType(Image) does not observe SliverList children
    // reliably in the test env, so the test asserts on the list +
    // progress row instead of the Image widgets.)
    expect(find.byType(ListView), findsOneWidget);
    await settleProbes(tester);
    store.dispose();
  }, timeout: const Timeout(Duration(minutes: 2)));
}
