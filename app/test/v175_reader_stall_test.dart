// Reader stall tests (v1.7.5) — the three required cases from the
// user report (2026-12-03): in a chapter, some images load, then a
// few keep loading forever while the images BELOW them load fine.
//
// What the investigation found (see V175-ASSEMBLY-NOTES.md):
// - The IMAGE fetch is bounded in pure Dart (30 s connect / 60 s
//   zero-byte stall / 15 min attempt / 3 attempts + host fallbacks)
//   — a never-emitting stream cannot hang fetchImage forever; the
//   stall timeout fires. Proven here (test 3a), not assumed.
// - The LOADER never blocks pages below a stuck page: its 3
//   concurrent slots are independent, and a stuck page's slot is
//   independent of the loader — the slot's own 30 s stall tile
//   (reader_deadline_test.dart) surfaces it with Retry.
// - A stuck IN-FLIGHT entry (v1.6.2 dedup) DOES join every later
//   fetchImage for the same URL — only evict() (the manual Retry
//   path) clears it. Proven here (test 3b): evict + refetch starts a
//   fresh network request instead of joining the hung entry.
// - The CRAWL-level stuck page (a gallery page the crawl could not
//   resolve) is covered by the hole-Retry widget test in
//   test/v171_streaming_reader_test.dart (v1.7.5 group): the hole
//   becomes a retryable failed tile, never an endless spinner.
//
// No live network is used here: the scraper tests use a MockClient
// injected via the @visibleForTesting hook (Cronet is never built in
// tests), and the loader tests inject a fake fetch.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:xcomix/image_scraper.dart';
import 'package:xcomix/reader_page_loader.dart';

