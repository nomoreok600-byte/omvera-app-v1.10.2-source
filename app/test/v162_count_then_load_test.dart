// Reader count-then-load (v1.6.2).
//
// What was wrong (user video 2026-12-02): an adult chapter's total
// page count GREW while scrolling — 1/3, then 3/3, then 4/4, 5/5,
// 6/6 — pages were discovered after the chapter opened instead of
// counted first, and each new page downloaded from zero when
// reached. The user had to refresh multiple times to get all pages.
//
// Root cause (verified in the video frames + the code): the reader
// sets its page list once per catalog.pages() call, so the growing
// total meant each call returned a LONGER list than the last — the
// gallery crawl in lib/sources/common.dart ended early and the
// repair pass could never discover pages past the crawl's stopping
// point:
// - when the known page count was null (the detail fetch that
//   produces it fails often on a slow pipe), the FIRST imageless
//   page ended the crawl — one transient shell truncated the whole
//   chapter;
// - when the crawl ended mid-batch, the batch's already-fetched
//   later pages were discarded;
// - the repair pass only healed pages already recorded as failed.
// Each manual refresh re-rolled the same lottery and the frontier
// advanced by luck: 3 -> 4 -> 5 -> 6.
// Fix: the 3-consecutive-imageless rule now applies with or without
// a known count; the batch that trips the end is fully processed;
// and when the count IS known and the list is still short after
// repair, a bounded completion probe walks the missing pages in
// order. The reader then presents the full list from the first
// frame, and the background loader (ReaderPageLoader, tested below)
// fetches the images in order with automatic retries.
//
// The other half of the system — the background loader, the
// in-flight fetch dedup, and the "Loaded X / Y" label — is tested
// in the groups below. No live network is used anywhere: fetches
// are scripted through a MockClient injected via the
// @visibleForTesting hook, with per-URL call counters.
//
// Run with: flutter test test/v162_count_then_load_test.dart
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:xcomix/image_scraper.dart';
import 'package:xcomix/reader_page_loader.dart';
import 'package:xcomix/screens/reader.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/sources/nhentai.dart';

/// One gallery reader page carrying its image (live shape: the real
/// <img> plus the logo, which the extractor excludes).
String _readerPageHtml(String imgUrl) => '''
<html><head><title>Page</title></head><body>
<img src="/img/logo.svg" alt="logo" width="46" height="30">
<div id="image-container">
<a href="/g/123/2/"><img src="$imgUrl" class="fit-horizontal" alt="Page"></a>
</div>
</body></html>
''';

/// A reader page with NO image: the live shape of a page past the
/// true end (nhentai serves a 200 shell with an empty container for
/// any page number), and of a transiently imageless page.
const _imagelessReaderHtml = '''
<html><head><title>Page</title></head><body>
<img src="/img/logo.svg" alt="logo" width="46" height="30">
<div id="image-container"></div>
</body></html>
''';

/// Gallery detail page in the live shape: a "Pages: N" label.
String _galleryDetailHtml(int pages) => '''
<html><head><title>Gallery</title></head><body>
<h1>Gallery title</h1>
<div class="tag-container">Pages: $pages Uploaded: 13/05/2020</div>
</body></html>
''';

/// Scripted MockClient: [script] maps a request path to the list of
/// responses served for successive calls to that path (the last entry
/// repeats). [calls] records how many times each path was fetched.
class _ScriptedClient {
  _ScriptedClient(this.script);

  final Map<String, List<http.Response>> script;
  final Map<String, int> calls = {};

  MockClient get client => MockClient((request) async {
        final path = request.url.path;
        final n = (calls[path] ?? 0) + 1;
        calls[path] = n;
        final responses = script[path] ?? script['*']!;
        final index = n <= responses.length ? n - 1 : responses.length - 1;
        return responses[index];
      });
}

http.Response _ok(String body) => http.Response(body, 200);
http.Response _fail(int code) => http.Response('error', code);

