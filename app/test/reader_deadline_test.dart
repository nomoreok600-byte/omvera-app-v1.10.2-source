// Reader deadline tests (v1.4.8).
//
// User report (2026-11-10): "chapter is still stuck at skeleton
// loading" for Academy's Genius Swordmaster (MangaKatana — verified
// live 2026-11-10: detail
// https://mangakatana.com/manga/academys-genius-swordmaster.27048,
// chapter 1 HTML ~62 KB, page images ~175 KB on i1.mangakatana.com).
//
// What v1.4.7 already bounds (proven by
// test/reader_load_timeout_test.dart): the CHAPTER load —
// _loadChapter's 60 s deadline turns a stalled catalog fetch into
// the error state with Retry. What it does NOT bound is the PAGE
// image once its download has started:
//
// - Zero bytes: the 30 s stall tile (ReaderPageImage, v1.4.7 F-5)
//   covers it — in both modes.
// - First chunk arrives, then the download stalls: _onChunk CANCELS
//   the stall timer on the first chunk, so from then on NO deadline
//   applies at UI level. The slot shows a frozen progress pill
//   ("Downloading… 50%") with no Retry until the fetcher itself
//   gives up — 3 attempts x (30 s connect / 60 s stall) + backoffs,
//   minutes on a dead connection. On the user's 0.3–1.4 KB/s link a
//   page that stops mid-download reads as "stuck at skeleton" for
//   minutes, with nothing to tap.
//
// The fix (lib/screens/reader.dart): the stall timer is RE-ARMED on
// every chunk instead of cancelled — 30 s with no frame AND no newly
// received bytes shows the same "taking too long — Retry page" tile
// (a late frame still replaces it; Retry restarts the page fetch).
// A download that keeps trickling (chunks inside the budget) never
// sees the tile.
//
// What this verifies, with a fake Katana source returning one page
// URL and a scripted streaming image client (no live network):
// 1. Paged mode, zero bytes: the stall tile appears with Retry.
// 2. Webtoon mode, trickle-then-stall: the stall tile appears with
//    Retry (FAILS before the fix: frozen progress pill, no Retry).
// 3. Paged mode, trickle-then-stall: same as (2).
// 4. A page that keeps trickling (a chunk every 10 s) never shows
//    the tile — the deadline is on NO PROGRESS, not on wall time.
// 5. Retry on the stall tile restarts the page fetch (a second
//    request reaches the server) and the tile comes back if the
//    restarted fetch stalls too.
//
// Harness mirrors test/reader_slow_connection_test.dart (fake path
// provider so DownloadManager + the image disk cache live in a temp
// dir, fake wakelock, mocked secure-storage channel) and
// test/reader_load_timeout_test.dart (fake catalog source).
//
// Run with: flutter test test/reader_deadline_test.dart
import 'dart:async';
import 'dart:convert';
import 'dart:io';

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

// ---------------------------------------------------------------------------
// Fakes
// ---------------------------------------------------------------------------

/// 1x1 transparent PNG (the same bytes MockClient.pngResponse serves).
final Uint8List kTinyPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDw'
  'AEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

/// Fake path provider so DownloadManager + the image disk cache live
/// in a temp dir.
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

/// A Katana source whose chapterPages returns one fixed page URL.
/// The reported title's shape: Academy's Genius Swordmaster, Katana.
class _PagesSource implements SourceClient {
  _PagesSource(this.pageUrls);

  final List<String> pageUrls;

  @override
  String get key => 'katana';
  @override
  String get origin => 'https://mangakatana.com';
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
  Future<MangaDetail> detail(String detailUrl) async =>
      throw UnimplementedError();
  @override
  Future<List<String>> chapterPages(String chapterUrl, String mangaUrl) =>
      Future.value(pageUrls);
}

/// AppStore whose catalog is the fixed-pages fake.
class _PagesStore extends AppStore {
  final CatalogService _fake;

  _PagesStore(List<String> urls)
      : _fake = CatalogService(
          safeSources: [_PagesSource(urls)],
          adultSources: [_PagesSource(urls)],
        );

