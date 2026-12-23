/// Hero slider v1.4.9 regression tests (Agent C, Issue 5 — the SECOND
/// complaint about the slider).
///
/// The v1.4.8 portrait-cover-over-blurred-backdrop layout did not land
/// with the user. Frames (verified from v149-video-frames/):
/// - seq026: title truncated mid-word ("The Cuckoo's Fian…") in the
///   cramped text column beside the 132dp portrait cover;
/// - seq024/seq026: the next slide arriving as a blank light panel
///   while its cover loaded (old backdrop Image had no loadingBuilder);
/// - seq061–seq064: the whole Home a blank dark skeleton for ~3s after
///   a mode switch (main.dart keys HomeScreen by adult mode, so the
///   switch REMOUNTS it — the per-mode cache in home.dart now survives
///   that remount; see _modeCache).
///
/// What this verifies, at true phone width (390x844, DPR 3):
/// 1. The FULL title is never truncated: the redesigned slide spans
///    the whole slide width with a length step-down, so even a 66-char
///    title fits without ellipsis. Checked at the paint level via
///    RenderParagraph.didExceedMaxLines (find.text alone cannot prove
///    this — TextOverflow.ellipsis does not change widget.data).
/// 2. The loading state is never a blank void: while the catalog is
///    still loading, the hero area shows the branded placeholder
///    (FEATURED eyebrow + logo + "Loading featured titles…"), not a
///    bare shimmer box.
/// 3. The per-mode cache returns instantly on switch-back: safe ->
///    adult -> safe shows the safe titles after one pump with the
///    catalog gate still CLOSED (no fetch could have completed), and
///    a full HomeScreen remount (the real main.dart mode-switch path)
///    restores from the static cache the same way.
/// 4. Golden test/goldens/v149_hero_slider.png — VIEW IT with your own
///    eyes: full-bleed cover, full title, FEATURED chip, Read-now pill,
///    clean dots. It must look genuinely good, not just correct.
///
/// Network note: same pattern as hero_slider_test.dart — the
/// widget-test binding mocks every HttpClient to return 400, so live
/// cover bytes cannot load here. The hero loads REAL cover bytes from
/// test/fixtures/ through [ImageScraper.testClient].
///
/// Run with: flutter test test/v149_hero_slider_test.dart
/// Regenerate golden: flutter test --update-goldens test/v149_hero_slider_test.dart
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus_platform_interface/wakelock_plus_platform_interface.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/image_scraper.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/home.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

// ---------------------------------------------------------------------------
// Fakes (same harness shape as hero_slider_test.dart)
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

/// Fake image client serving real fixture bytes for the hero/grid
/// cover URLs (see the file header for why live bytes can't load
/// under the widget-test binding).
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

ListItem _item(String path, String title) => ListItem(
      url: 'https://manhuahot.com/manga/$path/',
      title: title,
      coverUrl: _coverListing,
      status: 'Ongoing',
      genres: ['Action', 'Romance'],
    );

/// Fake source with an optional gate: while the gate is uncompleted
/// every catalog call hangs, so a test can prove the UI did NOT wait
/// for the network (per-mode cache). [popularCalls] counts invocations.
class _V149Source implements SourceClient {
  _V149Source({
    required this.key,
    required this.origin,
    required this.isAdult,
    required List<ListItem> items,
    Completer<void>? gate,
  })  : _items = items,
        gate = gate ?? (Completer<void>()..complete());

  @override
  final String key;
  @override
  final String origin;
  @override
  final bool isAdult;
  @override
  String get defaultType => 'Manga';

  final List<ListItem> _items;
  Completer<void> gate;
  int popularCalls = 0;
  int latestCalls = 0;

  Future<void> _wait() => gate.future;

  @override
  Future<List<ListItem>> latest({int page = 1}) async {
    latestCalls++;
    await _wait();
    return _items;
  }

  @override
  Future<List<ListItem>> popular() async {
    popularCalls++;
    await _wait();
    return _items;
  }

  @override
  Future<List<ListItem>> completed({int page = 1}) async {
    await _wait();
    return [];
  }

  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async => _items;

  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async {
    await _wait();
    return [];
  }

  @override
  Future<List<Genre>> genreList() async {
    await _wait();
    return [
      Genre(
          id: 'romance',
          name: 'Romance',
          slug: 'romance',
          partition: 'safe',
          isAdult: false),
    ];
  }

  @override
  Future<MangaDetail> detail(String detailUrl) async => MangaDetail(
        manga: makeManga(source: key, sourceUrl: detailUrl, title: 'Miss You'),
        genres: [],
        chapters: [],
        author: '',
        synopsis: '',
        ratingCount: 0,
      );