void main() {
  tearDown(() {
    testSourceHttpClient = null;
    ImageScraper.instance.testClient = null;
  });

  group('crawlGalleryReader — count first (v1.6.2)', () {
    test('VIDEO REGRESSION: unknown count + one transiently imageless '
        'page returns the FULL list on the first call', () async {
      // The video's shape: gallery of 6, detail fetch fails (so the
      // known count is null), page 4 comes back imageless once,
      // pages 7+ are past-the-end shells. Old code ended the crawl
      // at page 4 and the repair pass could never discover 5-6, so
      // the first open showed 3 pages and each refresh grew the
      // total by luck. New code must return all 6 at once.
      const imgBase = 'https://supercdn.site/galleries/4299403';
      final scripted = _ScriptedClient({
        '/g/123/': [_fail(500)],
        '/g/123/1/': [_ok(_readerPageHtml('$imgBase/1.webp'))],
        '/g/123/2/': [_ok(_readerPageHtml('$imgBase/2.webp'))],
        '/g/123/3/': [_ok(_readerPageHtml('$imgBase/3.webp'))],
        '/g/123/4/': [
          _ok(_imagelessReaderHtml),
          _ok(_readerPageHtml('$imgBase/4.webp')),
        ],
        '/g/123/5/': [_ok(_readerPageHtml('$imgBase/5.webp'))],
        '/g/123/6/': [_ok(_readerPageHtml('$imgBase/6.webp'))],
        '/g/123/7/': [_ok(_imagelessReaderHtml)],
        '/g/123/8/': [_ok(_imagelessReaderHtml)],
        '*': [_fail(404)],
      });
      testSourceHttpClient = scripted.client;
      final pages = await NhentaiSource().chapterPages(
        'https://nhentai.to/g/123/',
        'https://nhentai.to/g/123/',
      );
      expect(
        pages,
        [for (var p = 1; p <= 6; p++) '$imgBase/$p.webp'],
        reason: 'the total is 6 from the first frame, never 3 then 4',
      );
    });

    test('a real page later in the batch that trips the end is still '
        'discovered', () async {
      // Pages 4, 5, 6 come back imageless (3 in a row ends the
      // crawl), but page 7 — same batch — has its image. Old code
      // broke out of the batch at page 6 and discarded 7. New code
      // processes the whole batch first.
      const imgBase = 'https://supercdn.site/galleries/4299403';
      final scripted = _ScriptedClient({
        '/g/123/': [_fail(500)],
        '/g/123/1/': [_ok(_readerPageHtml('$imgBase/1.webp'))],
        '/g/123/2/': [_ok(_readerPageHtml('$imgBase/2.webp'))],
        '/g/123/3/': [_ok(_readerPageHtml('$imgBase/3.webp'))],
        '/g/123/4/': [_ok(_imagelessReaderHtml)],
        '/g/123/5/': [_ok(_imagelessReaderHtml)],
        '/g/123/6/': [_ok(_imagelessReaderHtml)],
        '/g/123/7/': [_ok(_readerPageHtml('$imgBase/7.webp'))],
        '*': [_fail(404)],
      });
      testSourceHttpClient = scripted.client;
      final pages = await NhentaiSource().chapterPages(
        'https://nhentai.to/g/123/',
        'https://nhentai.to/g/123/',
      );
      expect(
        pages,
        [
          '$imgBase/1.webp',
          '$imgBase/2.webp',
          '$imgBase/3.webp',
          '$imgBase/7.webp',
        ],
        reason: 'page 7 was already fetched in the batch; it counts',
      );
    });

    test('completion probe: known count + unhealable imageless run '
        'still resolves the full list', () async {
      // Detail says 6. Pages 4, 5, 6 come back imageless in the
      // crawl AND through all 3 repair attempts — so the crawl ends
      // short — but their 5th fetch (the completion probe) carries
      // the image. The probe must walk the missing pages in order
      // until the list is complete.
      const imgBase = 'https://supercdn.site/galleries/4299403';
      final scripted = _ScriptedClient({
        '/g/123/': [_ok(_galleryDetailHtml(6))],
        '/g/123/1/': [_ok(_readerPageHtml('$imgBase/1.webp'))],
        '/g/123/2/': [_ok(_readerPageHtml('$imgBase/2.webp'))],
        '/g/123/3/': [_ok(_readerPageHtml('$imgBase/3.webp'))],
        '/g/123/4/': [
          _ok(_imagelessReaderHtml),
          _ok(_imagelessReaderHtml),
          _ok(_imagelessReaderHtml),
          _ok(_imagelessReaderHtml),
          _ok(_readerPageHtml('$imgBase/4.webp')),
        ],
        '/g/123/5/': [
          _ok(_imagelessReaderHtml),
          _ok(_imagelessReaderHtml),
          _ok(_imagelessReaderHtml),
          _ok(_imagelessReaderHtml),
          _ok(_readerPageHtml('$imgBase/5.webp')),
        ],
        '/g/123/6/': [
          _ok(_imagelessReaderHtml),
          _ok(_imagelessReaderHtml),
          _ok(_imagelessReaderHtml),
          _ok(_imagelessReaderHtml),
          _ok(_readerPageHtml('$imgBase/6.webp')),
        ],
        '/g/123/7/': [_ok(_imagelessReaderHtml)],
        '/g/123/8/': [_ok(_imagelessReaderHtml)],
        '*': [_fail(404)],
      });
      testSourceHttpClient = scripted.client;
      final pages = await NhentaiSource().chapterPages(
        'https://nhentai.to/g/123/',
        'https://nhentai.to/g/123/',
      );
      expect(
        pages,
        [for (var p = 1; p <= 6; p++) '$imgBase/$p.webp'],
        reason: 'the probe, not a manual refresh, completes the list',
      );
      // Crawl (1) + repair (3) + probe (1) = 5 fetches of page 4.
      expect(scripted.calls['/g/123/4/'], 5);
    });
  });

  group('ReaderPageLoader — background load + auto-retry (v1.6.2, '
      'adapted for the v1.7.0 concurrent loader where noted)', () {
    /// Fake fetch: [failures] maps a URL to how many times it fails
    /// before succeeding; [neverSucceed] fails forever. [order]
    /// records every attempt, in order.
    _FakeFetch fakeFetch({
      Map<String, int> failures = const {},
      Set<String> neverSucceed = const {},
    }) =>
        _FakeFetch(Map.of(failures), neverSucceed);

    test('starts fetches in reading order (up to maxConcurrent at once)',
        () async {
      // v1.7.0: the loader starts up to 3 fetches at once, so the
      // START order is reading order but the COMPLETION order may
      // vary under concurrency. With instant fakes all three
      // complete in start order, so ready/progress stay ordered.
      final fetch = fakeFetch();
      final progress = <String>[];
      final ready = <int>[];
      final loader = ReaderPageLoader(
        urls: const ['u1', 'u2', 'u3'],
        isLocal: (_) => false,
        fetch: fetch.call,
        backoffs: const [Duration.zero],
        maxRounds: 0,
        onProgress: (loaded, total) => progress.add('$loaded/$total'),
        onPageReady: ready.add,
      );
      await loader.start();
      expect(fetch.order, ['u1', 'u2', 'u3']);
      expect(loader.loadedCount, 3);
      expect(loader.isDone, isTrue);
      expect(progress, ['1/3', '2/3', '3/3']);
      expect(ready, [0, 1, 2]);
    });

    test('a failed page is retried automatically, with no tap', () async {
      // Page 2 fails twice, then succeeds: pass 1 records it, round
      // 1 retries it (fails), round 2 retries it (succeeds).
      final fetch = fakeFetch(failures: {'u2': 2});
      final ready = <int>[];
      final loader = ReaderPageLoader(
        urls: const ['u1', 'u2', 'u3'],
        isLocal: (_) => false,
        fetch: fetch.call,
        backoffs: const [Duration.zero],
        maxRounds: 5,
        onPageReady: ready.add,
      );
      await loader.start();
      expect(loader.loadedCount, 3);
      expect(loader.isDone, isTrue);
      expect(fetch.order.where((u) => u == 'u2').length, 3,
          reason: 'pass 1 + two retry rounds, no manual retry');
      expect(ready, contains(1));
    });

    test('a failure does not block the queue', () async {
      final fetch = fakeFetch(neverSucceed: {'u2'});
      final loader = ReaderPageLoader(
        urls: const ['u1', 'u2', 'u3', 'u4'],
        isLocal: (_) => false,
        fetch: fetch.call,
        backoffs: const [Duration.zero],
        maxRounds: 2,
      );
      await loader.start();
      // Pass 1 still loaded 1, 3, 4 around the dead page 2.
      expect(loader.loadedCount, 3);
      expect(loader.isDone, isFalse);
      expect(fetch.order.take(4), ['u1', 'u2', 'u3', 'u4']);
      // Two retry rounds re-attempted only the failed page.
      expect(fetch.order.where((u) => u == 'u2').length, 3);
    });

    test('local pages count as loaded without a fetch', () async {
      final fetch = fakeFetch();
      final loader = ReaderPageLoader(
        urls: const ['/local/1.jpg', 'u2', '/local/3.jpg'],
        isLocal: (url) => url.startsWith('/local/'),
        fetch: fetch.call,
        backoffs: const [Duration.zero],
        maxRounds: 0,
      );
      await loader.start();
      expect(fetch.order, ['u2']);
      expect(loader.loadedCount, 3);
      expect(loader.isDone, isTrue);
    });

    test('an empty URL is never fetched and never retried', () async {
      final fetch = fakeFetch();
      final loader = ReaderPageLoader(
        urls: const ['u1', '', 'u3'],
        isLocal: (_) => false,
        fetch: fetch.call,
        backoffs: const [Duration.zero],
        maxRounds: 3,
      );
      await loader.start();
      expect(fetch.order, ['u1', 'u3']);
      expect(loader.loadedCount, 2);
      expect(loader.isDone, isTrue);
    });

    test('stop() cancels the walk — no new fetch starts after stop',
        () async {
      // v1.7.0: the loader runs up to 3 fetches at once, so the
      // first burst is already in flight when stop() is called —
      // what stop() guarantees is that NOTHING NEW starts after
      // it. (The v1.6.2 version asserted only u1 was fetched,
      // because the walk was sequential; concurrency intentionally
      // replaces that walk.)
      final gates = <String, Completer<Uint8List>>{
        for (final u in ['u1', 'u2', 'u3', 'u4', 'u5'])
          u: Completer<Uint8List>(),
      };
      final fetched = <String>[];
      Future<Uint8List> fetch(String url) async {
        fetched.add(url);
        return gates[url]!.future;
      }

      final loader = ReaderPageLoader(
        urls: const ['u1', 'u2', 'u3', 'u4', 'u5'],
        isLocal: (_) => false,
        fetch: fetch,
        backoffs: const [Duration.zero],
        maxRounds: 0,
      );
      final run = loader.start();
      // Let the first burst (3 at once) start, then stop it.
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(fetched, ['u1', 'u2', 'u3']);
      loader.stop();
      for (final gate in gates.values) {
        gate.complete(Uint8List.fromList(const [1]));
      }
      await run;
      // u4/u5 never started: stop() ended the run before a slot
      // freed for them. The in-flight fetches finished silently.
      expect(fetched, ['u1', 'u2', 'u3']);
      expect(loader.isRunning, isFalse);
    });

    test('stop() during a backoff ends the wait at once', () async {
      // Regression: the backoff was a plain Future.delayed, which
      // stop() could not cancel — a loader stopped mid-backoff left
      // a pending Timer behind, failing widget-test teardown ("A
      // Timer is still pending"). The wait is a real Timer now, and
      // stop() cancels it.
      final fetch = fakeFetch(neverSucceed: {'u2'});
      final loader = ReaderPageLoader(
        urls: const ['u1', 'u2'],
        isLocal: (_) => false,
        fetch: fetch.call,
        backoffs: const [Duration(seconds: 30)],
      );
      final run = loader.start();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      loader.stop();
      await run.timeout(
        const Duration(seconds: 5),
        onTimeout: () =>
            throw StateError('stop() did not end the backoff wait'),
      );
      expect(loader.isRunning, isFalse);
    });
  });

  group('ImageScraper.fetchImage — in-flight dedup (v1.6.2)', () {
    late Directory tmpDir;

    setUp(() async {
      // fetchImage writes its disk cache via getTemporaryDirectory(),
      // which has no platform channel in tests — answer it with a
      // temp dir through the method channel.
      tmpDir = await Directory.systemTemp.createTemp('xcomix-v162-dedup-');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (call) async {
          if (call.method == 'getTemporaryDirectory') return tmpDir.path;
          return null;
        },
      );
    });

    tearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        null,
      );
      if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
    });

    test('two concurrent calls share one network fetch', () async {
      var networkCalls = 0;
      ImageScraper.instance.testClient =
          MockClient.streaming((request, _) async {
        networkCalls++;
        return http.StreamedResponse(
          Stream.value([1, 2, 3, 4]),
          200,
          contentLength: 4,
        );
      });
      // Unique URL per test: the memory/disk cache persists across
      // tests in this process, and a cache hit would hide the dedup.
      final url =
          'https://example.com/dedup-${DateTime.now().microsecondsSinceEpoch}.png';
      final results = await Future.wait([
        ImageScraper.instance.fetchImage(url),
        ImageScraper.instance.fetchImage(url),
      ]);
      expect(networkCalls, 1,
          reason: 'one download, not one per caller');
      expect(results[0], [1, 2, 3, 4]);
      expect(results[1], [1, 2, 3, 4]);
    });

    test('both callers still get progress events', () async {
      ImageScraper.instance.testClient =
          MockClient.streaming((request, _) async {
        return http.StreamedResponse(
          Stream.value([1, 2, 3, 4]),
          200,
          contentLength: 4,
        );
      });
      final url =
          'https://example.com/dedup-prog-${DateTime.now().microsecondsSinceEpoch}.png';
      final first = <String>[];
      final second = <String>[];
      await Future.wait([
        ImageScraper.instance.fetchImage(url,
            onProgress: (r, t) => first.add('$r/$t')),
        ImageScraper.instance.fetchImage(url,
            onProgress: (r, t) => second.add('$r/$t')),
      ]);
      expect(first, isNotEmpty);
      expect(second, isNotEmpty,
          reason: 'the joined caller is not left without progress');
      expect(first.last, '4/4');
      expect(second.last, '4/4');
    });

    test('evict() drops the in-flight entry so a Retry restarts the '
        'fetch', () async {
      // Regression: a manual Retry evicts the URL and remounts the
      // page — but the remounted fetch joined the still-stalled
      // in-flight entry, so no new network request was made (the
      // reader_deadline "Retry restarts the fetch" test).
      var networkCalls = 0;
      final gate = Completer<Uint8List>();
      ImageScraper.instance.testClient =
          MockClient.streaming((request, _) async {
        networkCalls++;
        if (networkCalls == 1) {
          // First fetch stalls: its stream stays open (the trickle
          // that never sends).
          return http.StreamedResponse(
            Stream<Uint8List>.fromFuture(gate.future),
            200,
            contentLength: 4,
          );
        }
        return http.StreamedResponse(
          Stream.value([1, 2, 3, 4]),
          200,
          contentLength: 4,
        );
      });
      final url =
          'https://example.com/dedup-evict-${DateTime.now().microsecondsSinceEpoch}.png';
      final first = ImageScraper.instance.fetchImage(url);
      for (var i = 0; i < 50 && networkCalls == 0; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(networkCalls, 1);
      await ImageScraper.instance.evict(url);
      final second = await ImageScraper.instance.fetchImage(url);
      expect(second, [1, 2, 3, 4]);
      expect(networkCalls, 2,
          reason: 'Retry must start a fresh fetch, not join the '
              'stalled one');
      gate.complete(Uint8List.fromList([1, 2, 3, 4]));
      await first;
    });

    test('a failed fetch with no concurrent caller is not an '
        'unhandled error', () async {
      // Regression: the dedup completer's future is only awaited by
      // JOINERS — the creator gets its error via rethrow. Completing
      // it with an error when nobody joined made Dart report an
      // unhandled async error, failing the caller even though the
      // fetch itself behaved (this broke the no-poison retry test).
      ImageScraper.instance.testClient =
          MockClient((request) async => http.Response('', 500));
      final url =
          'https://example.com/dedup-fail-${DateTime.now().microsecondsSinceEpoch}.png';
      await expectLater(ImageScraper.instance.fetchImage(url),
          throwsA(isA<HttpException>()));
      // And the next fetch goes back to the network, not to a
      // cached failure.
      ImageScraper.instance.testClient = MockClient((request) async =>
          http.Response.bytes([9, 9, 9], 200));
      expect(await ImageScraper.instance.fetchImage(url), [9, 9, 9]);
    });
  });

  group('ReaderLoadedLabel — progress display (v1.6.2)', () {
    testWidgets('shows "Loaded 4 / 6" mid-load', (tester) async {
      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(
          body: ReaderLoadedLabel(loaded: 4, total: 6),
        ),
      ));
      expect(find.text('Loaded 4 / 6'), findsOneWidget);
    });

    testWidgets('hidden at 0 and at complete', (tester) async {
      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(
          body: ReaderLoadedLabel(loaded: 0, total: 6),
        ),
      ));
      expect(find.textContaining('Loaded'), findsNothing);
      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(
          body: ReaderLoadedLabel(loaded: 6, total: 6),
        ),
      ));
      expect(find.textContaining('Loaded'), findsNothing);
    });
  });

  group('ReaderPageImage — onError signal (v1.6.2)', () {
    testWidgets('a failed page reports onError once; Retry tile still '
        'offered', (tester) async {
      final completer = Completer<Uint8List>();
      var errors = 0;
      var retries = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 390,
                child: ReaderPageImage(
                  imageProvider: _ControlledImageProvider(completer),
                  pageNumber: 2,
                  paged: false,
                  onRetry: () => retries++,
                  onError: () => errors++,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await _failPage(tester, completer);
      expect(find.text('Page 2 failed to load'), findsOneWidget);
      expect(errors, 1,
          reason: 'the reader learns the slot failed, so the loader '
              'can remount it when the bytes arrive');
      expect(find.text('Retry page'), findsOneWidget);
      await tester.tap(find.text('Retry page'));
      await tester.pump();
      expect(retries, 1);
    });
  });
}

