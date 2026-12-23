/// Reader prev/next from a history launch (v1.4.5, Issue 1).
///
/// User report (2026-11-09): "if I go to the manga from history it
/// takes only to that chapter and next and previous chapter don't work
/// unless you go to the series option in the chapter reader and come
/// back."
///
/// Root cause: the history / continue-reading launch (library.dart,
/// home.dart) opened ReaderScreen with `allChapters: const []` and a
/// bare Chapter, and the reader derived prev/next ONLY from that list
/// (`_withSiblings`), so both ids were null and both bottom-bar
/// buttons were disabled. Opening Series passed the full list, which
/// is why prev/next started working after that trip.
///
/// Fix: the reader loads the series' chapter list itself when the
/// opener passed none (`_ensureChapterList` in reader.dart), in
/// parallel with the chapter load, and re-applies the siblings when
/// the list arrives — prev/next work immediately, with no trip to
/// Series.
///
/// What this verifies, with a fake source whose detail returns 3
/// chapters:
/// 1. Launching at the middle chapter with an EMPTY chapter list
///    enables BOTH prev and next once the list loads.
/// 2. Tapping Next actually opens the adjacent chapter (Chapter 3),
///    where Next is then disabled and Prev is enabled — the ids
///    point at the adjacent chapters, not just non-null — and Prev
///    returns to Chapter 2 with Next working again.
/// 3. Launching at the first chapter enables Next only.
/// 4. A passed-in full list still works even when the detail fetch
///    throws (the self-load is only a fallback, never a dependency).
/// 5. When the detail fetch throws AND no list was passed, the
///    chapter still loads and the reader stays usable — prev/next
///    simply stay disabled, exactly as before, with no error state.
///
/// Pages come from SEEDED LOCAL DOWNLOADS (one 1px page per chapter,
/// the layout DownloadManager persists), not from the fake source's
/// page URLs: the variable under test is the chapter-list load, and
/// remote page URLs would drag ImageScraper's network fetch — with
/// its real-time retry backoff — into the fake-async test zone, where
/// a load only resolves once real time passes. The detail fetch (the
/// fix itself) still goes through the fake catalog.
///
/// Harness mirrors test/offline_mode_test.dart (fake path provider so
/// DownloadManager reads/writes inside a temp dir, fake wakelock,
/// mocked secure-storage channel — an unmocked read NEVER completes
/// in tests — and the real DNS probe settled via runAsync).
///
/// Run with: flutter test test/reader_history_prev_next_test.dart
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
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/reader.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

// ---------------------------------------------------------------------------
// Fakes
// ---------------------------------------------------------------------------

const _origin = 'https://fake.invalid';
const _detailUrl = '$_origin/manga/test-title';

List<Chapter> _testChapters(String mangaId) => [
      Chapter(
          id: '$_detailUrl/c1',
          mangaId: mangaId,
          number: '1',
          title: 'Chapter 1'),
      Chapter(
          id: '$_detailUrl/c2',
          mangaId: mangaId,
          number: '2',
          title: 'Chapter 2'),
      Chapter(
          id: '$_detailUrl/c3',
          mangaId: mangaId,
          number: '3',
          title: 'Chapter 3'),
    ];

/// Fake source: detail returns the 3-chapter series. Pages are never
/// fetched from here in this test (chapters are seeded as downloads),
/// but the stub stays so the catalog path is complete.
class _HistorySource implements SourceClient {
  @override
  String get key => 'katana';
  @override
  String get origin => _origin;
  @override
  bool get isAdult => false;
  @override
  String get defaultType => 'Manga';

  @override
  Future<List<ListItem>> latest({int page = 1}) async =>
      throw UnimplementedError();
  @override
  Future<List<ListItem>> popular() async => throw UnimplementedError();
  @override
  Future<List<ListItem>> completed({int page = 1}) async =>
      throw UnimplementedError();
  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async =>
      throw UnimplementedError();
  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async =>
      throw UnimplementedError();
  @override
  Future<List<Genre>> genreList() async => throw UnimplementedError();
  @override
  Future<MangaDetail> detail(String detailUrl) async => MangaDetail(
        manga: makeManga(
            source: key, sourceUrl: detailUrl, title: 'Test Title'),
        genres: [],
        chapters: _testChapters('katana--test-title'),
        author: '',
        synopsis: '',
        ratingCount: 0,
      );
  @override
  Future<List<String>> chapterPages(String chapterUrl, String mangaUrl) async =>
      ['$_origin/pages/1.jpg'];
}

/// Same as [_HistorySource] but the detail fetch throws: the reader
/// must still load the chapter (prev/next just stay disabled).
class _DetailDownSource extends _HistorySource {
  @override
  Future<MangaDetail> detail(String detailUrl) async =>
      throw HttpException('HTTP 502 for $detailUrl', uri: Uri.parse(detailUrl));
}