  @override
  CatalogService get catalog => _fake;
}

/// Scripted streaming image client. Each request gets a fresh
/// single-subscription chunk stream; the test drives it by hand:
/// add chunks to trickle, leave it alone to stall, close it to end.
class _TrickleFake {
  final List<(String url, StreamController<List<int>> ctrl)> pairs = [];

  MockClient get client => MockClient.streaming((request, _) async {
        final ctrl = StreamController<List<int>>();
        pairs.add((request.url.toString(), ctrl));
        return http.StreamedResponse(ctrl.stream, 200,
            contentLength: kTinyPng.length, request: request);
      });

  StreamController<List<int>> ctrlFor(String url) => pairs
      .firstWhere((p) => p.$1 == url, orElse: () => throw StateError(
          'no request yet for $url (${pairs.length} requests seen)'))
      .$2;

  /// Bytes already sent on each controller, so [finishAndDispose]
  /// can complete a fetch with exactly its remaining bytes (valid
  /// image) instead of re-sending the whole file after a prefix
  /// (corrupt bytes -> a decode error the framework reports).
  final Map<StreamController<List<int>>, int> sent = {};

  void send(StreamController<List<int>> ctrl, List<int> bytes) {
    sent[ctrl] = (sent[ctrl] ?? 0) + bytes.length;
    ctrl.add(bytes);
  }

  int requestsFor(String url) =>
      pairs.where((p) => p.$1 == url).length;
}

