// fetchText activity-based timeouts (v1.4.8).
//
// Agent A's finding (verified): fetchText used ONE total 40 s timeout
// on the whole HTML body, so a slow-but-alive chapter load was killed
// even while bytes were flowing — Katana chapter HTML is 62 KB and
// needs ~69 s at the user's 0.9 KB/s, and "Retry" just failed the same
// way again.
//
// The fix, in lib/sources/common.dart, follows the shape v1.4.4
// established for image fetching in lib/image_scraper.dart: the
// deadline applies to INACTIVITY, not to total time — 30 s
// connect+headers, 60 s with zero bytes (stall), 15 min total cap
// as a backstop. No live network is used here: fetchText is exercised
// through MockClient.streaming injected via the @visibleForTesting
// hook (Cronet is never built in tests), mirroring
// test/reader_slow_connection_test.dart.
//
// Run with: flutter test test/fetch_text_activity_test.dart
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:xcomix/sources/common.dart';

/// Scripted streaming fake, mirroring _StreamingFake in
/// test/reader_slow_connection_test.dart.
///
/// Each request gets a FRESH single-subscription chunk stream.
/// [onRequest] decides the response for request number [n] and
/// receives the fresh [StreamController] to drive: add chunks to
/// trickle, leave it alone to stall, close it to end the body.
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

