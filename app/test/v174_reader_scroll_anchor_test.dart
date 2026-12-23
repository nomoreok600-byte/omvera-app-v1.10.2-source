// v1.7.4 — Reader scroll anchor: resolving pages above the viewport
// must never move the page being read.
//
// USER REPORT (2026-12-03 ~01:53): "the chapter reader has one small
// problem in middle of the reading it suddenly goes up to old page's
// and ruins the experience."
//
// ROOT CAUSE: a webtoon slot reserves the 2:3 placeholder height
// (585px at 390 wide) until its first frame decodes, then resizes
// ONCE to the page's true aspect. A page above the viewport that
// decodes late shifts every page below it by the height delta while
// the scroll offset stays fixed — a tall page growing there shoves
// the page being read down out of view, so the viewport lands on
// older pages. The v1.4.3 trade-off doc claimed this was "almost
// always invisible" because the precache decodes pages before the
// user reaches them — but on the user's ~1 KB/s connection each
// page takes minutes to decode, so the pages above him decode LONG
// after he scrolled past them. Paged mode is immune (every slot is
// the full viewport); this is webtoon-only.
//
// THE FIX (reader._onPageAspectKnown): when a page learns its true
// aspect, the scroll offset moves by the fraction of that page
// above the viewport top, times the height delta — the full delta
// for a page entirely above the viewport, a proportional share for
// a page the viewport top sits inside (the image rescales with its
// box, so the same fraction of the image must stay at the top). A
// full-delta jump on a straddling page would shove the view back
// onto the previous page: the very bug this fixes.
//
// What these tests lock in (10 pages, 390 wide, 2:3 placeholders):
//  1. entirely above: open at the top of page 6 (offset 2925) with
//     pages 4-5 still loading; page 5 resolves TALL (585 -> 780,
//     +195) and the offset follows to 3120; page 4 resolves WIDE
//     (585 -> 390, -195) and the offset follows back to 2925.
//     Without the fix the offset stays 2925 while page 6's top
//     moves, and the viewport shows older pages.
//  2. straddling: open 160px into page 5 (offset 2500); page 5
//     resolves TALL (+195) and the offset moves by the fraction
//     above the viewport top only: 195 * 160/585 = +53.3, to
//     2553.3 — not the full +195 (which would show the previous
//     page) and not 0 (which would show an earlier part of the
//     same page). Then page 4 (entirely above) resolves WIDE and
//     the offset follows by the full -195, to 2358.3.
//
// TEST-ENV NOTES (each earned by a failed run — do not "simplify"
// these away):
//  - The slots' image fetches start during pumpWidget (fake-async
//    zone), where ImageScraper's cache-dir real-IO awaits never
//    complete — so the fetcher's cache dir is primed first with a
//    warmup fetchImage inside runAsync (real time). The warmup URL
//    answers DIRECTLY from the MockClient: awaiting a fake-zone
//    completer inside runAsync stalls ~10s (cross-zone handoff)
//    and trips a TimeoutException.
//  - Every uncontrolled page answers a 2:3 PNG (the placeholder
//    aspect): those pages decode to their reserved height, so they
//    never shift the geometry — and no fetch is left pending (a
//    hung fetch's 30s connect timer stays pending at teardown and
//    fails the test in _verifyInvariants).
//  - The decode chain crosses the fake/real zone boundary several
//    times (MockClient future -> fetch -> decode -> listener ->
//    post-frame), so the wait loop alternates runAsync (real time)
//    with pump (fake time): pumps alone never finish it, runAsync
//    alone never flushes the fake-zone microtasks.
//  - Each test uses its own URL tag AND chapter id: the image
//    fetcher's memory/disk caches and the reader's file-static
//    _pagesCache both survive across tests in one process, so
//    reusing URLs or chapter ids would leak test 1's decoded
//    pages into test 2.
//
// Run with: flutter test test/v174_reader_scroll_anchor_test.dart
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus_platform_interface/wakelock_plus_platform_interface.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/downloads.dart';
import 'package:xcomix/image_scraper.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/reader.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

/// Ten pages at the 2:3 placeholder height (390 wide -> 585 tall):
/// page 6's top sits at 5 * 585 = 2925.
const _pageCount = 10;
const _placeholderHeight = 585.0;
const _page6Top = 5 * _placeholderHeight;

/// Straddling open: 160px into page 5 (which spans 2340-2925).
const _straddleOffset = 2500.0;
const _straddleIntoPage = 160.0;

/// Expected offset after page 5 (above the viewport) grows +195
/// while the viewport top sits 160/585 into it: 2500 + 195*160/585.
const _straddleExpected = _straddleOffset + 195 * _straddleIntoPage / _placeholderHeight;

/// After that, page 4 (entirely above) shrinks -195 in full.
const _straddleThenShrink = _straddleExpected - 195;

String _pageUrl(String tag, int page) => 'https://img.test/anchor/$tag/p$page';