void main() {
  late Directory tmpDocs;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    // flutter_secure_storage has no platform implementation in tests:
    // an unmocked read NEVER completes in tests — and AppStore.init()
    // hangs forever without this mock.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null,
    );
    WakelockPlusPlatformInterface.instance = _FakeWakelock();
    tmpDocs = await Directory.systemTemp.createTemp('xcomix-deadline-');
    PathProviderPlatform.instance = _FakePathProvider(tmpDocs.path);
  });

  tearDown(() {
    ImageScraper.instance.testClient = null;
  });

  /// Unique Katana token-image URL per test: the ImageScraper
  /// singleton's memory/disk caches and Flutter's image cache
  /// persist across tests in this file, so a reused URL would serve
  /// stale bytes.
  String pageUrl(String tag) =>
      'https://i1.mangakatana.com/token/deadline-test/$tag/0.jpg';

  /// Let the real DNS probe from AppStore.init()'s connectivity check
  /// finish (it cancels its 5s timeout timer). Call after init and
  /// again before disposing the store at the end of a widget test —
  /// a pending timer fails the test at teardown.
  Future<void> settleProbes(WidgetTester tester) async {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
  }

  /// Pump the real ReaderScreen for chapter 1 of Academy's Genius
  /// Swordmaster (Katana) with [fake] serving the page image, and
  /// wait until the chapter has loaded (progress row "1 / 1") and
  /// the page fetch has reached the fake. Returns the page URL and
  /// the store (the caller must [finishAndDispose] it: the store
  /// owns a periodic view-event timer, and the stalled fetch owns a
  /// stall timer — both fail the test at teardown if left pending).
  Future<({String url, AppStore store})> pumpReader(
    WidgetTester tester,
    _TrickleFake fake, {
    required bool paged,
    required String tag,
  }) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.runAsync(() async {
      await DownloadManager.instance.init();
    });

    final url = pageUrl(tag);
    ImageScraper.instance.testClient = fake.client;
    final store = _PagesStore([url]);
    await store.init();
    await settleProbes(tester);
    final prefs = await SharedPreferences.getInstance();
    if (paged) {
      await prefs.setString('xcomix_reader_mode', 'paged');
    } else {
      await prefs.remove('xcomix_reader_mode');
    }
    final manga = makeManga(
      source: 'katana',
      sourceUrl:
          'https://mangakatana.com/manga/academys-genius-swordmaster.27048',
      title: "Academy's Genius Swordmaster",
      isAdult: false,
    );
    final chapter = Chapter(
      // Unique per test: ReaderScreen's in-memory _pagesCache is
      // keyed by chapter id, so a reused id would serve test 1's
      // page URLs (already cached) to every later test and the page
      // fetch under test would never reach the fake.
      id: 'https://mangakatana.com/manga/academys-genius-swordmaster.27048/c1-$tag',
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
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    // Chapter loaded: the bottom progress row reads "1 / 1".
    var loaded = false;
    for (var i = 0; i < 20 && !loaded; i++) {
      await tester.pump(const Duration(milliseconds: 300));
      loaded = find.text('1 / 1').evaluate().isNotEmpty;
    }
    expect(loaded, isTrue,
        reason: 'the chapter itself must load before the page '
            'stall is under test');
    // Page fetch started: the fake has seen the request. Real async
    // interleaved with pumps — a plain runAsync block alone strands
    // the fetch's first disk-cache lookup.
    for (var i = 0; i < 50 && fake.pairs.isEmpty; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
    }
    expect(fake.pairs, isNotEmpty,
        reason: 'the page fetch must have started');
    return (url: url, store: store);
  }

  /// End-of-test cleanup: finish every in-flight fetch for [url]
  /// with exactly its remaining bytes (a valid image) + close, so
  /// no scraper stall timer is left pending and no retry attempt
  /// starts, then settle the DNS probe and dispose the store
  /// (cancels its periodic view-event timer).
  ///
  /// Loops until quiet: a fetch orphaned by a page Retry keeps its
  /// own stall budget, so its next attempt can surface a NEW request
  /// after the first controllers are finished — the loop completes
  /// those too instead of assuming one round is enough.
  Future<void> finishAndDispose(
    WidgetTester tester,
    _TrickleFake fake,
    String url,
    AppStore store,
  ) async {
    for (var round = 0; round < 8; round++) {
      var completed = 0;
      for (final (_, ctrl)
          in fake.pairs.where((p) => p.$1 == url).toList()) {
        if (!ctrl.isClosed) {
          completed++;
          final already =
              (fake.sent[ctrl] ?? 0).clamp(0, kTinyPng.length);
          await tester.runAsync(() async {
            ctrl.add(kTinyPng.sublist(already));
            await ctrl.close();
            await Future<void>.delayed(const Duration(milliseconds: 100));
          });
        }
      }
      // Let an orphaned retry attempt surface its next request: a
      // full second of fake time per round, so a pending 1 s
      // between-attempts backoff fires inside the loop (a 200 ms
      // pump would leave it pending at teardown).
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 200)));
      await tester.pump(const Duration(seconds: 1));
      final open =
          fake.pairs.where((p) => p.$1 == url && !p.$2.isClosed).length;
      if (completed == 0 && open == 0) break;
    }
    await settleProbes(tester);
    store.dispose();
  }

  /// Advance fake time in 1 s steps (timers fire in order).
  Future<void> pumpSeconds(WidgetTester tester, int seconds) async {
    for (var i = 0; i < seconds; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
  }

  testWidgets('paged mode: a page that sends zero bytes shows the '
      'stall tile with Retry', (tester) async {
    final fake = _TrickleFake();
    final (:url, :store) = await pumpReader(tester, fake,
        paged: true, tag: 'paged-zero-bytes');
    expect(fake.requestsFor(url), 1);
    // No chunks: plain shimmer only, no tile yet.
    await pumpSeconds(tester, 10);
    expect(find.textContaining('taking too long'), findsNothing);
    expect(find.text('Retry page'), findsNothing);
    // Past the 30 s stall budget the tile appears with Retry.
    await pumpSeconds(tester, 25);
    expect(find.textContaining('Page 1 is taking too long'),
        findsOneWidget);
    expect(find.text('Retry page'), findsOneWidget);
    expect(find.textContaining('No part of the page has arrived yet'),
        findsOneWidget);
    await finishAndDispose(tester, fake, url, store);
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('webtoon mode: a page that trickles once then stalls '
      'shows the stall tile with Retry', (tester) async {
    final fake = _TrickleFake();
    final (:url, :store) = await pumpReader(tester, fake,
        paged: false, tag: 'webtoon-trickle-stall');
    // First half of the page trickles in: the progress pill shows.
    final half = kTinyPng.length ~/ 2;
    await tester.runAsync(() async {
      fake.send(fake.ctrlFor(url), kTinyPng.sublist(0, half));
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pump();
    expect(find.textContaining('Downloading'), findsOneWidget);
    expect(find.textContaining('taking too long'), findsNothing);
    // Then nothing arrives for 35 s: before the fix the pill sat
    // frozen forever with no Retry (the first chunk cancelled the
    // stall timer). Now the no-progress budget fires the tile.
    await pumpSeconds(tester, 35);
    expect(find.textContaining('Page 1 is taking too long'),
        findsOneWidget);
    expect(find.text('Retry page'), findsOneWidget);
    // The tile says the download stalled, not that nothing arrived.
    expect(find.textContaining('The download has stalled'), findsOneWidget);
    expect(find.textContaining('No part of the page has arrived yet'),
        findsNothing);
    await finishAndDispose(tester, fake, url, store);
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('paged mode: a page that trickles once then stalls '
      'shows the stall tile with Retry', (tester) async {
    final fake = _TrickleFake();
    final (:url, :store) = await pumpReader(tester, fake,
        paged: true, tag: 'paged-trickle-stall');
    final half = kTinyPng.length ~/ 2;
    await tester.runAsync(() async {
      fake.send(fake.ctrlFor(url), kTinyPng.sublist(0, half));
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pump();
    expect(find.textContaining('Downloading'), findsOneWidget);
    await pumpSeconds(tester, 35);
    expect(find.textContaining('Page 1 is taking too long'),
        findsOneWidget);
    expect(find.text('Retry page'), findsOneWidget);
    await finishAndDispose(tester, fake, url, store);
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('a page that keeps trickling never shows the stall '
      'tile', (tester) async {
    final fake = _TrickleFake();
    final (:url, :store) = await pumpReader(tester, fake,
        paged: false, tag: 'steady-trickle');
    // A 7-byte chunk every 10 s — inside the 30 s no-progress
    // budget, so the deadline must never fire even over a minute.
    // (The stream stays open, so no frame ever arrives either.)
    for (var step = 0; step < 6; step++) {
      await tester.runAsync(() async {
        fake.send(fake.ctrlFor(url),
            kTinyPng.sublist(step * 7, step * 7 + 7));
        await Future<void>.delayed(const Duration(milliseconds: 200));
      });
      await tester.pump();
      expect(find.textContaining('Downloading'), findsOneWidget);
      expect(find.textContaining('taking too long'), findsNothing,
          reason: 'a live trickle must not trip the stall tile '
              'after ${step * 10} s');
      await pumpSeconds(tester, 10);
    }
    expect(find.textContaining('taking too long'), findsNothing);
    expect(find.textContaining('Downloading'), findsOneWidget);
    await finishAndDispose(tester, fake, url, store);
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('Retry on the stall tile restarts the page fetch',
      (tester) async {
    final fake = _TrickleFake();
    final (:url, :store) = await pumpReader(tester, fake,
        paged: false, tag: 'retry-restarts-fetch');
    await pumpSeconds(tester, 35);
    expect(find.textContaining('Page 1 is taking too long'),
        findsOneWidget);
    expect(fake.requestsFor(url), 1);
    await tester.tap(find.text('Retry page'));
    await tester.pump();
    // Remount: fresh shimmer, no tile — and a second fetch reaches
    // the server (the retry is a real restart, not a re-show).
    expect(find.textContaining('taking too long'), findsNothing);
    for (var i = 0; i < 50 && fake.requestsFor(url) < 2; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
    }
    expect(fake.requestsFor(url), 2,
        reason: 'Retry must re-fetch the page from the network');
    // The restarted fetch stalls too: the tile comes back instead
    // of freezing on shimmer.
    await pumpSeconds(tester, 35);
    expect(find.textContaining('Page 1 is taking too long'),
        findsOneWidget);
    await finishAndDispose(tester, fake, url, store);
  }, timeout: const Timeout(Duration(minutes: 2)));
}