void main() {
  late Duration savedConnect;
  late Duration savedTotal;

  setUp(() {
    savedConnect = fetchTextConnectTimeout;
    savedTotal = fetchTextTotalTimeout;
  });

  tearDown(() {
    fetchTextConnectTimeout = savedConnect;
    fetchTextTotalTimeout = savedTotal;
    testSourceHttpClient = null;
  });

  /// Wait until the fake has seen a request (the fetch's real-async
  /// send has reached it).
  Future<void> waitForRequest(_StreamingFake fake) async {
    for (var i = 0; i < 100 && fake.controllers.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(fake.controllers, isNotEmpty,
        reason: 'the fetch must have started');
  }

  group('activity-based timeouts (v1.4.8)', () {
    test('a zero-byte stall errors within the stall budget', () async {
      // Headers arrive, then the body never delivers a single byte:
      // the stall budget (shortened here so the test runs in ~1 s)
      // must abort the fetch — it must NOT wait out the 15 min
      // total cap, and it must NOT hang forever.
      final fake = _StreamingFake((request, chunks, n) async {
        // Never emit, never close: the stall.
        return http.StreamedResponse(chunks.stream, 200,
            contentLength: 1000, request: request);
      });
      testSourceHttpClient = fake.client;
      final stopwatch = Stopwatch()..start();
      await expectLater(
        fetchText('https://www.mangakatana.com/manga/test',
            timeout: const Duration(milliseconds: 200)),
        throwsA(isA<TimeoutException>()),
      );
      stopwatch.stop();
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 5)),
          reason: 'a dead body must fail on the stall budget, '
              'not on the 15 min total cap');
      expect(fake.requests.length, 1);
    });

    test('a slow steady trickle completes past the stall budget',
        () async {
      // Bytes keep arriving inside the stall budget, but the total
      // time (2 s) is well past the 300 ms stall budget: under the
      // old total-time semantics any budget <= 2 s would have killed
      // this. Activity-based, it must complete with the whole body.
      fetchTextTotalTimeout = const Duration(seconds: 5);
      final fake = _StreamingFake((request, chunks, n) async {
        return http.StreamedResponse(chunks.stream, 200,
            contentLength: 2000, request: request);
      });
      testSourceHttpClient = fake.client;
      final fetchFuture = fetchText(
          'https://www.mangakatana.com/manga/test',
          timeout: const Duration(milliseconds: 300));
      await waitForRequest(fake);
      final controller = fake.controllers.first;
      for (var i = 0; i < 20; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        controller.add(List.filled(100, 65 + (i % 26)));
      }
      await controller.close();
      final body = await fetchFuture;
      expect(body.length, 2000);
      expect(body.codeUnits.every((c) => c >= 65 && c <= 90), isTrue);
    });

    test('Katana-shaped trickle: 62 KB over ~47 s completes '
        '(past the old 40 s total timeout)', () async {
      // The reported case, at the user's speed: 62 KB of chapter
      // HTML needs ~69 s at 0.9 KB/s and ~47 s at ~1.3 KB/s. The
      // old code killed it at 40 s total; with default budgets
      // (60 s stall, 15 min total) it must complete, with the
      // exact bytes.
      final expected =
          List<int>.generate(62 * 1024, (i) => 65 + (i % 26));
      final fake = _StreamingFake((request, chunks, n) async {
        return http.StreamedResponse(chunks.stream, 200,
            contentLength: expected.length, request: request);
      });
      testSourceHttpClient = fake.client;
      final stopwatch = Stopwatch()..start();
      final fetchFuture =
          fetchText('https://www.mangakatana.com/manga/test');
      await waitForRequest(fake);
      final controller = fake.controllers.first;
      for (var offset = 0; offset < expected.length; offset += 100) {
        final end =
            (offset + 100 > expected.length) ? expected.length : offset + 100;
        await Future<void>.delayed(const Duration(milliseconds: 75));
        controller.add(expected.sublist(offset, end));
      }
      await controller.close();
      final body = await fetchFuture;
      stopwatch.stop();
      expect(stopwatch.elapsed, greaterThan(const Duration(seconds: 40)),
          reason: 'the trickle must run well past the old 40 s '
              'total timeout to prove the point');
      expect(body.length, expected.length);
      expect(body.codeUnits, expected);
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('a trickle-then-stall errors with the STALL message, '
        'not a total-timeout message', () async {
      // Bytes flow, then stop: the error must name the stall
      // ("No stream event"), not the total cap ("fetchText
      // exceeded ...") — the two failures have different causes
      // and the reader surfaces them differently.
      final fake = _StreamingFake((request, chunks, n) async {
        return http.StreamedResponse(chunks.stream, 200,
            contentLength: 1000, request: request);
      });
      testSourceHttpClient = fake.client;
      final fetchFuture = fetchText(
          'https://www.mangakatana.com/manga/test',
          timeout: const Duration(milliseconds: 300));
      await waitForRequest(fake);
      final controller = fake.controllers.first;
      for (var i = 0; i < 3; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        controller.add(List.filled(10, 65));
      }
      // Then silence: never emit again, never close.
      Object? error;
      try {
        await fetchFuture;
      } catch (e) {
        error = e;
      }
      expect(error, isA<TimeoutException>());
      final message = (error as TimeoutException).message ?? '';
      expect(message, contains('No stream event'),
          reason: 'a mid-body stall must report the stall, '
              'not the total cap');
      expect(message, isNot(contains('fetchText exceeded')));
    });

    test('the total cap fires while bytes flow', () async {
      // A download that trickles forever must not hang one call
      // forever: the total cap (shortened here) abandons it even
      // though bytes keep arriving — and the error must say so.
      fetchTextTotalTimeout = const Duration(milliseconds: 400);
      final fake = _StreamingFake((request, chunks, n) async {
        return http.StreamedResponse(chunks.stream, 200,
            contentLength: 100000, request: request);
      });
      testSourceHttpClient = fake.client;
      final fetchFuture = fetchText(
          'https://www.mangakatana.com/manga/test',
          timeout: const Duration(seconds: 60));
      await waitForRequest(fake);
      final controller = fake.controllers.first;
      // Keep trickling until the fetch gives up on the total cap,
      // then stop: the controller is left open (closing it would
      // deadlock — its stream has no listener anymore once the
      // fetch errors out of the await-for).
      final done = Completer<void>();
      unawaited(fetchFuture.then((_) => done.complete(),
          onError: (_) => done.complete()));
      while (!done.isCompleted) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        if (!done.isCompleted) controller.add(List.filled(10, 65));
      }
      Object? error;
      try {
        await fetchFuture;
      } catch (e) {
        error = e;
      }
      expect(error, isA<TimeoutException>());
      expect((error as TimeoutException).message,
          contains('fetchText exceeded'));
    });

    test('the connect budget fires when headers never arrive',
        () async {
      // The server accepts the connection but never answers: the
      // connect+headers budget (shortened here) must fail the call
      // instead of waiting on the body timers.
      fetchTextConnectTimeout = const Duration(milliseconds: 200);
      testSourceHttpClient = MockClient.streaming((request, _) async {
        // Never return a response at all (no timer: a pending
        // future holds nothing open).
        await Completer<void>().future;
        throw StateError('unreachable');
      });
      final stopwatch = Stopwatch()..start();
      await expectLater(
        fetchText('https://www.mangakatana.com/manga/test'),
        throwsA(isA<TimeoutException>()),
      );
      stopwatch.stop();
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 5)));
    });
  });

  group('unchanged behaviour (regression)', () {
    test('a fast download is unchanged: one request, correct '
        'headers, correct body', () async {
      testSourceHttpClient = MockClient((request) async {
        expect(request.headers['Referer'], 'https://mangakatana.com/');
        expect(request.headers['User-Agent'], sourceUserAgent);
        expect(request.headers['Accept-Language'], 'en-US,en;q=0.9');
        expect(request.headers['Cookie'], 'wpmanga-adult=1');
        return http.Response('<html>fast</html>', 200, request: request);
      });
      final body = await fetchText(
        'https://www.mangakatana.com/manga/test',
        cookie: 'wpmanga-adult=1',
      );
      expect(body, '<html>fast</html>');
    });

    test('a non-2xx still throws HttpException with the status',
        () async {
      testSourceHttpClient = MockClient((request) async {
        return http.Response('gone', 404, request: request);
      });
      await expectLater(
        fetchText('https://www.mangakatana.com/manga/test'),
        throwsA(isA<HttpException>()
            .having((e) => e.message, 'message', contains('404'))),
      );
    });

    test('body decoding matches http.Response.body', () async {
      // fetchText used to return res.body off a client.get(); the
      // streamed rewrite must decode identically: charset wins,
      // application/json without charset is utf8, anything else
      // without charset is latin1.
      const url = 'https://www.mangakatana.com/manga/test';
      // latin1 'é' (0xE9), no charset -> latin1, same as Response.
      testSourceHttpClient = MockClient((request) async {
        return http.Response.bytes([0xE9], 200, request: request);
      });
      expect(await fetchText(url), 'é');
      expect(await fetchText(url),
          http.Response.bytes([0xE9], 200).body);
      // utf-8 'é' (0xC3 0xA9) with charset=utf-8 -> utf8.
      testSourceHttpClient = MockClient((request) async {
        return http.Response.bytes([0xC3, 0xA9], 200,
            request: request,
            headers: {'content-type': 'text/html; charset=utf-8'});
      });
      expect(await fetchText(url), 'é');
      // utf-8 bytes, application/json, no charset -> utf8.
      testSourceHttpClient = MockClient((request) async {
        return http.Response.bytes(utf8.encode('{"a":"é"}'), 200,
            request: request,
            headers: {'content-type': 'application/json'});
      });
      expect(await fetchText(url), '{"a":"é"}');
      expect(await fetchJson(url), {'a': 'é'});
    });
  });
}