/// A PNG of [w]x[h] (aspect w/h) generated in-test, so the decode
/// yields a KNOWN true aspect: tall 400x800 -> 0.5 (grows +195),
/// wide 400x400 -> 1.0 (shrinks -195), default 400x600 -> 2:3
/// (no resize).
Future<Uint8List> _png(int w, int h) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
    ui.Paint()..color = const ui.Color(0xFF880000),
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(w, h);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  return bytes!.buffer.asUint8List();
}

/// Fake source: the chapter's page list resolves at once (10 URLs),
/// so the reader opens on the complete list and the saved-position
/// restore can jump to the seeded offset. Page images come from the
/// MockClient, not from here.
class _FakeAnchorSource implements SourceClient {
  _FakeAnchorSource(this.tag);

  final String tag;

  @override
  String get key => 'manganato';
  @override
  String get origin => 'https://www.manganato.gg';
  @override
  bool get isAdult => false;
  @override
  String get defaultType => 'Manga';

  @override
  Future<List<ListItem>> latest({int page = 1}) async => [];
  @override
  Future<List<ListItem>> popular() async => [];
  @override
  Future<List<ListItem>> completed({int page = 1}) async => [];
  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async => [];
  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async =>
      [];
  @override
  Future<List<Genre>> genreList() async => [];
  @override
  Future<MangaDetail> detail(String detailUrl) async =>
      throw UnimplementedError();
  @override
  Future<List<String>> chapterPages(String chapterUrl, String mangaUrl) async =>
      [for (var i = 1; i <= _pageCount; i++) _pageUrl(tag, i)];
}

class _FakeCatalogStore extends AppStore {
  final CatalogService _fake;
  _FakeCatalogStore(this._fake);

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
  @override
  Future<void> toggle({required bool enable}) async {}

  @override
  Future<bool> get enabled async => false;
}