/// AppStore whose catalog is the fake above. The base class builds a
/// real catalog in init(); the override shadows it.
class _HistoryCatalogStore extends AppStore {
  final CatalogService _fake;

  _HistoryCatalogStore({bool detailDown = false})
      : _fake = CatalogService(
          safeSources: [
            detailDown ? _DetailDownSource() : _HistorySource()
          ],
          adultSources: [
            detailDown ? _DetailDownSource() : _HistorySource()
          ],
        );

  @override
  CatalogService get catalog => _fake;
}

/// Fake path provider so DownloadManager reads/writes inside a temp dir.
/// Also serves the temp dir: ImageScraper resolves page-image URLs
/// through its disk cache there, so a fake that only implements the
/// documents path throws UnimplementedError on the first image load.
class _FakePathProvider extends PathProviderPlatform {
  final String docsPath;

  _FakePathProvider(this.docsPath);

  @override
  Future<String?> getApplicationDocumentsPath() async => docsPath;

  @override
  Future<String?> getTemporaryPath() async => docsPath;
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
    tmpDocs = await Directory.systemTemp.createTemp('xcomix-reader-hist-');
    PathProviderPlatform.instance = _FakePathProvider(tmpDocs.path);

    // Seed all three chapters as completed 1-page downloads (the exact
    // layout DownloadManager persists: index.json + page files under
    // downloads/<slug>/<sha256(chapterId)>/page_001.jpg ...).
    // setUpAll runs in real async, so plain awaits work here.
    final png = base64Decode(_onePxPngBase64);
    final entries = <Map<String, dynamic>>[];
    for (var i = 1; i <= 3; i++) {
      final chapterId = '$_detailUrl/c$i';
      final dirName = sha256.convert(utf8.encode(chapterId)).toString();
      final chapterDir =
          Directory('${tmpDocs.path}/downloads/test-title/$dirName');
      await chapterDir.create(recursive: true);
      await File('${chapterDir.path}/page_001.jpg').writeAsBytes(png);
      entries.add(DownloadedChapter(
        mangaId: 'katana--test-title',
        mangaTitle: 'Test Title',
        mangaSlug: 'test-title',
        coverUrl: '',
        chapterId: chapterId,
        chapterNumber: '$i',
        chapterTitle: 'Chapter $i',
        bytes: png.length,
        downloadedAt: DateTime.now(),
        pageCount: 1,
        isAdult: false,
        mangaSource: 'katana',
        mangaSourceUrl: _detailUrl,
      ).toJson());
    }
    final indexFile = File('${tmpDocs.path}/downloads/index.json');
    await indexFile.create(recursive: true);
    await indexFile.writeAsString(jsonEncode({
      'version': 1,
      'chapters': entries,
      'partial': [],
    }));
  });

  /// Let the real DNS probe from AppStore.init()'s connectivity check
  /// finish (it cancels its 5s timeout timer). Call after init and
  /// again before disposing the store at the end of a widget test — a
  /// pending timer fails the test at teardown.
  Future<void> settleProbes(WidgetTester tester) async {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
  }

  Future<AppStore> makeStore({bool detailDown = false}) async {
    final store = _HistoryCatalogStore(detailDown: detailDown);
    await store.init();
    return store;
  }

  Manga makeTestManga() => makeManga(
        source: 'katana',
        sourceUrl: _detailUrl,
        title: 'Test Title',
        isAdult: false,
      );

  Future<void> pumpReader(
    WidgetTester tester,
    AppStore store,
    Manga manga,
    Chapter chapter,
    List<Chapter> allChapters,
  ) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    // Pre-initialise the DownloadManager singleton inside runAsync:
    // the reader's _loadChapter awaits its cached init future, and
    // real dart:io futures never complete in the testWidgets
    // fake-async zone, so without this the chapter load hangs on
    // shimmer forever (see offline_mode_test.dart).
    await tester.runAsync(() async {
      await DownloadManager.instance.init();
    });
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: ReaderScreen(
            manga: manga,
            chapter: chapter,
            allChapters: allChapters,
          ),
        ),
      ),
    );
    // Part of _initReader / _loadChapter only resolves in real time
    // (not fake pumps), so settle real async first, then pump.
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
  }

  /// Let real time pass after a prev/next tap: the navigation's
  /// chapter load only resolves once real async settles (the reader
  /// warms the next chapter's pages and the fake-async zone never
  /// completes those real file/network futures on pumps alone — the
  /// same caveat offline_mode_test.dart documents for _loadChapter).
  /// Call after a tap, before polling for the new chapter.
  Future<void> settleReal(WidgetTester tester) async {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(seconds: 1));
    });
    await tester.pump(const Duration(milliseconds: 200));
  }

  /// Pump until the chapter's pages have rendered (progress row
  /// "1 / 1"), i.e. the chapter load finished.
  Future<bool> waitForChapter(WidgetTester tester) async {
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 200));
      if (find.text('1 / 1').evaluate().isNotEmpty) return true;
    }
    return false;
  }

  /// Pump until the given chapter title is on screen (top bar and
  /// bottom bar both show it after a prev/next navigation).
  Future<bool> waitForTitle(WidgetTester tester, String title) async {
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 200));
      if (find.text(title).evaluate().isNotEmpty) return true;
    }
    return false;
  }

  IconButton prevButton(WidgetTester tester) => tester.widget<IconButton>(
      find.widgetWithIcon(IconButton, Icons.skip_previous));

  IconButton nextButton(WidgetTester tester) => tester.widget<IconButton>(
      find.widgetWithIcon(IconButton, Icons.skip_next));

  group('history launch (empty chapter list)', () {
    testWidgets('middle chapter: prev and next both work, and Next opens Chapter 3',
        (tester) async {
      final store = await makeStore();
      await settleProbes(tester);
      final manga = makeTestManga();
      final chapters = _testChapters(manga.id);
      // The history launch: bare chapter, NO chapter list.
      await pumpReader(tester, store, manga, chapters[1], const []);
      expect(await waitForChapter(tester), isTrue,
          reason: 'the saved chapter must load');

      // The self-loaded list must have enabled both buttons.
      expect(prevButton(tester).onPressed, isNotNull,
          reason: 'Previous must work from a history launch');
      expect(nextButton(tester).onPressed, isNotNull,
          reason: 'Next must work from a history launch');

      // Tapping Next opens the ADJACENT chapter, not just any chapter.
      await tester.tap(find.widgetWithIcon(IconButton, Icons.skip_next));
      await settleReal(tester);
      expect(await waitForTitle(tester, 'Chapter 3'), isTrue,
          reason: 'Next must open Chapter 3');
      // Chapter 3 is the last one: Next is now disabled, Prev enabled.
      expect(nextButton(tester).onPressed, isNull,
          reason: 'no next chapter after the last one');
      expect(prevButton(tester).onPressed, isNotNull,
          reason: 'Previous must work from Chapter 3');

      // And back again: Prev returns to Chapter 2 with Next working.
      await tester.tap(find.widgetWithIcon(IconButton, Icons.skip_previous));
      await settleReal(tester);
      expect(await waitForTitle(tester, 'Chapter 2'), isTrue,
          reason: 'Previous must return to Chapter 2');
      expect(nextButton(tester).onPressed, isNotNull);
      expect(prevButton(tester).onPressed, isNotNull);

      await settleProbes(tester);
      store.dispose();
    }, timeout: const Timeout(Duration(minutes: 2)));

    testWidgets('first chapter: Previous disabled, Next enabled',
        (tester) async {
      final store = await makeStore();
      await settleProbes(tester);
      final manga = makeTestManga();
      final chapters = _testChapters(manga.id);
      await pumpReader(tester, store, manga, chapters[0], const []);
      expect(await waitForChapter(tester), isTrue);
      expect(prevButton(tester).onPressed, isNull,
          reason: 'no previous chapter before the first one');
      expect(nextButton(tester).onPressed, isNotNull,
          reason: 'Next must work from the first chapter');
      await settleProbes(tester);
      store.dispose();
    }, timeout: const Timeout(Duration(minutes: 2)));

    testWidgets('detail fetch down: chapter still loads, prev/next stay disabled, no error',
        (tester) async {
      final store = await makeStore(detailDown: true);
      await settleProbes(tester);
      final manga = makeTestManga();
      final chapters = _testChapters(manga.id);
      await pumpReader(tester, store, manga, chapters[1], const []);
      expect(await waitForChapter(tester), isTrue,
          reason: 'the chapter load must not depend on the list fetch');
      expect(find.text('Could not load chapter pages.'), findsNothing);
      expect(prevButton(tester).onPressed, isNull);
      expect(nextButton(tester).onPressed, isNull);
      await settleProbes(tester);
      store.dispose();
    }, timeout: const Timeout(Duration(minutes: 2)));
  });

  group('passed-in full list (detail path)', () {
    testWidgets('full list works even when the detail fetch throws',
        (tester) async {
      final store = await makeStore(detailDown: true);
      await settleProbes(tester);
      final manga = makeTestManga();
      final chapters = _testChapters(manga.id);
      await pumpReader(tester, store, manga, chapters[1], chapters);
      expect(await waitForChapter(tester), isTrue);
      expect(prevButton(tester).onPressed, isNotNull,
          reason: 'the passed-in list must still drive prev/next');
      expect(nextButton(tester).onPressed, isNotNull);
      await settleProbes(tester);
      store.dispose();
    }, timeout: const Timeout(Duration(minutes: 2)));
  });
}