void main() {
  // fetchImage resolves its disk cache through getTemporaryDirectory():
  // an unmocked path-provider channel never completes in tests, so
  // the fetch would hang before ever reaching the network (see the
  // v171 harness for the same mock).
  setUpAll(() async {
    final tmpDocs =
        await Directory.systemTemp.createTemp('xcomix-v175-stall-');
    PathProviderPlatform.instance = _FakePathProvider(tmpDocs.path);
  });
  group('ReaderPageLoader — stuck pages never block the rest (v1.7.5)',
      () {
    test('(b) pages below a hanging page keep loading', () async {
      final loaded = <int>[];
      final loader = ReaderPageLoader(
        urls: ['a', 'b', 'c'],
        isLocal: (_) => false,
        fetch: (url) {
          if (url == 'a') {
            // Page 1's fetch hangs forever (a host that never sends
            // a byte and never closes): the loader must not let it
            // strand pages 2 and 3.
            return Completer<Uint8List>().future;
          }
          return Future.value(Uint8List(0));
        },
        backoffs: [Duration.zero],
        maxConcurrent: 3,
        onPageReady: (index) => loaded.add(index),
      );
      final done = loader.start();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(loaded, [1, 2],
          reason: 'pages below the stuck page load while it hangs');
      expect(loader.isDone, isFalse,
          reason: 'the run is not done while page 1 is still in flight');
      loader.stop();
      await done;
    });

    test('(a) a failing page auto-retries and heals', () async {
      final loaded = <int>[];
      final attempts = <String, int>{};
      final loader = ReaderPageLoader(
        urls: ['a', 'b', 'c'],
        isLocal: (_) => false,
        fetch: (url) async {
          attempts[url] = (attempts[url] ?? 0) + 1;
          if (url == 'a' && attempts[url]! < 3) {
            throw HttpException('transient failure', uri: Uri.parse(url));
          }
          return Uint8List(0);
        },
        backoffs: [Duration.zero],
        maxConcurrent: 3,
        onPageReady: (index) => loaded.add(index),
      );
      final done = loader.start();
      await done;
      expect(loaded.toSet(), {0, 1, 2},
          reason: 'the stuck page heals through the auto-retry');
      expect(attempts['a'], 3,
          reason: 'page 1 was attempted 3 times (1 + 2 retries)');
      expect(loader.isDone, isTrue);
    });
  });

  group('ImageScraper — hanging fetches are bounded (v1.7.5)', () {
    late ImageScraper scraper;
    late Duration savedStallTimeout;

    setUp(() {
      scraper = ImageScraper.instance;
      savedStallTimeout = ImageScraper.stallTimeout;
      // A 100 ms stall budget makes the hanging-stream tests run in
      // ~1 s instead of 3 x 60 s; the mechanism (stream.timeout)
      // is the same at any budget.
      ImageScraper.stallTimeout = const Duration(milliseconds: 100);
    });

    tearDown(() {
      scraper.testClient = null;
      ImageScraper.stallTimeout = savedStallTimeout;
    });

    test('(suspect a) a never-emitting stream throws, never hangs',
        () async {
      // A host that accepts the connection and then sends nothing,
      // forever: the body stream never emits and never closes.
      scraper.testClient = _HangingClient();
      await expectLater(
        scraper.fetchNetworkForTest('https://example.com/a.jpg'),
        throwsA(isA<TimeoutException>()),
      );
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('(c) a stuck in-flight fetch does not block a retry of the '
        'same URL', () async {
      var allowSuccess = false;
      var requests = 0;
      scraper.testClient = _HangingClient(
        onRequest: () {
          requests += 1;
          return allowSuccess;
        },
      );
      const url = 'https://example.com/stuck.jpg';
      // Fetch 1 joins the in-flight entry and hangs (first request
      // never emits). Do not await it here — it only resolves after
      // its retries, below.
      final stuck = scraper.fetchImage(url);
      // Give the first request time to reach the client and hang
      // (the disk-cache lookup is real I/O — poll, do not assume a
      // fixed delay).
      for (var i = 0; i < 20 && requests == 0; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(requests, 1);
      // The manual Retry path: evict() drops the stuck in-flight
      // entry (memory + disk + _inFlight, synchronously), so the
      // next fetchImage starts a FRESH network request instead of
      // joining the hung one.
      ImageScraper.instance.evict(url);
      allowSuccess = true;
      final bytes = await scraper.fetchImage(url);
      expect(bytes, Uint8List.fromList([1, 2, 3, 4]));
      expect(requests, 2,
          reason: 'the retry made its own network request — it did '
              'not join the stuck entry');
      // The stuck fetch's own retries then succeed on the (now
      // healthy) host; await it so no future is left pending at
      // teardown.
      expect(await stuck, Uint8List.fromList([1, 2, 3, 4]));
    }, timeout: const Timeout(Duration(seconds: 30)));
  });
}

/// A BaseClient whose body stream never emits a byte and never
/// closes — the shape of a host that accepts the connection and then
/// stalls forever. [onRequest] decides per request whether to hang
/// (false) or answer 200 (true); it defaults to hanging always.
class _HangingClient extends http.BaseClient {  _HangingClient({bool Function()? onRequest})
      : _onRequest = onRequest ?? (() => false);

  final bool Function() _onRequest;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (_onRequest()) {
      return http.StreamedResponse(
        Stream.value(Uint8List.fromList([1, 2, 3, 4])),
        200,
        request: request,
        contentLength: 4,
      );
    }
    // A stream that never emits and never closes: the controller is
    // never added to and never closed. The scraper's own stall
    // timeout (not the stream) is what must end this fetch.
    final never = StreamController<Uint8List>();
    return http.StreamedResponse(
      never.stream,
      200,
      request: request,
      contentLength: 4,
    );
  }
}

class _FakePathProvider extends PathProviderPlatform {
  _FakePathProvider(this.docsPath);

  final String docsPath;

  @override
  Future<String?> getApplicationDocumentsPath() async => docsPath;

  @override
  Future<String?> getTemporaryPath() async => docsPath;
}