void main() {
  late Directory tmpDocs;

  setUpAll(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null,
    );
    tmpDocs = await Directory.systemTemp.createTemp('xcomix-v174-anchor-');
    PathProviderPlatform.instance = _FakePathProvider(tmpDocs.path);
    WakelockPlusPlatformInterface.instance = _FakeWakelock();
    await DownloadManager.instance.init();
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
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  tearDown(() {
    ImageScraper.instance.testClient = null;
  });

  /// The reader's ListView scroll offset, read off its controller.
  double scrollOffset(WidgetTester tester) {
    final scrollable = tester.widget<Scrollable>(
      find.byType(Scrollable).first,
    );
    return scrollable.controller!.offset;
  }

  /// Real time for decodes + post-frame callbacks to run, then pump.
  /// (The PNG decode must happen in real time — see the note in
  /// reader_serial_pages_test.dart: a separately-attached listener
  /// never fires for bytes completed in the fake-async zone.)
  Future<void> settle(WidgetTester tester) async {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }

  /// Poll until the offset reaches [expected] (the decode and the
  /// two post-frame hops are async). Each iteration gives the
  /// fetch/decode chain a real-time window (runAsync) AND a pump:
  /// the chain crosses the fake/real zone boundary several times,
  /// so pumps alone never finish it and runAsync alone never
  /// flushes the fake-zone microtasks.
  Future<void> waitForOffset(
      WidgetTester tester, double expected) async {
    for (var i = 0; i < 20; i++) {
      if ((scrollOffset(tester) - expected).abs() < 0.5) return;
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 200));
      });
      await tester.pump(const Duration(milliseconds: 100));
    }
    fail('offset never reached $expected (now ${scrollOffset(tester)})');
  }

  /// Release one page's image bytes the way reader_serial_pages
  /// does: complete the fetch inside runAsync (real time, so the
  /// codec actually runs) with a real delay for the decode, then
  /// pump until the offset follows.
  Future<void> releasePage(
    WidgetTester tester,
    Completer<http.Response> completer,
    Uint8List bytes,
    double expectedOffset,
  ) async {
    await tester.runAsync(() async {
      completer.complete(
        http.Response.bytes(bytes, 200,
            headers: {'content-type': 'image/png'}),
      );
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await waitForOffset(tester, expectedOffset);
  }

  /// Open the reader on a 10-page chapter at [seedPosition], with
  /// pages 4-5 held pending behind controlled completers and every
  /// other page answering a 2:3 PNG at once. Returns the store, the
  /// completers, and the default (2:3) PNG bytes for drains.
  Future<({
    AppStore store,
    Map<String, Completer<http.Response>> completers,
    Uint8List defaultPng,
  })> openReader(
    WidgetTester tester,
    String tag,
    double seedPosition,
  ) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final manga = Manga(
      id: 'manganato--anchor-test-$tag',
      slug: 'anchor-test-$tag',
      title: 'Anchor Test',
      coverUrl: '',
      status: '',
      type: '',
      isAdult: false,
      source: 'manganato',
      sourceUrl: 'https://www.manganato.gg/manga/anchor-test-$tag',
    );
    final chapter = Chapter(
      id: 'https://www.manganato.gg/manga/anchor-test-$tag/chapter-1',
      mangaId: manga.id,
      number: '1',
      title: '',
    );

    final fakeSource = _FakeAnchorSource(tag);
    final catalog = CatalogService(
      safeSources: [fakeSource],
      adultSources: [fakeSource],
    );
    final store = _FakeCatalogStore(catalog);
    await store.init();
    await store.savePosition(chapter.id, seedPosition);

    // Only pages 4-5 get completers: a completer left pending for
    // an uncontrolled page leaves its fetch hanging and its 30s
    // connect timer pending at teardown, which fails the test in
    // _verifyInvariants.
    final completers = <String, Completer<http.Response>>{
      _pageUrl(tag, 4): Completer<http.Response>(),
      _pageUrl(tag, 5): Completer<http.Response>(),
    };
    final defaultPng = await tester.runAsync(() => _png(400, 600));
    final warmupBytes = await tester.runAsync(() => _png(10, 10));
    ImageScraper.instance.testClient = MockClient((request) async {
      final url = request.url.toString();
      // The warmup answers directly (no completer): awaiting a
      // fake-zone completer inside runAsync stalls ~10s.
      if (url == 'https://img.test/warmup') {
        return http.Response.bytes(warmupBytes!, 200,
            headers: {'content-type': 'image/png'});
      }
      final pending = completers[url];
      if (pending != null) return pending.future;
      return http.Response.bytes(defaultPng!, 200,
          headers: {'content-type': 'image/png'});
    });

    // Warm up the image fetcher's cache dir INSIDE runAsync (real
    // time): the slots' fetchImage calls start during pumpWidget
    // (fake-async zone), where the cache dir's real-IO awaits never
    // complete — priming it here means those calls skip straight to
    // the MockClient. The warmup URL's bytes are never used.
    await tester.runAsync(() async {
      await ImageScraper.instance.fetchImage('https://img.test/warmup');
    });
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
            allChapters: [chapter],
          ),
        ),
      ),
    );
    // Let the chapter open and the saved position restore.
    await settle(tester);
    await settle(tester);
    await settle(tester);
    await settle(tester);
    await settle(tester);
    expect(scrollOffset(tester), closeTo(seedPosition, 0.5),
        reason: 'the reader must open at the seeded offset');
    return (
      store: store,
      completers: completers,
      defaultPng: defaultPng!,
    );
  }

  Future<void> endTest(WidgetTester tester, AppStore store) async {
    await tester.pumpWidget(const SizedBox.shrink());
    store.dispose();
  }

  testWidgets('resolving pages above the viewport never moves the '
      'page being read', (tester) async {
    final opened = await openReader(tester, 'a', _page6Top);

    // Page images are generated in real time (see settle): a
    // generated PNG completed in the fake-async zone never decodes.
    final tall = await tester.runAsync(() => _png(400, 800));
    final wide = await tester.runAsync(() => _png(400, 400));

    // Page 5 (directly above the viewport) resolves TALL: its slot
    // grows 585 -> 780 (+195), so page 6's top moves to 3120. The
    // offset must follow it exactly — the viewport still shows
    // page 6's top, not the bottom of page 5.
    await releasePage(
        tester, opened.completers[_pageUrl('a', 5)]!, tall!, _page6Top + 195);
    expect(scrollOffset(tester), closeTo(_page6Top + 195, 0.5));

    // Page 4 (also above the viewport) resolves WIDE: its slot
    // shrinks 585 -> 390 (-195), so page 6's top moves back to
    // 2925. The offset must follow it back down.
    await releasePage(
        tester, opened.completers[_pageUrl('a', 4)]!, wide!, _page6Top);
    expect(scrollOffset(tester), closeTo(_page6Top, 0.5));

    await endTest(tester, opened.store);
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('a page the viewport top sits inside moves the offset '
      'by its above-the-fold fraction only', (tester) async {
    final opened = await openReader(tester, 'b', _straddleOffset);

    final tall = await tester.runAsync(() => _png(400, 800));
    final wide = await tester.runAsync(() => _png(400, 400));

    // Page 5 straddles the viewport top (160px of its 585px above
    // the fold) and resolves TALL (+195): the offset must move by
    // the fraction above the fold only (195 * 160/585 = +53.3).
    // The full +195 would shove the view back onto page 4; 0 would
    // leave it showing an earlier part of page 5.
    await releasePage(tester, opened.completers[_pageUrl('b', 5)]!, tall!,
        _straddleExpected);
    expect(scrollOffset(tester), closeTo(_straddleExpected, 0.5));

    // Page 4 is entirely above the viewport now, so its WIDE
    // resolve (-195) moves the offset by the full delta.
    await releasePage(tester, opened.completers[_pageUrl('b', 4)]!, wide!,
        _straddleThenShrink);
    expect(scrollOffset(tester), closeTo(_straddleThenShrink, 0.5));

    await endTest(tester, opened.store);
  }, timeout: const Timeout(Duration(minutes: 2)));
}
