/// Home v1.5.2 regression tests (Fix Agent A).
///
/// THE NAMED ISSUE — the chapter number on the homepage list.
///
/// What the user sees on the home list (verified by tracing the data,
/// then reproduced by the tests below — no live fetch, the VM cannot
/// reach the sources and the user's link is ~1 KB/s):
///
/// 1. Continue Reading NEVER shows the chapter number it is resuming.
///    The store snapshot records only a chapter ID, and a chapter ID
///    is a chapter-page URL on every source (Katana `/c300`,
///    Manganato `/chapter-12`, Buddy `/chapter-50/`, ManhuaHot
///    `/chap-156/`, MangaTown `/c545/`, galleries: the detail URL).
///    The card's label was `chapterId.startsWith('http')
///    ? 'Continue reading' : 'Chapter $chapterId'` — so the normal
///    case shows a generic label with NO number, and the only case
///    that shows a number prints the RAW STORED ID verbatim:
///    a legacy numeric id renders as the wrong "Chapter 12345", and
///    an empty id renders as a dangling "Chapter " with no number.
///    The fix parses the number OUT of the id (same idea as the
///    detail screen's `_chapterNumberFromId`, extended to the
///    `/cNNN` and `/chap-NNN` shapes) and shows `Chapter N` only
///    when a number was really parsed — otherwise the generic label.
///    The tap target opens the reader at that same chapter, and the
///    bare `Chapter(id, number: '', title: '')` is fixed the same
///    way, so the reader names the chapter from the first frame
///    instead of falling back to the series title while loading.
///    (Library's card already follows this rule — "Never print a raw
///    chapter id" — Home was the one place that still did.)
///
/// 2. The Latest / Popular / Complete / Trending Romance cards and
///    the hero `Ch. N` chip NEVER show a chapter number either:
///    `CatalogService._merge` builds every listing Manga WITHOUT
///    `latestChapter` (and `ListItem` carries no chapter field), so
///    `MangaCard` always falls back to the status text ("Ongoing")
///    and the hero chip never renders. That half is NOT fixed here:
///    it needs `catalog.dart` / `sources/common.dart` (read-only for
///    this agent) — the exact proposed change is in the coordinator
///    report, with a regression-test sketch. The tests below pin the
///    Home-owned half only.
///
/// HOME AUDIT covered by the same file: hero dots + tap-to-detail,
/// hero reset on reload / mode switch-back, mode-switch dialog,
/// per-mode Continue Reading filtering, loading skeleton (via the
/// existing v149 test — run, not duplicated), error/Retry with no
/// raw-error leak, the all-empty success state, and the section
/// lists (Latest / Popular / Complete / Trending Romance) + See all.
///
/// Harness: same shape as v149_hero_slider_test.dart — fake path
/// provider + wakelock + fonts, real fixture bytes for covers via
/// [ImageScraper.testClient], fake catalog sources per mode.
///
/// Run with: flutter test test/v152_home_test.dart
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus_platform_interface/wakelock_plus_platform_interface.dart';
import 'package:xcomix/adult_confirm_dialog.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/downloads.dart';
import 'package:xcomix/image_scraper.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/detail.dart';
import 'package:xcomix/screens/home.dart';
import 'package:xcomix/screens/reader.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

// ---------------------------------------------------------------------------
// Fakes (same harness shape as v149_hero_slider_test.dart)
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

class _FixtureImageClient extends http.BaseClient {
  final Map<String, Uint8List> _byUrl;

  _FixtureImageClient(this._byUrl);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final bytes = _byUrl[request.url.toString()];
    if (bytes == null) {
      return http.StreamedResponse(const Stream.empty(), 404,
          contentLength: 0, request: request);
    }
    return http.StreamedResponse(Stream.value(bytes), 200,
        contentLength: bytes.length,
        request: request,
        headers: {'content-type': 'image/jpeg'});
  }
}

const _coverListing =
    'https://manhuahot.com/wp-content/uploads/2021/04/pic_001-175x238.jpg';
const _coverFull =
    'https://manhuahot.com/wp-content/uploads/2021/04/pic_001.jpg';

ListItem _item(String origin, String path, String title,
        {List<String> genres = const ['Romance'], String? latestChapter}) =>
    ListItem(
      url: '$origin/manga/$path/',
      title: title,
      coverUrl: _coverListing,
      status: 'Ongoing',
      genres: genres,
      latestChapter: latestChapter,
    );

Manga _testManga({
  required String id,
  required String title,
  required bool adult,
  required String source,
  required String sourceUrl,
}) =>
    Manga(
      id: id,
      slug: id.contains('--') ? id.split('--').last : id,
      title: title,
      coverUrl: _coverListing,
      status: 'Ongoing',
      type: 'Manga',
      isAdult: adult,
      source: source,
      sourceUrl: sourceUrl,
    );

