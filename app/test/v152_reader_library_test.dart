// Fix Agent C — XCOMIX v1.5.2 Reader / Library / Downloads audit tests.
//
// WHAT THIS COVERS (each test FAILS on the old tree, PASSES on the new
// tree — verified by reverting each fix and re-running; see the
// coordinator report for the revert log):
//   A. The unresolved 115-page chapter (open since v1.4.3): Kekkai
//      Sensen - Back 2 Back ch.1 ("Chapter 1: Lights, Camera,
//      Action!" — the chapter's title on the page, confirmed in the
//      v143 MangaTown fixture) showed p1/115, but every source
//      returns 83-85 pages. A1 pins the true counts from the v143
//      fixtures (Katana 83, Manganato 85 — also re-verified LIVE
//      2026-11-11: Katana thzq 83, Manganato container 85,
//      MangaTown page-select to 85). A2 reproduces the inflation:
//      when the reader-container regex misses, ManganatoSource
//      returns EVERY <img> on the whole chapter page as a "page"
//      (101 for the fixture: 85 real + logo, loading gif, the
//      chapter URL itself via '#', 11 sidebar thumbnails, avatar) —
//      the waitst-era page evidently carried 115 <img> tags. The
//      reader itself never inflates: catalog.pages returns exactly
//      what the source returns, and no reader path appends pages.
//      THE FIX LIVES IN lib/sources/manganato.dart (READ-ONLY for
//      Agent C): route a container miss through the existing
//      manganatoFallbackPages() instead of returning the unscoped
//      whole-page list. A2 FAILS until the coordinator applies that
//      fix (exact diff in the coordinator report). A3 proves the
//      proposed routing recovers exactly 85 from the same
//      container-miss HTML, using only the already-tested pure
//      helpers — so the fix is verified before it lands.
//   B. Reader mode switch loses the reading position: webtoon ->
//      paged restarted at page 1, paged -> webtoon restarted at the
//      top (reader.dart _setMode; _lastPageIndex was never set from
//      the webtoon estimate, and the webtoon scroll was never
//      restored from the paged index).
//   C. Downloads tab: (C1) the shimmer is a HARNESS artifact — the
//      manager's init() only completes in the real async zone, so a
//      widget test that never leaves fake-async sees shimmer
//      forever; with runAsync init the list renders. (C2, own file
//      test/v152_downloads_shimmer_test.dart) the tab still had NO
//      bound on that shimmer: a stalled index read stranded it
//      forever with no Retry — now bounded at 10 s.
//      (C3) "Delete all" was dead (disabled) when only active /
//      paused downloads existed and nothing was completed yet.
//   D. Library: (D1) the v1.4.9 no-flash fix — a primed server cache
//      shows real counts on the first frame, never 0/0/0 + shimmer.
//      (D2) removing a bookmark while the DELETE fails (offline /
//      server down) threw an unhandled async error and left the user
//      with no feedback — now caught with a plain message and the
//      item stays. (D3) status-filter chips carry per-status counts
//      and actually filter.
//
// Run with: flutter test test/v152_reader_library_test.dart
// (and flutter test test/v152_downloads_shimmer_test.dart for C2).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus_platform_interface/wakelock_plus_platform_interface.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/downloads.dart';
import 'package:xcomix/fx.dart';
import 'package:xcomix/html.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/downloads.dart';
import 'package:xcomix/screens/library.dart';
import 'package:xcomix/screens/reader.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/sources/katana.dart';
import 'package:xcomix/sources/manganato.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';
import 'package:xcomix/widgets.dart';

import 'audit_part2_harness.dart';

// ---------------------------------------------------------------------------
// Fakes
// ---------------------------------------------------------------------------

class _FakePathProvider extends PathProviderPlatform {
  final String docsPath;
  _FakePathProvider(this.docsPath);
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

/// Fake package:http client serving canned bodies by URL (for the
/// source-level tests in section A).
class _FakeSourceHttpClient extends http.BaseClient {
  final Map<String, String> bodies;
  _FakeSourceHttpClient(this.bodies);
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final body = bodies[request.url.toString()];
    if (body == null) {
      return http.StreamedResponse(const Stream.empty(), 404);
    }
    final bytes = utf8.encode(body);
    return http.StreamedResponse(
      Stream.value(bytes),
      200,
      contentLength: bytes.length,
      headers: {'content-type': 'text/html; charset=utf-8'},
    );
  }
}