  @override
  Future<List<String>> chapterPages(String chapterUrl, String mangaUrl) async =>
      [];
}

/// AppStore whose catalog is the fake sources (one per mode).
class _V149CatalogStore extends AppStore {
  final _V149Source safeSource;
  final _V149Source adultSource;

  _V149CatalogStore({required this.safeSource, required this.adultSource})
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
    final iconLoader = FontLoader('MaterialIcons');
    final iconBytes =
        await File('test/fonts/MaterialIcons-Regular.otf').readAsBytes();
    iconLoader.addFont(Future.value(ByteData.view(iconBytes.buffer)));
    await iconLoader.load();
    tmpDocs = await Directory.systemTemp.createTemp('xcomix-v149-hero-');
    PathProviderPlatform.instance = _FakePathProvider(tmpDocs.path);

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
    // The per-mode cache is static: never leak one test's sections
    // into the next.
    clearHomeModeCacheForTest();
  });

  Future<void> settleProbes(WidgetTester tester) async {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
  }

  Future<void> pumpHome(WidgetTester tester, AppStore store) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: Scaffold(body: HomeScreen(onGoBrowse: () {})),
        ),
      ),
    );
  }

  /// Pumps until [title] is visible inside the hero PageView.
  Future<bool> waitForHeroTitle(WidgetTester tester, String title) async {
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 200));
      final finder = find.descendant(
        of: find.byType(PageView),
        matching: find.text(title),
      );
      if (finder.evaluate().isNotEmpty) return true;
    }
    return false;
  }

  /// The hero title's RenderParagraph: didExceedMaxLines is the
  /// paint-level proof of truncation (ellipsis does not change
  /// widget.data, so find.text alone cannot prove "not truncated").
  RenderParagraph heroTitleParagraph(WidgetTester tester, String title) {
    final finder = find.descendant(
      of: find.byType(PageView),
      matching: find.text(title),
    );
    expect(finder, findsOneWidget,
        reason: 'hero title "$title" is on the slide once');
    return tester.renderObject(finder) as RenderParagraph;
  }

  double heroTitleFontSize(WidgetTester tester, String title) {
    final finder = find.descendant(
      of: find.byType(PageView),
      matching: find.text(title),
    );
    return (tester.widget<Text>(finder).style?.fontSize ?? -1);
  }

  testWidgets('hero shows the FULL title, never truncated mid-word',
      (tester) async {
    // Slide 1: 66 chars (the frame title's family, longer than the
    // frame's "The Cuckoo's Fiancee"). Slide 2: the exact frame title.
    // Slide 3: 28 chars.
    const longTitle =
        'The Rising of the Shield Hero: Tate no Yuusha no Nariagari Returns';
    const frameTitle = "The Cuckoo's Fiancee";
    const midTitle = 'Tate no Yuusha no Nariagari';
    expect(longTitle.length, 66);
    expect(frameTitle.length, 20);

    final safe = _V149Source(
      key: 'manhuahot',
      origin: 'https://manhuahot.com',
      isAdult: false,
      items: [
        _item('shield-hero', longTitle),
        _item('cuckoo', frameTitle),
        _item('tate', midTitle),
      ],
    );
    final adult = _V149Source(
      key: 'hentaifox',
      origin: 'https://hentaifox.com',
      isAdult: true,
      items: [],
    );
    final store = _V149CatalogStore(safeSource: safe, adultSource: adult);
    await store.init();
    await settleProbes(tester);

    // Prime the image cache BEFORE the real tree pumps (same pattern
    // as hero_slider_test.dart: decode must happen in real async).
    late BuildContext warmCtx;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (c) {
            warmCtx = c;
            return const SizedBox();
          },
        ),
      ),
    );
    await tester.runAsync(() async {
      await precacheImage(ScrapedImageProvider(_coverFull), warmCtx);
      await precacheImage(ScrapedImageProvider(_coverListing), warmCtx);
    });

    await pumpHome(tester, store);
    expect(await waitForHeroTitle(tester, longTitle), isTrue,
        reason: '66-char hero title loads');

    // Slide 1: full 66-char title, no ellipsis at paint level, and
    // the length step-down applied (16dp for >48 chars).
    expect(heroTitleParagraph(tester, longTitle).didExceedMaxLines, isFalse,
        reason: '66-char title must fit without ellipsis');
    expect(heroTitleFontSize(tester, longTitle), 16);

    // Golden of slide 1 (long title) — view it: the 66-char title
    // must sit cleanly over the cover, two lines, no cut-off word.
    await expectLater(
      find.byType(HomeScreen),
      matchesGoldenFile('goldens/v149_hero_slider_long_title.png'),
    );

    // The unified spotlight slide: #1 TRENDING chip + Read Now button.
    expect(find.textContaining('TRENDING'), findsWidgets);
    expect(find.text('Read Now'), findsWidgets);
    // Full-bleed cover, medium filter quality (v1.8.5 scroll perf).
    expect(
      find.byWidgetPredicate(
        (w) => w is Image && w.filterQuality == FilterQuality.medium,
      ),
      findsWidgets,
    );
    expect(tester.takeException(), isNull);

    // The dots carry ValueKey('hero-dot-$i') and are tappable (v1.4.9):
    // tapping one must jump straight to that slide — this also proves
    // the new tappable dots work, and sidesteps fling gesture-arena
    // flakiness in the harness.
    expect(find.byKey(const ValueKey('hero-dot-0')), findsOneWidget);
    expect(find.byKey(const ValueKey('hero-dot-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('hero-dot-2')), findsOneWidget);

    // Tap dot 2: the exact frame title, one line, 19dp.
    await tester.tap(find.byKey(const ValueKey('hero-dot-1')));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(await waitForHeroTitle(tester, frameTitle), isTrue);
    expect(heroTitleParagraph(tester, frameTitle).didExceedMaxLines, isFalse,
        reason: '"The Cuckoo\'s Fiancee" must never read "Fian…"');
    expect(heroTitleFontSize(tester, frameTitle), 19);

    // Tap dot 3: 28-char title, also untruncated.
    await tester.tap(find.byKey(const ValueKey('hero-dot-2')));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(await waitForHeroTitle(tester, midTitle), isTrue);
    expect(heroTitleParagraph(tester, midTitle).didExceedMaxLines, isFalse);
    expect(heroTitleFontSize(tester, midTitle), 19);

    await expectLater(
      find.byType(HomeScreen),
      matchesGoldenFile('goldens/v149_hero_slider.png'),
    );
    // Flush pending Entrance delay timers before the test ends
    // (the framework fails a test that ends with timers pending).
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 300));
    }
    await settleProbes(tester);
    store.dispose();
  }, timeout: const Timeout(Duration(minutes: 3)));

  testWidgets('loading state is a branded placeholder, never a blank void',
      (tester) async {
    final gate = Completer<void>();
    final safe = _V149Source(
      key: 'manhuahot',
      origin: 'https://manhuahot.com',
      isAdult: false,
      items: [_item('shield-hero', 'Gated Hero One')],
      gate: gate,
    );
    final adult = _V149Source(
      key: 'hentaifox',
      origin: 'https://hentaifox.com',
      isAdult: true,
      items: [],
      gate: gate,
    );
    final store = _V149CatalogStore(safeSource: safe, adultSource: adult);
    await store.init();
    await settleProbes(tester);

    await pumpHome(tester, store);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 200));

    // Catalog still gated: the hero area must read as intentional
    // loading — FEATURED eyebrow, logo, loading line — never a bare
    // dark rectangle.
    expect(find.text('Loading featured titles…'), findsOneWidget);
    expect(find.text('FEATURED'), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (w) => w is Image && w.image is AssetImage,
      ),
      findsOneWidget,
      reason: 'loading hero shows the logo, not an empty box',
    );
    expect(find.byType(PageView), findsNothing,
        reason: 'no slider until data loads');
    expect(find.text('Gated Hero One'), findsNothing);

    // Golden of the loading placeholder — view it: branded panel +
    // logo + FEATURED + shimmer bars, never a blank dark rectangle.
    await expectLater(
      find.byType(HomeScreen),
      matchesGoldenFile('goldens/v149_hero_loading.png'),
    );

    // Let the catalog through: hero appears with title + Read-now.
    gate.complete();
    expect(await waitForHeroTitle(tester, 'Gated Hero One'), isTrue);
    expect(find.text('Loading featured titles…'), findsNothing);
    expect(find.text('Read Now'), findsWidgets);
    expect(tester.takeException(), isNull);
    // Flush pending Entrance delay timers before the test ends.
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 300));
    }
    await settleProbes(tester);
    store.dispose();
  }, timeout: const Timeout(Duration(minutes: 3)));

  testWidgets('per-mode cache returns instantly on switch-back',
      (tester) async {
    final safeGate = Completer<void>()..complete();
    final adultGate = Completer<void>();
    final safe = _V149Source(
      key: 'manhuahot',
      origin: 'https://manhuahot.com',
      isAdult: false,
      items: [_item('safe-one', 'Safe Hero One')],
      gate: safeGate,
    );
    final adult = _V149Source(
      key: 'hentaifox',
      origin: 'https://hentaifox.com',
      isAdult: true,
      items: [_item('adult-one', 'Adult Hero One')],
      gate: adultGate,
    );
    final store = _V149CatalogStore(safeSource: safe, adultSource: adult);
    await store.init();
    await settleProbes(tester);

    await pumpHome(tester, store);
    expect(await waitForHeroTitle(tester, 'Safe Hero One'), isTrue,
        reason: 'safe mode loads first');

    // Switch to adult with its gate CLOSED: no cache yet, so the load
    // must wait for the network — adult title absent, no crash.
    await store.setMode(ContentMode.adult);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Adult Hero One'), findsNothing,
        reason: 'uncached mode waits for its fetch');
    expect(tester.takeException(), isNull);

    // Open the adult gate: adult titles load and are cached.
    adultGate.complete();
    expect(await waitForHeroTitle(tester, 'Adult Hero One'), isTrue);

    // Switch BACK to safe with the safe gate CLOSED again: if Home
    // re-fetched, the titles could not appear — the cache must
    // restore them instantly with no skeleton.
    safe.gate = Completer<void>();
    await store.setMode(ContentMode.safe);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Safe Hero One'), findsWidgets,
        reason: 'switch-back restores cached safe titles instantly');
    expect(find.text('Loading featured titles…'), findsNothing,
        reason: 'no skeleton on a cached switch-back');
    expect(find.text('Adult Hero One'), findsNothing,
        reason: 'safe mode shows only safe titles');
    expect(tester.takeException(), isNull);

    // The REAL mode-switch path in main.dart REMOUNTS HomeScreen
    // (key includes the adult flag). A fresh HomeScreen with the
    // safe gate still closed must restore from the static cache too.
    await pumpHome(tester, store);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Safe Hero One'), findsWidgets,
        reason: 'remounted Home restores cached titles instantly');
    expect(find.text('Loading featured titles…'), findsNothing);
    expect(tester.takeException(), isNull);

    // Let the pending silent refresh finish so the test ends clean.
    safe.gate.complete();
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(find.text('Safe Hero One'), findsWidgets);
    await settleProbes(tester);
    store.dispose();
  }, timeout: const Timeout(Duration(minutes: 3)));

  testWidgets(
      'slide with an empty cover shows its title exactly once (no ghost)',
      (tester) async {
    // GATE (v1.4.9): the redesigned slide's placeholder used to repeat
    // the title + meta at the bottom, under the slide's own bottom
    // content. Both columns are bottom-anchored with different
    // heights, so the placeholder's title showed as a dim grey ghost
    // under the real title, clipped by the Read-now pill (the "One
    // Piece" ghost in the audit renders). The placeholder is now
    // background-only (logo + shimmer); the title comes only from the
    // slide's own bottom content. This test fails on the old code
    // (two title Texts inside the PageView) and passes on the fix.
    final safe = _V149Source(
      key: 'manhuahot',
      origin: 'https://manhuahot.com',
      isAdult: false,
      items: [
        ListItem(
          url: 'https://manhuahot.com/manga/ghost-one/',
          title: 'Ghost Title One',
          coverUrl: '',
          status: 'Ongoing',
          genres: ['Action'],
        ),
      ],
    );
    final adult = _V149Source(
      key: 'hentaifox',
      origin: 'https://hentaifox.com',
      isAdult: true,
      items: [],
    );
    final store = _V149CatalogStore(safeSource: safe, adultSource: adult);
    await store.init();
    await settleProbes(tester);

    await pumpHome(tester, store);
    expect(await waitForHeroTitle(tester, 'Ghost Title One'), isTrue,
        reason: 'hero title loads even with no cover');

    // Scoped to the PageView: the same title also appears in the
    // Popular/Latest rows below, so only the in-hero count proves
    // "exactly once".
    expect(
      find.descendant(
        of: find.byType(PageView),
        matching: find.text('Ghost Title One'),
      ),
      findsOneWidget,
      reason: 'hero title must appear exactly once — no placeholder ghost',
    );
    expect(find.text('Read Now'), findsWidgets);
    expect(tester.takeException(), isNull);
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 300));
    }
    await settleProbes(tester);
    store.dispose();
  }, timeout: const Timeout(Duration(minutes: 3)));
}