/// Fake source with per-method item lists, a fail switch (every call
/// throws, so the catalog reports a total failure), and a configurable
/// chapter list for detail().
class _HomeSource implements SourceClient {
  _HomeSource({
    required this.key,
    required this.origin,
    required this.isAdult,
    List<ListItem>? latest,
    List<ListItem>? popular,
    List<ListItem>? completed,
    List<ListItem>? romance,
    List<Chapter>? detailChapters,
  })  : _latest = latest ?? const [],
        _popular = popular ?? const [],
        _completed = completed ?? const [],
        _romance = romance ?? const [],
        _detailChapters = detailChapters ?? const [];

  @override
  final String key;
  @override
  final String origin;
  @override
  final bool isAdult;
  @override
  String get defaultType => 'Manga';

  final List<ListItem> _latest;
  final List<ListItem> _popular;
  final List<ListItem> _completed;
  final List<ListItem> _romance;
  final List<Chapter> _detailChapters;
  bool fail = false;

  /// Optional gate: when set, every listing call waits on it, so a
  /// test can hold a reload mid-flight (to observe the progress
  /// indicator) and release it afterwards.
  Completer<void>? loadGate;

  Future<void> _waitGate() async {
    final g = loadGate;
    if (g != null) await g.future;
  }

  Never _throw() =>
      throw Exception('HTTP 403 for $origin/blocked (raw, must never show)');

  @override
  Future<List<ListItem>> latest({int page = 1}) async {
    if (fail) _throw();
    await _waitGate();
    // Page-aware like a real source: page 2+ is empty, so the
    // catalog's fill-up / load-more loops cannot duplicate page 1.
    return page == 1 ? _latest : const [];
  }

  @override
  Future<List<ListItem>> popular() async {
    if (fail) _throw();
    await _waitGate();
    return _popular;
  }

  @override
  Future<List<ListItem>> completed({int page = 1}) async {
    await _waitGate();
    if (fail) _throw();
    // Dedicated completed listing: items are completed (v1.8.7
    // catalog verifies status, so the fixture must say so).
    if (page > 1) return const [];
    return _completed
        .map((it) => ListItem(
              url: it.url,
              title: it.title,
              coverUrl: it.coverUrl,
              status: 'Completed',
              genres: it.genres,
              latestChapter: it.latestChapter,
            ))
        .toList();
  }

  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async =>
      _latest;

  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async {
    if (fail) _throw();
    await _waitGate();
    // v1.8.6: hero + the one trending rail are romance-fed; tests
    // that seed only `popular` (the old hero source) still feed
    // the hero through this fallback.
    return page == 1 ? (_romance.isNotEmpty ? _romance : _popular) : const [];
  }

  @override
  Future<List<Genre>> genreList() async {
    if (fail) _throw();
    await _waitGate();
    return [
      Genre(
        id: '$key--romance',
        name: 'Romance',
        slug: 'romance',
        partition: isAdult ? 'adult' : 'safe',
        isAdult: isAdult,
        slugsBySource: {key: 'romance'},
      ),
    ];
  }

  @override
  Future<MangaDetail> detail(String detailUrl) async {
    if (fail) _throw();
    final title = [..._latest, ..._popular, ..._completed, ..._romance]
            .where((i) => i.url == detailUrl)
            .firstOrNull
            ?.title ??
        'Detail Title';
    return MangaDetail(
      manga: makeManga(source: key, sourceUrl: detailUrl, title: title),
      genres: const [],
      chapters: _detailChapters,
      author: '',
      synopsis: '',
      ratingCount: 0,
    );
  }

  @override
  Future<List<String>> chapterPages(
          String chapterUrl, String mangaUrl) async =>
      [];
}

/// AppStore whose catalog is the fake sources (one per mode).
class _V152CatalogStore extends AppStore {
  final _HomeSource safeSource;
  final _HomeSource adultSource;

  _V152CatalogStore({required this.safeSource, required this.adultSource})
      : _fake = CatalogService(
          safeSources: [safeSource],
          adultSources: [adultSource],
        );

  final CatalogService _fake;

  @override
  CatalogService get catalog => _fake;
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
    final iconLoader = FontLoader('MaterialIcons');
    final iconBytes =
        await File('test/fonts/MaterialIcons-Regular.otf').readAsBytes();
    iconLoader.addFont(Future.value(ByteData.view(iconBytes.buffer)));
    await iconLoader.load();
    tmpDocs = await Directory.systemTemp.createTemp('xcomix-v152-home-');
    PathProviderPlatform.instance = _FakePathProvider(tmpDocs.path);
    await DownloadManager.instance.init();