/// A source whose chapterPages returns [n] fake page URLs.
class _PagesSource implements SourceClient {
  final int n;
  _PagesSource(this.n);
  @override
  String get key => 'katana';
  @override
  String get origin => 'https://pages-unreachable.invalid';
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
      [];
  @override
  Future<List<Genre>> genreList() async => throw UnimplementedError();
  @override
  Future<MangaDetail> detail(String detailUrl) async =>
      throw UnimplementedError();
  @override
  Future<List<String>> chapterPages(String chapterUrl, String mangaUrl) async =>
      [for (var i = 0; i < n; i++) 'https://example.invalid/p$i.jpg'];
}

/// AppStore whose catalog is the given fake sources.
class _FakeCatalogStore extends AppStore {
  final CatalogService _fake;
  _FakeCatalogStore(List<SourceClient> sources)
      : _fake = CatalogService(safeSources: sources, adultSources: sources);
  @override
  CatalogService get catalog => _fake;
}

/// Signed-in store for the Library tests: server lists are the given
/// entries (so a background refresh returns the same lists the cache
/// was primed with, never clobbering them).
class _LibStore extends AppStore {
  final List<LibraryEntry> lib;
  final List<HistoryEntry> hist;
  _LibStore({required this.lib, required this.hist});
  @override
  bool get loggedIn => true;
  @override
  Map<String, dynamic>? get user =>
      {'username': 'rifat', 'email': 'rifat@example.com'};
  @override
  Future<List<LibraryEntry>> serverLibrary() async => List.of(lib);
  @override
  Future<List<HistoryEntry>> serverHistory() async => List.of(hist);
  @override
  void noteLoadFailed() {}
}

