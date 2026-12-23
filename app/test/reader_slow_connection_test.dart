// Reader slow-connection page loading (v1.4.4).
//
// User report (2026-11-09): "Page 11 failed to load" while the phone's
// connection read 0.90 KB/s (earlier reports: 0.50 KB/s, 17.2 KB/s).
// A 139 KB page needs ~2.5 minutes at 0.90 KB/s, so it could NEVER
// finish inside the old 20 s per-attempt timeout — and "Retry page"
// just failed the same way again.
//
// The fix, in lib/image_scraper.dart + lib/screens/reader.dart:
// - the fetch is STREAMED (client.send + body chunks), bounded by
//   ACTIVITY not total time: 30 s connect+headers, 60 s with zero
//   bytes (stall), 15 min per attempt; 3 attempts, 1 s / 2 s backoff;
// - attempts 2-3 RESUME with Range from the bytes already received;
// - a body that ends short of its Content-Length is rejected as
//   truncated (never cached as a corrupt image);
// - the provider forwards real chunk events, and the reader slot
//   shows a progress pill (bar + percent + KB) while the page
//   trickles in;
// - per-page Retry also evicts the scraper's own memory/disk caches,
//   so it re-fetches for real instead of re-showing a cached failure.
//
// No live network is used here: _fetchNetwork is exercised through
// MockClient.streaming injected via the @visibleForTesting hook
// (Cronet is never built in tests), and the reader through the real
// ReaderScreen / ReaderPageImage widgets with a fake source.
//
// Run with: flutter test test/reader_slow_connection_test.dart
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
import 'package:xcomix/fx.dart';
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
/// Used as the fake page image so widget tests can decode it.
final Uint8List kTinyPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDw'
  'AEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

/// Fake path provider so ImageScraper's disk cache (and
/// DownloadManager) read/write inside a temp dir.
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

/// Scripted streaming fake for _fetchNetwork tests.
///
/// Each request gets a FRESH single-subscription chunk stream (a
/// real server would too — one TCP connection per attempt).
/// [onRequest] decides the response for request number [n] and
/// receives the fresh [StreamController] to drive: add chunks to
/// trickle, leave it alone to stall, close it early to truncate.
class _StreamingFake {
  _StreamingFake(this.onRequest);

  final Future<http.StreamedResponse> Function(
    http.BaseRequest request,
    StreamController<List<int>> chunks,
    int n,
  ) onRequest;

  final List<http.BaseRequest> requests = [];
  final List<StreamController<List<int>>> controllers = [];

  MockClient get client => MockClient.streaming((request, _) async {
        final n = requests.length;
        requests.add(request);
        final controller = StreamController<List<int>>();
        controllers.add(controller);
        return onRequest(request, controller, n);
      });
}

/// A source whose chapterPages returns one fixed Manganato imgs-2
/// page URL (the reported failing chapter's shape).
class _PagesSource implements SourceClient {
  _PagesSource(this.pageUrls);

  final List<String> pageUrls;