    final manhuahot =
        await File('test/fixtures/hero_manhuahot_full.jpg').readAsBytes();
    ImageScraper.instance.testClient = _FixtureImageClient({
      _coverFull: manhuahot,
      _coverListing: manhuahot,
    });
  });

  tearDownAll(() {
    ImageScraper.instance.testClient = null;
  });

  setUp(() {
    // Fresh prefs per test: recordContinue writes persist in the mock
    // across tests in this file, and a leaked continue entry would
    // show its card in the next test's Home. The per-mode cache is
    // static for the same reason.
    SharedPreferences.setMockInitialValues({});
    clearHomeModeCacheForTest();
  });

  Future<void> settleProbes(WidgetTester tester) async {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
  }

  Future<void> pumpHome(WidgetTester tester, AppStore store,
      {VoidCallback? onGoBrowse}) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: Scaffold(body: HomeScreen(onGoBrowse: onGoBrowse ?? () {})),
        ),
      ),
    );
  }

  /// Opens the shared 18+ confirm from HomeScreen's context (v1.7.6:
  /// the Home-top pills are gone, so the mode switch is triggered
  /// from the header pill — same dialog, same call, driven directly
  /// here). Returns the pending Future<bool>.
  Future<bool> openAdultConfirm(WidgetTester tester) {
    final ctx = tester.element(find.byType(HomeScreen));
    return showAdultConfirmDialog(ctx);
  }

  /// Pumps until [finder] matches (or 4s of fake time), without
  /// overshooting the 5s hero auto-advance timer.
  Future<bool> waitFor(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 40; i++) {
      if (finder.evaluate().isNotEmpty) return true;
      await tester.pump(const Duration(milliseconds: 100));
    }
    return finder.evaluate().isNotEmpty;
  }

  /// Pumps until [finder] matches nothing (or 4s of fake time).
  Future<bool> waitForGone(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 40; i++) {
      if (finder.evaluate().isEmpty) return true;
      await tester.pump(const Duration(milliseconds: 100));
    }
    return finder.evaluate().isEmpty;
  }

  /// Flushes pending Entrance/timer work, then disposes the store
  /// (its view-event timer must not outlive the test).
  Future<void> finish(WidgetTester tester, AppStore store) async {
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 300));
    }
    await settleProbes(tester);
    store.dispose();
  }

  _HomeSource safeSource({
    List<ListItem>? latest,
    List<ListItem>? popular,
    List<ListItem>? completed,
    List<ListItem>? romance,
    List<Chapter>? detailChapters,
  }) =>
      _HomeSource(
        key: 'manhuahot',
        origin: 'https://manhuahot.com',
        isAdult: false,
        latest: latest,
        popular: popular,
        completed: completed,
        romance: romance,
        detailChapters: detailChapters,
      );

  _HomeSource adultSource({
    List<ListItem>? latest,
    List<ListItem>? popular,
    List<ListItem>? completed,
    List<ListItem>? romance,
    List<Chapter>? detailChapters,
  }) =>
      _HomeSource(
        key: 'hentaifox',
        origin: 'https://hentaifox.com',
        isAdult: true,
        latest: latest,
        popular: popular,
        completed: completed,
        romance: romance,
        detailChapters: detailChapters,
      );

  /// One continue-reading entry, then Home, then the card's chapter
  /// label must read exactly [expectedLabel] — and must never contain
  /// the raw stored id.
  Future<void> expectContinueLabel(
    WidgetTester tester,
    String chapterId,
    String expectedLabel, {
    String title = 'Continue Title',
    String detailPath = 'continue-title',
  }) async {
    final safe = safeSource(
      latest: [_item('https://manhuahot.com', 'latest-one', 'Latest One')],
      popular: [_item('https://manhuahot.com', 'pop-one', 'Popular One')],
    );
    final store =
        _V152CatalogStore(safeSource: safe, adultSource: adultSource());
    await store.init();
    await settleProbes(tester);
    await store.recordContinue(
      _testManga(
        id: 'manhuahot--$detailPath',
        title: title,
        adult: false,
        source: 'manhuahot',
        sourceUrl: 'https://manhuahot.com/manga/$detailPath/',
      ),
      chapterId,
    );
    await pumpHome(tester, store);
    expect(await waitFor(tester, find.text(title)), isTrue,
        reason: 'Continue Reading card must render');
    expect(find.text(expectedLabel), findsOneWidget,
        reason: 'card label for stored id "$chapterId" must be '
            '"$expectedLabel"');
    expect(find.textContaining(chapterId), findsNothing,
        reason: 'the raw stored chapter id must never reach the screen');
    await finish(tester, store);
  }

  group('named issue — Continue Reading chapter number', () {
    testWidgets('Buddy chapter URL shows its chapter number',
        (tester) async {
      await expectContinueLabel(
        tester,
        'https://buddy.com/manga/some-title/chapter-50/',
        'Chapter 50',
        title: 'Buddy Fifty',
        detailPath: 'some-title',
      );
    });

    testWidgets('Katana /cNNN chapter URL shows its chapter number',
        (tester) async {
      await expectContinueLabel(
        tester,
        'https://mangakatana.com/manga/some-title/c300',
        'Chapter 300',
        title: 'Katana Three Hundred',
        detailPath: 'some-title',
      );
    });

    testWidgets('Manganato dashed .5 chapter URL shows 30.5',
        (tester) async {
      await expectContinueLabel(
        tester,
        'https://chapmanganato.to/manga/some-title/chapter-30-5',
        'Chapter 30.5',
        title: 'Manganato Thirty Half',
        detailPath: 'some-title',
      );
    });

    testWidgets('ManhuaHot /chap-NNN chapter URL shows its number',
        (tester) async {
      await expectContinueLabel(
        tester,
        'https://manhuahot.com/manga/some-title/chap-156/',
        'Chapter 156',
        title: 'ManhuaHot One Five Six',
        detailPath: 'some-title',
      );
    });

    testWidgets('MangaTown /cNNN chapter URL shows its number',
        (tester) async {
      await expectContinueLabel(
        tester,
        'https://mangatown.com/manga/some-title/c545/',
        'Chapter 545',
        title: 'MangaTown Five Four Five',
        detailPath: 'some-title',
      );
    });

    testWidgets('gallery detail URL (single chapter) shows no number',
        (tester) async {
      await expectContinueLabel(
        tester,
        'https://hentaifox.com/gallery/123456/',
        'Continue reading',
        title: 'Gallery Title',
        detailPath: 'gallery-title',
      );
    });

    testWidgets('legacy numeric id is NOT shown as a chapter number',
        (tester) async {
      // A pre-direct-source stored id is a database key, not a
      // chapter number: "Chapter 12345" would be a lie.
      await expectContinueLabel(
        tester,
        '12345',
        'Continue reading',
        title: 'Legacy Numeric',
        detailPath: 'legacy-title',
      );
    });

    testWidgets('empty chapter id shows no dangling "Chapter "',
        (tester) async {
      final safe = safeSource(
        latest: [_item('https://manhuahot.com', 'latest-one', 'Latest One')],
        popular: [_item('https://manhuahot.com', 'pop-one', 'Popular One')],
      );
      final store =
          _V152CatalogStore(safeSource: safe, adultSource: adultSource());
      await store.init();
      await settleProbes(tester);
      await store.recordContinue(
        _testManga(
          id: 'manhuahot--empty-chapter',
          title: 'Empty Id Title',
          adult: false,
          source: 'manhuahot',
          sourceUrl: 'https://manhuahot.com/manga/empty-chapter/',
        ),
        '',
      );
      await pumpHome(tester, store);
      expect(await waitFor(tester, find.text('Empty Id Title')), isTrue,
          reason: 'Continue Reading card must render');
      expect(find.text('Continue reading'), findsOneWidget);
      expect(find.textContaining('Chapter'), findsNothing,
          reason: 'no "Chapter " with an empty number may render');
      await finish(tester, store);
    });

    testWidgets('tapping the card opens the reader AT that chapter',
        (tester) async {
      const chapterUrl = 'https://buddy.com/manga/some-title/chapter-50/';
      final safe = safeSource(
        latest: [_item('https://manhuahot.com', 'latest-one', 'Latest One')],
        popular: [_item('https://manhuahot.com', 'pop-one', 'Popular One')],
        detailChapters: [
          Chapter(
              id: chapterUrl,
              mangaId: 'manhuahot--some-title',
              number: '50',
              title: 'Chapter 50'),
        ],
      );
      final store =
          _V152CatalogStore(safeSource: safe, adultSource: adultSource());
      await store.init();
      await settleProbes(tester);
      await store.recordContinue(
        _testManga(
          id: 'manhuahot--some-title',
          title: 'Buddy Fifty',
          adult: false,
          source: 'manhuahot',
          sourceUrl: 'https://manhuahot.com/manga/some-title/',
        ),
        chapterUrl,
      );
      await pumpHome(tester, store);
      expect(await waitFor(tester, find.text('Buddy Fifty')), isTrue);
      expect(find.text('Chapter 50'), findsOneWidget);
      await tester.tap(find.text('Buddy Fifty'));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.byType(ReaderScreen), findsOneWidget,
          reason: 'tapping the card must open the reader');
      final reader =
          tester.widget<ReaderScreen>(find.byType(ReaderScreen));
      expect(reader.chapter.id, chapterUrl);
      expect(reader.chapter.number, '50',
          reason: 'the reader must be opened with the real chapter '
              'number, not the bare Chapter(number: \'\')');
      expect(reader.chapter.title, 'Chapter 50');
      // Pop the reader before teardown: its async chapter load calls
      // store.recordContinue on completion, which must not run after
      // the store is disposed.
      Navigator.of(tester.element(find.byType(ReaderScreen))).pop();
      await tester.pump(const Duration(milliseconds: 100));
      await finish(tester, store);
    });
  });

  group('home audit — hero', () {
    testWidgets('hero dots jump to the tapped slide', (tester) async {
      final safe = safeSource(
        latest: [_item('https://manhuahot.com', 'latest-one', 'Latest One')],
        popular: [
          _item('https://manhuahot.com', 'hero-a', 'Hero A'),
          _item('https://manhuahot.com', 'hero-b', 'Hero B'),
          _item('https://manhuahot.com', 'hero-c', 'Hero C'),
        ],
      );
      final store =
          _V152CatalogStore(safeSource: safe, adultSource: adultSource());
      await store.init();
      await settleProbes(tester);
      await pumpHome(tester, store);
      expect(await waitFor(tester, find.text('Hero A')), isTrue);
      expect(find.byKey(const ValueKey('hero-dot-2')), findsOneWidget);
      // Let the section entrance (v1.8.7 FadeSlideIn) settle first.
      await tester.pump(const Duration(milliseconds: 700));
      await tester.tap(find.byKey(const ValueKey('hero-dot-2')));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      expect(
          find.descendant(
              of: find.byType(PageView), matching: find.text('Hero C')),
          findsOneWidget,
          reason: 'tapping dot 2 must show the third slide');
      await finish(tester, store);
    });

    testWidgets('tapping a hero slide opens its detail screen',
        (tester) async {
      final safe = safeSource(
        latest: [_item('https://manhuahot.com', 'latest-one', 'Latest One')],
        popular: [
          _item('https://manhuahot.com', 'hero-a', 'Hero Tap Title'),
          _item('https://manhuahot.com', 'hero-b', 'Hero B'),
        ],
      );
      final store =
          _V152CatalogStore(safeSource: safe, adultSource: adultSource());
      await store.init();
      await settleProbes(tester);
      await pumpHome(tester, store);
      expect(await waitFor(tester, find.text('Hero Tap Title')), isTrue);
      expect(find.textContaining('TRENDING'), findsWidgets);
      expect(find.text('Read Now'), findsWidgets);
      // The title also appears on the Popular carousel card below the
      // hero (same list feeds both), so scope the tap to the slide.
      await tester.tap(find.descendant(
          of: find.byType(PageView), matching: find.text('Hero Tap Title')));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.byType(DetailScreen), findsOneWidget,
          reason: 'tapping the hero slide must open the detail screen');
      await finish(tester, store);
    });

    testWidgets('mode switch-back shows the FIRST hero slide, not the old page',
        (tester) async {
      final safe = safeSource(
        latest: [_item('https://manhuahot.com', 'latest-one', 'Latest One')],
        popular: [
          _item('https://manhuahot.com', 'hero-a', 'Safe A'),
          _item('https://manhuahot.com', 'hero-b', 'Safe B'),
          _item('https://manhuahot.com', 'hero-c', 'Safe C'),
        ],
      );
      final adult = adultSource(
        latest: [_item('https://hentaifox.com', 'latest-x', 'Latest X')],
        popular: [
          _item('https://hentaifox.com', 'hero-x', 'Adult X'),
          _item('https://hentaifox.com', 'hero-y', 'Adult Y'),
        ],
      );
      final store = _V152CatalogStore(safeSource: safe, adultSource: adult);
      await store.init();
      await settleProbes(tester);
      await pumpHome(tester, store);
      expect(await waitFor(tester, find.text('Safe A')), isTrue);
      // Sit on the third slide, then flip modes twice. The hero
      // index resets to 0 on the switch-back, so the restored mode
      // must show its FIRST slide — the old code kept the
      // PageController on page 2, so the dots said 0 while the
      // slide still showed "Safe C".
      await tester.tap(find.byKey(const ValueKey('hero-dot-2')));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(
          find.descendant(
              of: find.byType(PageView), matching: find.text('Safe C')),
          findsOneWidget);
      await store.setMode(ContentMode.adult);
      expect(await waitFor(tester, find.text('Adult X')), isTrue,
          reason: 'adult mode must load');
      await store.setMode(ContentMode.safe);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));
      expect(
          find.descendant(
              of: find.byType(PageView), matching: find.text('Safe A')),
          findsOneWidget,
          reason: 'switch-back must show the first slide again');
      expect(
          find.descendant(
              of: find.byType(PageView), matching: find.text('Safe C')),
          findsNothing,
          reason: 'the old page must not linger under dot 0');
      await finish(tester, store);
    });
  });

  group('home audit — mode switch + Continue Reading filtering', () {
    testWidgets('18+ dialog: Cancel stays safe, confirm switches',
        (tester) async {
      final safe = safeSource(
        latest: [_item('https://manhuahot.com', 'latest-one', 'Latest One')],
        popular: [_item('https://manhuahot.com', 'pop-one', 'Popular One')],
      );
      final adult = adultSource(
        latest: [_item('https://hentaifox.com', 'latest-x', 'Latest X')],
        popular: [_item('https://hentaifox.com', 'pop-x', 'Adult Pop')],
      );
      final store = _V152CatalogStore(safeSource: safe, adultSource: adult);
      await store.init();
      await settleProbes(tester);
      await pumpHome(tester, store);
      expect(await waitFor(tester, find.text('Popular One')), isTrue);
      // v1.7.6: the Home-top 18+ pill is gone — the switch is the
      // header pill, which opens this same shared confirm first.
      var pending = openAdultConfirm(tester);
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Enable 18+ content?'), findsOneWidget);
      expect(find.text("I'm 18+"), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(await pending, isFalse);
      expect(find.text('Enable 18+ content?'), findsNothing);
      expect(store.adult, isFalse);
      // 'Popular One' is both the hero slide and the carousel card.
      expect(find.text('Popular One'), findsWidgets);
      pending = openAdultConfirm(tester);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.text("I'm 18+"));
      await tester.pump(const Duration(milliseconds: 100));
      expect(await pending, isTrue);
      await switchModeInstantly(store, ContentMode.adult);
      expect(await waitFor(tester, find.text('Adult Pop')), isTrue,
          reason: 'confirming must switch to adult titles');
      expect(store.adult, isTrue);
      await finish(tester, store);
    });

    testWidgets('switching back to Safe from adult needs no dialog',
        (tester) async {
      final safe = safeSource(
        latest: [_item('https://manhuahot.com', 'latest-one', 'Latest One')],
        popular: [_item('https://manhuahot.com', 'pop-one', 'Popular One')],
      );
      final adult = adultSource(
        latest: [_item('https://hentaifox.com', 'latest-x', 'Latest X')],
        popular: [_item('https://hentaifox.com', 'pop-x', 'Adult Pop')],
      );
      final store = _V152CatalogStore(safeSource: safe, adultSource: adult);
      await store.init();
      await store.setMode(ContentMode.adult);
      await settleProbes(tester);
      await pumpHome(tester, store);
      expect(await waitFor(tester, find.text('Adult Pop')), isTrue);
      // v1.7.6: the Home-top Safe pill is gone — the switch back is
      // the header pill's tap, which calls switchModeInstantly
      // straight to safe with no confirm.
      await switchModeInstantly(store, ContentMode.safe);
      expect(await waitFor(tester, find.text('Popular One')), isTrue,
          reason: 'switching back must show safe titles straight away');
      expect(find.text('Enable 18+ content?'), findsNothing);
      expect(store.adult, isFalse);
      await finish(tester, store);
    });

    testWidgets('Continue Reading is filtered by mode', (tester) async {
      final safe = safeSource(
        latest: [_item('https://manhuahot.com', 'latest-one', 'Latest One')],
        popular: [_item('https://manhuahot.com', 'pop-one', 'Popular One')],
      );
      final adult = adultSource(
        latest: [_item('https://hentaifox.com', 'latest-x', 'Latest X')],
        popular: [_item('https://hentaifox.com', 'pop-x', 'Adult Pop')],
      );
      final store = _V152CatalogStore(safeSource: safe, adultSource: adult);
      await store.init();
      await settleProbes(tester);
      await store.recordContinue(
        _testManga(
          id: 'manhuahot--safe-cont',
          title: 'Safe Cont',
          adult: false,
          source: 'manhuahot',
          sourceUrl: 'https://manhuahot.com/manga/safe-cont/',
        ),
        'https://manhuahot.com/manga/safe-cont/chap-7/',
      );
      await store.recordContinue(
        _testManga(
          id: 'hentaifox--adult-cont',
          title: 'Adult Cont',
          adult: true,
          source: 'hentaifox',
          sourceUrl: 'https://hentaifox.com/gallery/123/',
        ),
        'https://hentaifox.com/gallery/123/',
      );
      await pumpHome(tester, store);
      expect(await waitFor(tester, find.text('Safe Cont')), isTrue);
      expect(find.text('Adult Cont'), findsNothing,
          reason: 'adult continue entry must be hidden in safe mode');
      await store.setMode(ContentMode.adult);
      expect(await waitFor(tester, find.text('Adult Cont')), isTrue);
      expect(find.text('Safe Cont'), findsNothing,
          reason: 'safe continue entry must be hidden in adult mode');
      await finish(tester, store);
    });
  });

  group('home audit — reload, stale data, mode purity', () {
    testWidgets('failed mode switch shows the error state, not the other mode',
        (tester) async {
      final safe = safeSource(
        latest: [_item('https://manhuahot.com', 'latest-one', 'Latest One')],
        popular: [_item('https://manhuahot.com', 'pop-one', 'Popular One')],
      );
      final adult = adultSource(
        latest: [_item('https://hentaifox.com', 'latest-x', 'Latest X')],
        popular: [_item('https://hentaifox.com', 'pop-x', 'Adult Pop')],
      );
      final store = _V152CatalogStore(safeSource: safe, adultSource: adult);
      await store.init();
      await settleProbes(tester);
      await pumpHome(tester, store);
      expect(await waitFor(tester, find.text('Popular One')), isTrue);
      // The adult load fails outright. Strict two-mode means the
      // screen must NOT keep showing the safe titles under an adult
      // pill with a stale notice — it must show the error state.
      adult.fail = true;
      await store.setMode(ContentMode.adult);
      expect(
          await waitFor(tester,
              find.text('Could not load the catalog. Check your connection.')),
          isTrue,
          reason: 'a failed mode switch must show the error state');
      expect(find.text('Popular One'), findsNothing,
          reason: 'safe titles must not linger on screen in adult mode');
      expect(find.textContaining("Couldn't refresh"), findsNothing);
      adult.fail = false;
      await tester.tap(find.text('Retry'));
      expect(await waitFor(tester, find.text('Adult Pop')), isTrue,
          reason: 'Retry must load the adult titles');
      await finish(tester, store);
    });

    testWidgets(
        'same-mode reload failure keeps titles clean, no stale notice (v1.8.5)',
        (tester) async {
      final safe = safeSource(
        latest: [_item('https://manhuahot.com', 'latest-one', 'Latest One')],
        popular: [_item('https://manhuahot.com', 'pop-one', 'Popular One')],
      );
      final store =
          _V152CatalogStore(safeSource: safe, adultSource: adultSource());
      await store.init();
      await settleProbes(tester);
      await pumpHome(tester, store);
      expect(await waitFor(tester, find.text('Popular One')), isTrue);
      // Same-mode failure (offline): titles stay, failure invisible,
      // silent retry runs in the background (v1.8.5 user rule).
      safe.fail = true;
      await tester.drag(
          find.byType(CustomScrollView), const Offset(0, 400));
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      expect(find.textContaining("Couldn't refresh"), findsNothing);
      expect(find.text('Retry'), findsNothing);
      expect(find.text('Popular One'), findsWidgets,
          reason: 'the previously loaded titles must stay on screen');
      safe.fail = false;
      await tester.drag(
          find.byType(CustomScrollView), const Offset(0, 400));
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      expect(find.text('Popular One'), findsWidgets);
      await finish(tester, store);
    });

    testWidgets('reload with data present shows a progress indicator',
        (tester) async {
      final safe = safeSource(
        latest: [_item('https://manhuahot.com', 'latest-one', 'Latest One')],
        popular: [_item('https://manhuahot.com', 'pop-one', 'Popular One')],
      );
      final store =
          _V152CatalogStore(safeSource: safe, adultSource: adultSource());
      await store.init();
      await settleProbes(tester);
      await pumpHome(tester, store);
      expect(await waitFor(tester, find.text('Popular One')), isTrue);
      // Hold the reload mid-flight: the Retry-less reload (here via
      // pull-to-refresh) must still show that something is happening.
      safe.loadGate = Completer<void>();
      await tester.drag(
          find.byType(CustomScrollView), const Offset(0, 400));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.byType(LinearProgressIndicator), findsOneWidget,
          reason: 'a reload over loaded data must show progress');
      expect(find.text('Popular One'), findsWidgets,
          reason: 'the titles must stay on screen during the reload');
      safe.loadGate!.complete();
      safe.loadGate = null;
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.byType(LinearProgressIndicator), findsNothing,
          reason: 'the indicator must go away once the reload lands');
      expect(find.text('Popular One'), findsWidgets);
      await finish(tester, store);
    });

    testWidgets('switching to Safe while already safe does nothing',
        (tester) async {
      final safe = safeSource(
        latest: [_item('https://manhuahot.com', 'latest-one', 'Latest One')],
        popular: [_item('https://manhuahot.com', 'pop-one', 'Popular One')],
      );
      final store =
          _V152CatalogStore(safeSource: safe, adultSource: adultSource());
      await store.init();
      await settleProbes(tester);
      await pumpHome(tester, store);
      expect(await waitFor(tester, find.text('Popular One')), isTrue);
      // v1.7.6: the Home-top Safe pill is gone — the same no-op is
      // switchModeInstantly to the mode we are already in.
      await switchModeInstantly(store, ContentMode.safe);
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Enable 18+ content?'), findsNothing);
      expect(find.text('Popular One'), findsWidgets);
      expect(store.adult, isFalse);
      await finish(tester, store);
    });
  });

  group('home audit — lists, error, empty', () {
    testWidgets('Latest, Trending Romance and Complete sections load',
        (tester) async {
      final safe = safeSource(
        latest: [_item('https://manhuahot.com', 'latest-one', 'Latest One')],
        popular: [
          _item('https://manhuahot.com', 'pop-one', 'Popular One',
              genres: ['Romance']),
        ],
        completed: [
          _item('https://manhuahot.com', 'done-one', 'Complete One'),
        ],
        romance: [
          _item('https://manhuahot.com', 'rom-one', 'Romance One'),
        ],
      );
      final store =
          _V152CatalogStore(safeSource: safe, adultSource: adultSource());
      await store.init();
      await settleProbes(tester);
      await pumpHome(tester, store);
      // v1.8.6: Trending Romance is the one trending rail; the
      // plain Trending rail is gone. v1.8.7: the hero slider is
      // ALL trending (Popular One) while the rail stays romance.
      expect(await waitFor(tester, find.text('Romance One')), isTrue);
      expect(find.text('Trending'), findsNothing);
      expect(find.text('Trending Romance'), findsWidgets);
      expect(find.text('Popular One'), findsWidgets);
      // Order: rails first, Latest endless grid last. Scroll each
      // section into view in that order.
      await tester.scrollUntilVisible(find.text('Complete One'), 300,
          scrollable: find.byWidgetPredicate(
              (w) => w is Scrollable && w.axis == Axis.vertical));
      expect(find.text('Complete One'), findsOneWidget);
      expect(find.text('Complete'), findsWidgets);
      await tester.scrollUntilVisible(find.text('Latest One'), 300,
          scrollable: find.byWidgetPredicate(
              (w) => w is Scrollable && w.axis == Axis.vertical));
      expect(find.text('Latest One'), findsOneWidget);
      expect(find.text('Latest'), findsWidgets);
      // Short list: no more pages, so the caught-up footer shows.
      await tester.scrollUntilVisible(find.text('You are all caught up'),
          300,
          scrollable: find.byWidgetPredicate(
              (w) => w is Scrollable && w.axis == Axis.vertical));
      expect(find.text('You are all caught up'), findsOneWidget);
      await finish(tester, store);
    });

    testWidgets('Trending Romance See all opens the section grid', (tester) async {
      var wentToBrowse = false;
      final safe = safeSource(
        latest: [_item('https://manhuahot.com', 'latest-one', 'Latest One')],
        romance: [_item('https://manhuahot.com', 'rom-one', 'Romance One')],
      );
      final store =
          _V152CatalogStore(safeSource: safe, adultSource: adultSource());
      await store.init();
      await settleProbes(tester);
      await pumpHome(tester, store, onGoBrowse: () => wentToBrowse = true);
      expect(await waitFor(tester, find.text('Romance One')), isTrue);
      await tester.tap(find.text('See all').first);
      await tester.pump(const Duration(milliseconds: 400));
      expect(wentToBrowse, isFalse,
          reason: 'See all opens its own endless grid, not Browse');
      expect(find.text('Trending Romance'), findsWidgets);
      await finish(tester, store);
    });

    testWidgets('total catalog failure shows error + Retry, no raw error',
        (tester) async {
      final safe = safeSource(
        latest: [_item('https://manhuahot.com', 'latest-one', 'Latest One')],
      );
      final adult = adultSource();
      safe.fail = true;
      adult.fail = true;
      final store = _V152CatalogStore(safeSource: safe, adultSource: adult);
      await store.init();
      await settleProbes(tester);
      await pumpHome(tester, store);
      expect(
          await waitFor(tester,
              find.text('Could not load the catalog. Check your connection.')),
          isTrue,
          reason: 'total failure must show the error state, not a blank');
      expect(find.text('Retry'), findsWidgets);
      expect(find.textContaining('Exception'), findsNothing);
      expect(find.textContaining('https://'), findsNothing);
      expect(find.textContaining('manhuahot'), findsNothing);
      expect(find.textContaining('403'), findsNothing);
      // Retry with healthy sources loads the titles.
      safe.fail = false;
      adult.fail = false;
      await tester.tap(find.text('Retry').first);
      expect(await waitFor(tester, find.text('Latest One')), isTrue,
          reason: 'Retry must reload and show the titles');
      await finish(tester, store);
    });

    testWidgets('successful empty catalog shows an empty state, not bare headers',
        (tester) async {
      final store = _V152CatalogStore(
          safeSource: safeSource(), adultSource: adultSource());
      await store.init();
      await settleProbes(tester);
      await pumpHome(tester, store);
      expect(await waitFor(tester, find.text('No titles found right now.')),
          isTrue,
          reason: 'an all-empty home must say so instead of showing '
              'bare section headers over nothing');
      expect(find.text('Retry'), findsWidgets);
      expect(find.text('Latest'), findsNothing,
          reason: 'the bare Latest header must not sit over an empty grid');
      await finish(tester, store);
    });
  });

  group('latest-chapter pipeline (v1.5.2 sequenced item 1)', () {
    testWidgets('hero shows Ch. 42 and grid cards show Ch. 42', (tester) async {
      // The second half of the named homepage issue: listing items
      // now carry latestChapter through _merge, so the hero chip and
      // the MangaCard chapter line render instead of the status text.
      // On the old tree (ListItem with no chapter field, _merge
      // without latestChapter) this finds no 'Ch. 42' anywhere.
      final safe = safeSource(
        latest: [
          _item('https://manhuahot.com', 'latest-42', 'Latest Forty Two',
              latestChapter: '42'),
        ],
        popular: [
          _item('https://manhuahot.com', 'hero-42', 'Hero Forty Two',
              latestChapter: '42'),
        ],
      );
      final store =
          _V152CatalogStore(safeSource: safe, adultSource: adultSource());
      await store.init();
      await settleProbes(tester);
      await pumpHome(tester, store);
      expect(await waitFor(tester, find.text('Hero Forty Two')), isTrue);
      expect(
          find.descendant(
              of: find.byType(PageView), matching: find.text('Ch. 42')),
          findsOneWidget,
          reason: 'the hero slide must show the Ch. 42 chip');
      // The Latest card sits below the fold: scroll it into view.
      await tester.scrollUntilVisible(find.text('Latest Forty Two'), 300,
          scrollable: find.byWidgetPredicate(
              (w) => w is Scrollable && w.axis == Axis.vertical));
      expect(find.text('Ch. 42'), findsWidgets,
          reason: 'the grid card must show Ch. 42, not the status text');
      expect(find.text('Ongoing'), findsNothing,
          reason: 'no card in this list may fall back to status text '
              'when it has a chapter number');
      await finish(tester, store);
    });
  });
}