void main() {
  late Directory tmpDocs;
  late String katanaHtml;
  late String manganatoHtml;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null,
    );
    WakelockPlusPlatformInterface.instance = _FakeWakelock();
    tmpDocs = await Directory.systemTemp.createTemp('xcomix-v152-test-');
    PathProviderPlatform.instance = _FakePathProvider(tmpDocs.path);
    katanaHtml = await File('v143-evidence/kekkai-c1.html').readAsString();
    manganatoHtml =
        await File('v143-evidence/manganato-kekkai-ch1.html').readAsString();

    // Seed ONE paused partial download (2/10 pages) and NO completed
    // chapters: the Downloads tab then has an active download but an
    // empty completed list — the exact state C3's dead button needs.
    final index = File('${tmpDocs.path}/downloads/index.json');
    await index.create(recursive: true);
    await index.writeAsString(jsonEncode({
      'version': 1,
      'chapters': [],
      'partial': [
        {
          'manga_id': 'katana--partial-title',
          'manga_title': 'Partial Title',
          'manga_slug': 'partial-title',
          'cover_url': '',
          'chapter_id': 'https://fake.invalid/manga/partial-title/c1',
          'chapter_number': '1',
          'chapter_title': 'Chapter 1',
          'downloaded_pages': 2,
          'total_pages': 10,
          'bytes': 2048,
          'manga': {},
          'is_adult': false,
          'manga_source': 'katana',
          'manga_source_url':
              'https://fake.invalid/manga/partial-title',
        },
      ],
    }));
  });

  tearDown(() {
    testSourceHttpClient = null;
  });

  void setPhoneSize(WidgetTester tester) {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Future<void> settleProbes(WidgetTester tester) async {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
  }

  Manga testManga() => makeManga(
        source: 'katana',
        sourceUrl: 'https://mangakatana.com/manga/test-title',
        title: 'Test Title',
        isAdult: false,
      );

  /// Pump the real ReaderScreen for [chapter]. Unique chapter ids per
  /// test: ReaderScreen's in-memory _pagesCache is keyed by chapter
  /// id, so a reused id would serve an earlier test's pages.
  Future<void> pumpReader(
    WidgetTester tester,
    AppStore store,
    Manga manga,
    Chapter chapter,
  ) async {
    await tester.runAsync(() async {
      await DownloadManager.instance.init();
    });
    await store.init();
    await settleProbes(tester);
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
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    await tester.pump(const Duration(milliseconds: 200));
  }

  /// The reader's bottom-bar progress text ("3 / 10").
  String? progressText(WidgetTester tester) {
    final found = find
        .byWidgetPredicate((w) =>
            w is Text &&
            w.data != null &&
            RegExp(r'^\d+ / \d+$').hasMatch(w.data!))
        .evaluate();
    if (found.isEmpty) return null;
    return (found.first.widget as Text).data;
  }

  /// Start a reader test in webtoon mode: a previous test may have
  /// persisted 'paged' in the shared mocked SharedPreferences (a
  /// mode switch writes it), so the next reader can open paged.
  Future<void> ensureWebtoon(WidgetTester tester) async {
    if (find.byIcon(Icons.view_agenda).evaluate().isNotEmpty) {
      await tester.tap(find.byIcon(Icons.view_agenda));
      await tester.pump(const Duration(milliseconds: 500));
    }
  }

  // =========================================================================
  // A. The 115-page chapter
  // =========================================================================

  test('A1: Kekkai ch.1 really is 83 (Katana) / 85 (Manganato) pages',
      () async {
    testSourceHttpClient = _FakeSourceHttpClient({
      'https://mangakatana.com/manga/kekkai-sensen-back-2-back.19234/c1':
          katanaHtml,
      'https://www.manganato.gg/manga/kekkai-sensen-back-2-back/chapter-1':
          manganatoHtml,
    });
    final katana = await KatanaSource().chapterPages(
      'https://mangakatana.com/manga/kekkai-sensen-back-2-back.19234/c1',
      'https://mangakatana.com/manga/kekkai-sensen-back-2-back.19234',
    );
    final manganato = await ManganatoSource().chapterPages(
      'https://www.manganato.gg/manga/kekkai-sensen-back-2-back/chapter-1',
      'https://www.manganato.gg/manga/kekkai-sensen-back-2-back',
    );
    expect(katana.length, 83,
        reason: 'Katana thzq array holds 83 image URLs for this chapter');
    expect(manganato.length, 85,
        reason: 'Manganato reader container holds 85 images (0..84)');
    expect(katana.toSet().length, 83, reason: 'no duplicate Katana pages');
    expect(manganato.toSet().length, 85,
        reason: 'no duplicate Manganato pages');
  });

  test(
      'A2 (PENDING coordinator fix in lib/sources/manganato.dart): '
      'a chapter page whose reader container the regex misses must '
      'still return only the chapter pages, not every image on the '
      'page', () async {
    // A layout variant (e.g. the waitst-era page): the container
    // class is renamed so the container regex finds nothing.
    final stripped = manganatoHtml.replaceAll(
      'container-chapter-reader',
      'container-chapter-reader-x',
    );
    testSourceHttpClient = _FakeSourceHttpClient({
      'https://www.manganato.gg/manga/kekkai-sensen-back-2-back/chapter-1':
          stripped,
    });
    final pages = await ManganatoSource().chapterPages(
      'https://www.manganato.gg/manga/kekkai-sensen-back-2-back/chapter-1',
      'https://www.manganato.gg/manga/kekkai-sensen-back-2-back',
    );
    expect(pages.length, 85,
        reason: 'the chapter has 85 pages; the old code returned 101 '
            '(85 real + logo, loading gif, the chapter URL itself via '
            '"#", 11 sidebar thumbnails, avatar) — the same whole-page '
            'dump that produced the reported p1/115 on the waitst-era '
            'page, which evidently carried 115 <img> tags');
    expect(
      pages.every((u) =>
          u.contains('/kekkai-sensen-back-2-back/1/')),
      isTrue,
      reason: 'every returned "page" must be one of the chapter images',
    );
  });

  test('A3: the proposed fix routing recovers exactly 85 pages from '
      'the container-miss HTML (pure helpers, no product change)',
      () async {
    // What the proposed manganato.dart fix does: when the container
    // regex misses, fall through to manganatoFallbackPages() on the
    // whole page's images instead of returning the unscoped list.
    final stripped = manganatoHtml.replaceAll(
      'container-chapter-reader',
      'container-chapter-reader-x',
    );
    final all = pageImages(stripped)
        .map((u) => resolveUrl(
            'https://www.manganato.gg/manga/kekkai-sensen-back-2-back/chapter-1',
            u))
        .toList();
    final pages = manganatoFallbackPages(
      all,
      slug: 'kekkai-sensen-back-2-back',
      chapterNumber: '1',
    );
    expect(pages.length, 85);
    expect(pages.toSet().length, 85);
  });

  // =========================================================================
  // C. Downloads tab — C2 lives in its own file
  // (test/v152_downloads_shimmer_test.dart): the manager is a
  // process-global singleton, so the stalled-init test must run in a
  // fresh process, before any real-zone init.
  // =========================================================================

  testWidgets('C1: the Downloads shimmer clears once the index init '
      'actually runs (harness artifact, not a product bug)',
      (tester) async {
    setPhoneSize(tester);
    await tester.runAsync(() async {
      await DownloadManager.instance
          .init()
          .timeout(const Duration(seconds: 10));
    });
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: AppStore(),
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: const Scaffold(body: DownloadsScreen()),
        ),
      ),
    );
    // The proven audit pattern: a real-zone drain after pumping, so
    // the .then() attached in initState (on a future completed in
    // the real zone) actually runs before the pumps below.
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(ShimmerBox), findsNothing,
        reason: 'with the init run in the real zone the list renders '
            '— the shimmer only sticks in a widget test that never '
            'leaves fake-async');
    expect(find.text('DOWNLOADED SERIES'), findsOneWidget);
    expect(find.text('Partial Title'), findsOneWidget);
    expect(find.textContaining('Paused'), findsWidgets);
    // Drain the screen's 10 s init-timeout timer before teardown
    // (a pending Timer fails the test at teardown).
    await tester.pump(const Duration(seconds: 11));
  });

  testWidgets('C3: "Delete all" works when only active/paused '
      'downloads exist (no completed chapters yet)', (tester) async {
    setPhoneSize(tester);
    await tester.runAsync(() async {
      await DownloadManager.instance
          .init()
          .timeout(const Duration(seconds: 10));
    });
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: AppStore(),
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: const Scaffold(body: DownloadsScreen()),
        ),
      ),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('DOWNLOADED SERIES'), findsOneWidget);
    // v1.7.8: Delete all is a balanced outline card button now, not
    // a NeonButton slab (user: buttons not organized). Same action.
    final deleteAll = find.text('Delete all');
    expect(deleteAll, findsOneWidget,
        reason: 'an active download exists, so Delete all must be '
            'present and tappable — the old code disabled it whenever '
            'no chapter was completed yet, leaving no way to cancel '
            'the active download in bulk');
    await tester.tap(deleteAll);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Delete all downloads?'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Delete all'));
    // The confirm's cancel does real file IO in stages (delete,
    // then a flush:true index write): each stage's completion is
    // delivered on a pump, and the write itself needs a real-zone
    // window after it starts — so alternate pumps and drains until
    // the screen rebuilds to its empty state. (A single drain never
    // suffices: the cancel only reaches the write after the dialog
    // closes and the delete's own IO completes.)
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 200));
      });
      await tester.pump();
      if (find.textContaining('No downloads yet.').evaluate().isNotEmpty) {
        break;
      }
    }
    expect(find.textContaining('No downloads yet.'), findsOneWidget,
        reason: 'confirming cancels the paused download and the tab '
            'goes to its empty state');
    // Drain the screen's 10 s init-timeout timer before teardown
    // (a pending Timer fails the test at teardown).
    await tester.pump(const Duration(seconds: 11));
  });

  // =========================================================================
  // B. Reader: switching reading mode keeps the position
  // =========================================================================

  testWidgets('B1: webtoon -> paged keeps the page being read',
      (tester) async {
    setPhoneSize(tester);
    final manga = testManga();
    final chapter = Chapter(
      id: 'https://mangakatana.com/manga/test-title/c-v152-mode-w2p',
      mangaId: manga.id,
      number: '1',
      title: 'Chapter 1',
    );
    final store = _FakeCatalogStore([_PagesSource(10)]);
    await pumpReader(tester, store, manga, chapter);
    expect(progressText(tester), '1 / 10');
    await ensureWebtoon(tester);

    // Scroll the webtoon down past the first pages.
    await tester.drag(find.byType(ListView), const Offset(0, -1200));
    await tester.pump(const Duration(milliseconds: 900));
    final before = progressText(tester);
    expect(before, isNotNull);
    expect(before, isNot('1 / 10'),
        reason: 'the scroll must actually move the progress row first');

    // Switch to paged mode (the auto_stories icon in webtoon mode).
    await tester.tap(find.byIcon(Icons.auto_stories));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(progressText(tester), before,
        reason: 'switching to paged mode must open at the page being '
            'read, not restart the chapter at page 1');
    await settleProbes(tester);
    store.dispose();
  });

  testWidgets('B2: paged -> webtoon keeps the page being read',
      (tester) async {
    setPhoneSize(tester);
    final manga = testManga();
    final chapter = Chapter(
      id: 'https://mangakatana.com/manga/test-title/c-v152-mode-p2w',
      mangaId: manga.id,
      number: '1',
      title: 'Chapter 1',
    );
    final store = _FakeCatalogStore([_PagesSource(10)]);
    await pumpReader(tester, store, manga, chapter);
    expect(progressText(tester), '1 / 10');
    await ensureWebtoon(tester);

    // Switch to paged, then advance 5 pages by dragging one page at
    // a time. (Right-edge taps are the product's other way to turn a
    // page, but they do not advance the PageView in the widget-test
    // harness — tapAt, a paused startGesture tap and a corner tap
    // all left the page unchanged while drag/fling advanced it, so
    // the test drives pages with drags; whether taps fail on a real
    // device too needs a phone check — see the report.)
    await tester.tap(find.byIcon(Icons.auto_stories));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(progressText(tester), '1 / 10');
    for (var i = 0; i < 5; i++) {
      await tester.drag(find.byType(PageView), const Offset(-390, 0));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    }
    expect(progressText(tester), '6 / 10');

    // Switch back to webtoon (the view_agenda icon in paged mode).
    await tester.tap(find.byIcon(Icons.view_agenda));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    // The webtoon scroll jump lands in a post-frame callback, whose
    // setState needs one more frame to paint.
    await tester.pump(const Duration(milliseconds: 300));
    expect(progressText(tester), '6 / 10',
        reason: 'switching back to webtoon must scroll to the page '
            'being read, not jump to the top of the chapter');
    await settleProbes(tester);
    store.dispose();
  });

  // =========================================================================
  // D. Library
  // =========================================================================

  _LibStore libStore() {
    final onePiece = auditBookmark('One Piece');
    final naruto = auditBookmark('Naruto');
    return _LibStore(
      lib: [
        LibraryEntry(id: onePiece.id, status: 'reading', manga: onePiece),
        LibraryEntry(id: naruto.id, status: 'plan', manga: naruto),
      ],
      hist: [
        HistoryEntry(
          mangaId: onePiece.id,
          chapterId: 'ch-1',
          title: onePiece.title,
          slug: onePiece.slug,
          coverUrl: onePiece.coverUrl,
          isAdult: false,
        ),
      ],
    );
  }

  Future<_LibStore> primedLibStore() async {
    final store = libStore();
    await store.setCachedServerData(
      library: await store.serverLibrary(),
      history: await store.serverHistory(),
    );
    return store;
  }

  /// Pump the Library tab the way the real shell hosts it: under a
  /// Scaffold (its InkWells need a Material ancestor) with the
  /// download index pre-initialised in the real zone (LibraryScreen
  /// primes it in initState, and file IO started in fake-async never
  /// completes — see test/library_screen_test.dart).
  Future<void> pumpLibrary(WidgetTester tester, AppStore store) async {
    await tester.runAsync(() async {
      await DownloadManager.instance
          .init()
          .timeout(const Duration(seconds: 10));
    });
    await tester.pumpWidget(
      auditShell(store, const Scaffold(body: LibraryScreen())),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  testWidgets('D1: a primed server cache shows real counts on the '
      'first frame — never 0/0/0 + shimmer', (tester) async {
    setPhoneSize(tester);
    final store = await primedLibStore();
    await pumpLibrary(tester, store);
    expect(find.descendant(of: find.byKey(const ValueKey('library-tab-Bookmarks')), matching: find.text('2')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('library-tab-History')), matching: find.text('1')), findsOneWidget);
    expect(find.byType(ShimmerCard), findsNothing,
        reason: 'with a cache the grid renders from it immediately, '
            'even while the background refresh runs (v1.4.9)');
    expect(find.text('One Piece'), findsWidgets);
    expect(find.text('Naruto'), findsOneWidget);
    await settleProbes(tester);
    store.dispose();
  });

  testWidgets('D2: removing a bookmark when the server DELETE fails '
      'shows a plain message and keeps the item (no unhandled error)',
      (tester) async {
    setPhoneSize(tester);
    HttpOverrides.global = AuditHttpOverrides();
    addTearDown(() => HttpOverrides.global = null);
    final store = await primedLibStore();
    await pumpLibrary(tester, store);
    expect(find.text('One Piece'), findsWidgets);

    // The x on a bookmark card (signed-in: onRemove is wired).
    await tester.tap(find.byIcon(Icons.close).first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Could not remove. Please try again.'),
        findsOneWidget,
        reason: 'a failed remove must tell the user in plain words, '
            'not leak the raw error and not crash the tap handler');
    expect(find.text('One Piece'), findsWidgets,
        reason: 'the failed remove refreshes from the server list, '
            'so the bookmark stays');
    expect(find.text('Naruto'), findsOneWidget);
    await settleProbes(tester);
    store.dispose();
  });

  testWidgets('D3: status-filter chips carry per-status counts and '
      'actually filter the grid', (tester) async {
    setPhoneSize(tester);
    final store = await primedLibStore();
    await pumpLibrary(tester, store);
    expect(find.text('All (2)'), findsOneWidget);
    expect(find.text('Reading (1)'), findsOneWidget);
    expect(find.text('Plan to Read (1)'), findsOneWidget);
    // Chips are one horizontal slider (v1.8.7): drag to reveal the
    // rest, then drag back.
    await tester.drag(
        find.byKey(const Key('library-status-chip-slider')),
        const Offset(-600, 0));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Complete (0)'), findsOneWidget);
    expect(find.text('Dropped (0)'), findsOneWidget);
    await tester.drag(
        find.byKey(const Key('library-status-chip-slider')),
        const Offset(600, 0));
    await tester.pump(const Duration(milliseconds: 400));

    // Grid titles only: the Continue Reading carousel above the tabs
    // also shows One Piece, so a bare find.text('One Piece') can
    // never prove the grid filtered it out.
    List<String> gridTitles() => find
        .byType(MangaCard)
        .evaluate()
        .map((e) => (e.widget as MangaCard).manga.title)
        .toList();
    expect(gridTitles(), ['One Piece', 'Naruto']);

    await tester.ensureVisible(find.text('Plan to Read (1)'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Plan to Read (1)'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(gridTitles(), ['Naruto'],
        reason: 'One Piece is Reading, so the Plan filter must hide '
            'its grid card');

    await tester.ensureVisible(find.text('Reading (1)'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Reading (1)'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(gridTitles(), ['One Piece']);

    await tester.drag(
        find.byKey(const Key('library-status-chip-slider')),
        const Offset(-600, 0));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Complete (0)'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(gridTitles(), isEmpty);
    expect(find.textContaining('No Complete titles yet.'), findsOneWidget);
    await settleProbes(tester);
    store.dispose();
  });
}