  @override
  String get key => 'manganato';
  @override
  String get origin => 'https://www.manganato.gg';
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

void main() {
  late Directory tmpDocs;
  late Duration savedConnect;
  late Duration savedStall;
  late Duration savedAttempt;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    // flutter_secure_storage has no platform implementation in tests:
    // an unmocked read NEVER completes, so AppStore.init() hangs
    // forever without this mock.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null,
    );
    WakelockPlusPlatformInterface.instance = _FakeWakelock();
    tmpDocs = await Directory.systemTemp.createTemp('xcomix-slow-conn-');
    PathProviderPlatform.instance = _FakePathProvider(tmpDocs.path);
  });

  setUp(() {
    savedConnect = ImageScraper.connectTimeout;
    savedStall = ImageScraper.stallTimeout;
    savedAttempt = ImageScraper.attemptTimeout;
  });

  tearDown(() {
    ImageScraper.connectTimeout = savedConnect;
    ImageScraper.stallTimeout = savedStall;
    ImageScraper.attemptTimeout = savedAttempt;
    ImageScraper.instance.testClient = null;
  });

  /// Unique imgs-2 URL per test: the ImageScraper singleton's
  /// memory/disk caches and Flutter's image cache persist across
  /// tests in this file, so a reused URL would serve stale bytes.
  String pageUrl(String tag) =>
      'https://imgs-2.2xstorage.com/slow-test/$tag/1.webp';

  /// Let the real DNS probe from AppStore.init()'s connectivity
  /// check finish (it cancels its 5s timeout timer). Call after
  /// init and again before disposing the store at the end of a
  /// widget test — a pending timer fails the test at teardown.
  Future<void> settleProbes(WidgetTester tester) async {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
  }

  group('Referer proof — the reader path (task 1)', () {
    test('fetch sends the manganato Referer for an imgs-2 chapter '
        'URL, with no Range on the first attempt', () async {
      // The reported failing page: Kekkai Sensen - Back 2 Back ch 1
      // on Manganato, imgs-2 host. Live curl (2026-11-09): no
      // Referer -> 403, Referer https://www.manganato.gg/ -> 200.
      // The reader reaches the network only through
      // ScrapedImageProvider -> fetchImage -> _fetchNetwork, so
      // proving the header here proves the whole reader path.
      const url =
          'https://imgs-2.2xstorage.com/kekkai-sensen-back-2-back/1/1.webp';
      final scraper = ImageScraper.instance;
      String? sentReferer;
      String? sentRange;
      scraper.testClient = MockClient((request) async {
        sentReferer = request.headers['Referer'];
        sentRange = request.headers['Range'];
        return http.Response.bytes(
            Uint8List.fromList([1, 2, 3, 4]), 200,
            request: request);
      });
      final bytes = await scraper.fetchNetworkForTest(url);
      expect(bytes, Uint8List.fromList([1, 2, 3, 4]));
      expect(sentReferer, 'https://www.manganato.gg/',
          reason: 'a missing Referer 403s every Manganato page');
      expect(sentRange, isNull,
          reason: 'the first attempt is a plain GET, not a resume');
    });

    test('fetch sends the manganato Referer for a waitst chapter URL',
        () async {
      const url =
          'https://storage.waitst.com/zin/the-ultimate-shut-in/chapter-1/ch_0_1.jpg';
      final scraper = ImageScraper.instance;
      String? sentReferer;
      scraper.testClient = MockClient((request) async {
        sentReferer = request.headers['Referer'];
        return http.Response.bytes(
            Uint8List.fromList([1, 2, 3, 4]), 200,
            request: request);
      });
      await scraper.fetchNetworkForTest(url);
      expect(sentReferer, 'https://www.manganato.gg/');
    });

    test('imageHeaders: imgs-2 chapter URL gets the manganato Referer',
        () {
      expect(
        imageHeaders(
            'https://imgs-2.2xstorage.com/kekkai-sensen-back-2-back/1/1.webp')
            ['Referer'],
        'https://www.manganato.gg/',
      );
    });
  });

  group('slow-connection fetch (task 2)', () {
    test('a trickling download succeeds and reports progress '
        'continuously', () async {
      // The reported shape, sped up: 100 bytes in 10-byte chunks,
      // one chunk every 20 ms — bytes keep arriving, so no timeout
      // may fire and the fetch must return the whole body with
      // progress reported at every chunk.
      final scraper = ImageScraper.instance;
      final url = pageUrl('trickle');
      final progress = <(int, int?)>[];
      final fake = _StreamingFake((request, chunks, n) async {
        return http.StreamedResponse(chunks.stream, 200,
            contentLength: 100, request: request);
      });
      scraper.testClient = fake.client;
      final fetchFuture = scraper.fetchNetworkForTest(url,
          onProgress: (received, total) => progress.add((received, total)));
      // Wait for the request to reach the fake.
      for (var i = 0; i < 50 && fake.controllers.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(fake.controllers, isNotEmpty,
          reason: 'the fetch must have started');
      for (var i = 0; i < 10; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        fake.controllers.first.add(List.filled(10, i));
      }
      await fake.controllers.first.close();
      final bytes = await fetchFuture;
      expect(bytes.length, 100);
      expect(bytes, List.generate(100, (i) => i ~/ 10));
      expect(progress.length, 10,
          reason: 'one progress report per chunk');
      expect(progress.last, (100, 100));
      for (var i = 1; i < progress.length; i++) {
        expect(progress[i].$1, greaterThanOrEqualTo(progress[i - 1].$1),
            reason: 'progress must never go backwards');
      }
    });

    test('a stall aborts the attempt and the retry RESUMES with '
        'Range instead of restarting', () async {
      // Attempt 1 delivers half the body, then goes silent: the
      // stall budget (shortened here so the test runs in ~1 s)
      // must abort it, and attempt 2 must send Range bytes=50-
      // and append the 206 remainder — a stall at 90% on the real
      // 0.90 KB/s connection costs the remaining 10%, not a fresh
      // full download.
      ImageScraper.stallTimeout = const Duration(milliseconds: 200);
      final scraper = ImageScraper.instance;
      final url = pageUrl('stall-resume');
      final fake = _StreamingFake((request, chunks, n) async {
        if (n == 0) {
          chunks.add(List.generate(50, (i) => i));
          // Never close, never emit again: the stall.
          return http.StreamedResponse(chunks.stream, 200,
              contentLength: 100, request: request);
        }
        expect(request.headers['Range'], 'bytes=50-',
            reason: 'attempt 2 must resume from the 50 bytes '
                'already received');
        chunks.add(List.generate(50, (i) => 50 + i));
        // Fire-and-forget: awaiting close() here would deadlock —
        // close() only completes once a listener consumes the
        // buffered chunk, and nobody listens until this response
        // is returned.
        unawaited(chunks.close());
        return http.StreamedResponse(chunks.stream, 206,
            contentLength: 50,
            request: request,
            headers: {'content-range': 'bytes 50-99/100'});
      });
      scraper.testClient = fake.client;
      final bytes = await scraper.fetchNetworkForTest(url);
      expect(bytes, List.generate(100, (i) => i));
      expect(fake.requests.length, 2);
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('a truncated body is rejected and resumed, not cached '
        'as a corrupt image', () async {
      // Attempt 1 closes after 40 of 100 bytes: the body is short
      // of its Content-Length, so it must NOT be returned (the old
      // code would have cached whatever arrived). Attempt 2
      // resumes the missing 60 bytes.
      final scraper = ImageScraper.instance;
      final url = pageUrl('truncated');
      final fake = _StreamingFake((request, chunks, n) async {
        if (n == 0) {
          chunks.add(List.generate(40, (i) => i));
          unawaited(chunks.close());
          return http.StreamedResponse(chunks.stream, 200,
              contentLength: 100, request: request);
        }
        expect(request.headers['Range'], 'bytes=40-');
        chunks.add(List.generate(60, (i) => 40 + i));
        unawaited(chunks.close());
        return http.StreamedResponse(chunks.stream, 206,
            contentLength: 60,
            request: request,
            headers: {'content-range': 'bytes 40-99/100'});
      });
      scraper.testClient = fake.client;
      final bytes = await scraper.fetchNetworkForTest(url);
      expect(bytes, List.generate(100, (i) => i));
      expect(fake.requests.length, 2);
    });

    test('the per-attempt cap fires while bytes flow, and each '
        'retry resumes further along', () async {
      // A download that trickles forever must not hang one attempt
      // forever: the cap (shortened here) abandons the attempt,
      // and the next attempt resumes from further along — the
      // Range offsets must increase across attempts.
      ImageScraper.attemptTimeout = const Duration(milliseconds: 300);
      final scraper = ImageScraper.instance;
      final url = pageUrl('cap');
      StreamController<List<int>>? current;
      final fake = _StreamingFake((request, chunks, n) async {
        current = chunks;
        final range = request.headers['Range'];
        if (range != null) {
          // A resume the server honours answers 206, not 200: a 200
          // to a Range request makes the scraper discard the bytes
          // it already has (sink.clear), so the resume offsets went
          // backwards across attempts and this assertion was a coin
          // flip (v1.5.2). Content-Range must start at the requested
          // offset, or the scraper restarts from zero.
          final offset = int.parse(range.split('=').last.split('-').first);
          return http.StreamedResponse(chunks.stream, 206,
              contentLength: 100000 - offset,
              request: request,
              headers: {
                'content-range': 'bytes $offset-99999/100000',
              });
        }
        return http.StreamedResponse(chunks.stream, 200,
            contentLength: 100000, request: request);
      });
      scraper.testClient = fake.client;
      final done = Completer<void>();
      final fetchFuture = scraper.fetchNetworkForTest(url);
      unawaited(fetchFuture.then((_) => done.complete(),
          onError: (_) => done.complete()));
      // Keep trickling 10-byte chunks until the fetch gives up
      // (3 capped attempts + 1 s / 2 s backoff ≈ 4 s).
      while (!done.isCompleted) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        final c = current;
        if (c != null && !c.isClosed && c.hasListener) {
          c.add(List.filled(10, 7));
        }
      }
      await expectLater(fetchFuture, throwsA(isA<TimeoutException>()));
      expect(fake.requests.length, 3, reason: '3 attempts, then give up');
      final ranges = fake.requests
          .map((r) => r.headers['Range'])
          .toList();
      expect(ranges[0], isNull, reason: 'attempt 1 is a plain GET');
      expect(ranges[1], isNotNull);
      expect(ranges[2], isNotNull);
      int offset(String? range) =>
          int.parse(range!.split('=').last.split('-').first);
      expect(offset(ranges[2]), greaterThan(offset(ranges[1])),
          reason: 'attempt 3 resumes further along than attempt 2');
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('a fast connection is unchanged: one request, no Range, '
        'no extra delay', () async {
      // The slow-connection machinery must not slow down or
      // re-request a healthy download.
      final scraper = ImageScraper.instance;
      final url = pageUrl('fast');
      var requests = 0;
      scraper.testClient = MockClient((request) async {
        requests++;
        expect(request.headers['Range'], isNull);
        return http.Response.bytes(
            Uint8List.fromList([9, 8, 7]), 200,
            request: request);
      });
      final stopwatch = Stopwatch()..start();
      final bytes = await scraper.fetchNetworkForTest(url);
      stopwatch.stop();
      expect(bytes, Uint8List.fromList([9, 8, 7]));
      expect(requests, 1);
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 5)));
    });
  });

  group('head-of-line (task 4)', () {
    test('one stalled page does not block the pages after it', () async {
      // Two concurrent fetches: A stalls forever, B answers at
      // once. B must complete while A is still pending — the
      // reader precaches 6 pages ahead, and a single slow page
      // must not stall the rest of the chapter.
      ImageScraper.stallTimeout = const Duration(milliseconds: 300);
      final scraper = ImageScraper.instance;
      final urlA = pageUrl('hol-a');
      final urlB = pageUrl('hol-b');
      final fake = _StreamingFake((request, chunks, n) async {
        if (request.url.path.contains('hol-a')) {
          // Never emit, never close: the stall.
          return http.StreamedResponse(chunks.stream, 200,
              contentLength: 100, request: request);
        }
        chunks.add([1, 2, 3, 4]);
        unawaited(chunks.close());
        return http.StreamedResponse(chunks.stream, 200,
            contentLength: 4, request: request);
      });
      scraper.testClient = fake.client;
      final futureA = scraper.fetchNetworkForTest(urlA);
      final futureB = scraper.fetchNetworkForTest(urlB);
      // B answers immediately, while A is still stuck on its
      // first attempt.
      final bytesB =
          await futureB.timeout(const Duration(seconds: 5));
      expect(bytesB, Uint8List.fromList([1, 2, 3, 4]));
      // A must still be pending at this point (it only fails
      // after 3 stall budgets + backoff, ~4 s).
      var aDone = false;
      unawaited(futureA.then((_) => aDone = true,
          onError: (_) => aDone = true));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(aDone, isFalse,
          reason: 'the fast page must not wait for the stalled one');
      // And A eventually fails on its own (a stall, not a hang).
      await expectLater(futureA, throwsA(isA<TimeoutException>()));
    }, timeout: const Timeout(Duration(seconds: 30)));
  });

  group('retry-page cache behaviour (task 3)', () {
    test('a failed fetch does not poison the memory cache', () async {
      // The reported shape: page 11 fails, "Retry page" must
      // re-fetch, not re-show the failure. A failed fetch writes
      // nothing to the caches, so the next fetch goes to the
      // network and can succeed.
      final scraper = ImageScraper.instance;
      final url = pageUrl('no-poison');
      var requests = 0;
      var failFirst = true;
      scraper.testClient = MockClient((request) async {
        requests++;
        if (failFirst) {
          return http.Response('', 500, request: request);
        }
        return http.Response.bytes(
            Uint8List.fromList([5, 6, 7]), 200,
            request: request);
      });
      await expectLater(scraper.fetchImage(url),
          throwsA(isA<HttpException>()));
      expect(requests, 3,
          reason: 'the failed fetch spends its 3 attempts');
      failFirst = false;
      final bytes = await scraper.fetchImage(url);
      expect(bytes, Uint8List.fromList([5, 6, 7]));
      expect(requests, 4,
          reason: 'the retry goes back to the network, not to a '
              'cached failure');
    });

    test('evict() forces the next fetch back to the network', () async {
      // The reader's per-page Retry evicts the scraper caches
      // alongside Flutter's image cache: a fetch that returned
      // the WRONG bytes with a 200 must be re-fetchable.
      final scraper = ImageScraper.instance;
      final url = pageUrl('evict');
      var requests = 0;
      scraper.testClient = MockClient((request) async {
        requests++;
        return http.Response.bytes(
            Uint8List.fromList([1, 1, 1]), 200,
            request: request);
      });
      expect(await scraper.fetchImage(url),
          Uint8List.fromList([1, 1, 1]));
      expect(requests, 1);
      // Second fetch is served from the memory cache: no request.
      expect(await scraper.fetchImage(url),
          Uint8List.fromList([1, 1, 1]));
      expect(requests, 1);
      await scraper.evict(url);
      expect(await scraper.fetchImage(url),
          Uint8List.fromList([1, 1, 1]));
      expect(requests, 2,
          reason: 'after evict, the fetch goes to the network again');
    });
  });

  group('ReaderPageImage — visible progress (task 2c)', () {
    testWidgets('a trickling page shows "Downloading…" with a '
        'percent, then paints when it finishes', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final url = pageUrl('progress-ui');
      final fake = _StreamingFake((request, chunks, n) async {
        return http.StreamedResponse(chunks.stream, 200,
            contentLength: kTinyPng.length, request: request);
      });
      ImageScraper.instance.testClient = fake.client;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 390,
                child: ReaderPageImage(
                  imageProvider: ScrapedImageProvider(url),
                  pageNumber: 11,
                  paged: false,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      // Let the fetch start: real async (disk-cache lookup + send)
      // interleaved with pumps — a plain runAsync block alone
      // strands the fetch's first disk-cache lookup (its
      // continuation only runs on a pump), so the request never
      // reaches the fake.
      for (var i = 0; i < 50 && fake.controllers.isEmpty; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)));
        await tester.pump();
      }
      expect(fake.controllers, isNotEmpty,
          reason: 'the page fetch must have started');
      await tester.pump();
      // No chunks yet: plain shimmer, no progress pill.
      expect(find.byType(ShimmerBox), findsOneWidget);
      expect(find.textContaining('Downloading'), findsNothing);

      // First half of the PNG trickles in: the pill appears with
      // the percent for the bytes so far.
      final half = kTinyPng.length ~/ 2;
      final expectedPercent = half * 100 ~/ kTinyPng.length;
      await tester.runAsync(() async {
        fake.controllers.first.add(kTinyPng.sublist(0, half));
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      await tester.pump();
      expect(find.textContaining('Downloading'), findsOneWidget);
      expect(find.textContaining('$expectedPercent%'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);

      // The rest arrives and the stream closes: the page paints,
      // the progress pill and the shimmer are gone. The decode is
      // real async work, so wait for the shimmer to leave instead
      // of assuming one pump is enough.
      await tester.runAsync(() async {
        fake.controllers.first.add(kTinyPng.sublist(half));
        await fake.controllers.first.close();
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      var painted = false;
      for (var i = 0; i < 20 && !painted; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)));
        await tester.pump();
        painted = find.byType(ShimmerBox).evaluate().isEmpty;
      }
      expect(painted, isTrue,
          reason: 'the page must paint once its bytes arrive');
      expect(find.byType(ShimmerBox), findsNothing);
      expect(find.textContaining('Downloading'), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      // A 1:1 image resizes its 2:3 slot to 390x390 — it loaded.
      expect(tester.getSize(find.byType(ReaderPageImage)),
          const Size(390, 390));
    });
  });

  group('ReaderScreen — per-page Retry re-fetches (task 3)', () {
    testWidgets('"Retry page" in the real reader re-fetches the '
        'failed page from the network', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.runAsync(() async {
        await DownloadManager.instance.init();
      });

      // The reported shape: the page fails (500) on every attempt,
      // then the server answers once Retry is tapped.
      final url = pageUrl('reader-retry');
      var requests = 0;
      ImageScraper.instance.testClient = MockClient((request) async {
        requests++;
        if (requests <= 3) {
          return http.Response('', 500, request: request);
        }
        return http.Response.bytes(kTinyPng, 200, request: request);
      });

      final store = _PagesStore([url]);
      await store.init();
      await settleProbes(tester);
      final manga = makeManga(
        source: 'manganato',
        sourceUrl: 'https://www.manganato.gg/manga/test-title',
        title: 'Test Title',
        isAdult: false,
      );
      final chapter = Chapter(
        id: 'https://www.manganato.gg/manga/test-title/chapter-1',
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
      await tester.pump(const Duration(milliseconds: 200));

      // Wait for the error tile: 3 failed attempts + 1 s / 2 s
      // backoff ≈ 3 s of fake time. Real time is interleaved so
      // the fetch's real-async steps (disk cache, fake client)
      // progress between pumps.
      var failed = false;
      for (var i = 0; i < 30 && !failed; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 200)));
        await tester.pump(const Duration(seconds: 1));
        failed =
            find.text('Page 1 failed to load').evaluate().isNotEmpty;
      }
      expect(failed, isTrue,
          reason: 'the page must fail after its retry budget');
      expect(find.text('Retry page'), findsOneWidget);
      expect(requests, 3,
          reason: 'the first load spends its 3 attempts');

      // The real _retryPage: evict + remount just this page.
      await tester.tap(find.text('Retry page'));
      await tester.pump();
      var loaded = false;
      for (var i = 0; i < 20 && !loaded; i++) {
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 200));
        });
        await tester.pump(const Duration(milliseconds: 200));
        loaded = find.text('Page 1 failed to load').evaluate().isEmpty &&
            find.byType(ShimmerBox).evaluate().isEmpty;
      }
      expect(loaded, isTrue,
          reason: 'Retry page must load the page, not re-show the '
              'cached failure');
      expect(requests, 4,
          reason: 'Retry must make a 4th network request for the page');
      expect(tester.getSize(find.byType(ReaderPageImage)),
          const Size(390, 390),
          reason: 'the 1:1 page image painted at full width');

      await settleProbes(tester);
      store.dispose();
    }, timeout: const Timeout(Duration(minutes: 2)));
  });
}