/// Fake page fetch for loader tests: fails [failuresLeft] times per
/// URL, then succeeds; [neverSucceed] fails forever. [order] records
/// every attempt, in order.
class _FakeFetch {
  _FakeFetch(this.failuresLeft, this.neverSucceed);

  final Map<String, int> failuresLeft;
  final Set<String> neverSucceed;
  final List<String> order = [];

  Future<Uint8List> call(String url) async {
    order.add(url);
    if (neverSucceed.contains(url)) throw Exception('boom');
    final left = failuresLeft[url] ?? 0;
    if (left > 0) {
      failuresLeft[url] = left - 1;
      throw Exception('boom');
    }
    return Uint8List.fromList(const [1, 2, 3]);
  }
}

/// An [ImageProvider] that errors only when the test completes
/// [completer] with an error — mirrors the reader's real providers:
/// nothing arrives until the bytes do, then the whole frame at once.
/// (Adapted from test/reader_per_page_retry_test.dart.)
class _ControlledImageProvider
    extends ImageProvider<_ControlledImageProvider> {
  _ControlledImageProvider(this.completer);

  final Completer<Uint8List> completer;

  @override
  Future<_ControlledImageProvider> obtainKey(
          ImageConfiguration configuration) =>
      Future<_ControlledImageProvider>.value(this);

  @override
  ImageStreamCompleter loadImage(
      _ControlledImageProvider key, ImageDecoderCallback decode) {
    return MultiFrameImageStreamCompleter(
      codec: _loadAsync(key, decode),
      scale: 1.0,
    );
  }

  Future<ui.Codec> _loadAsync(
      _ControlledImageProvider key, ImageDecoderCallback decode) async {
    final bytes = await completer.future;
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    return decode(buffer);
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is _ControlledImageProvider &&
          other.completer == completer);

  @override
  int get hashCode => completer.hashCode;
}

Future<void> _failPage(
  WidgetTester tester,
  Completer<Uint8List> completer,
) async {
  await tester.runAsync(() async {
    completer.completeError(Exception('boom'));
    await Future<void>.delayed(const Duration(milliseconds: 300));
  });
  for (var i = 0;
      i < 20 && find.textContaining('failed to load').evaluate().isEmpty;
      i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  await tester.pump();
}
