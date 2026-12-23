// Advanced reader loading system (v1.7.0).
//
// The v1.6.2 loader walked a chapter SEQUENTIALLY, one page at a
// time, from page 1: on the user's ~1 KB/s pipe one stalled fetch
// blocked the whole queue and the loader was far behind his
// scrolling. The v1.7.0 loader runs up to 3 fetches at once,
// re-prioritises around the reading position on every page change,
// and retries failed pages per page until they load.
//
// What this verifies, with scripted fakes (no live network):
// 1. Concurrency — 3 fetches in flight at once; a stalled first
//    fetch does not block the other two.
// 2. Priority — a position jump reorders the queue so the pages
//    ahead of the new position load first.
// 3. No lost page — a page failing several times still eventually
//    loads (auto-retry, no tap).
// 4. Stall tile heals without a tap — the stall is reported to the
//    reader (onStalled), and a remount with the delivered bytes
//    shows the page.
// 5. onDone fires on natural completion (the next-chapter warm-up
//    trigger) but not on stop; stop() mid-backoff ends the wait at
//    once and leaves no pending Timer.
//
// Run with: flutter test test/v170_reader_loading_test.dart
import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xcomix/fx.dart';
import 'package:xcomix/reader_page_loader.dart';
import 'package:xcomix/screens/reader.dart';

/// Fake fetch: [failures] maps a URL to how many times it fails
/// before succeeding; [neverSucceed] fails forever. [order]
/// records every attempt, in order. (Same shape as the v162 test
/// fake.)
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

/// Fake fetch where each URL's fetch waits on its own Completer —
/// the test decides exactly when each page's bytes arrive.
class _GatedFetch {
  _GatedFetch(List<String> urls)
      : gates = {for (final u in urls) u: Completer<Uint8List>()};

  final Map<String, Completer<Uint8List>> gates;
  final List<String> fetched = [];

  Future<Uint8List> call(String url) async {
    fetched.add(url);
    return gates[url]!.future;
  }

  void complete(String url) =>
      gates[url]!.complete(Uint8List.fromList(const [1, 2, 3]));

  void completeAll() {
    for (final gate in gates.values) {
      if (!gate.isCompleted) {
        gate.complete(Uint8List.fromList(const [1, 2, 3]));
      }
    }
  }
}

/// Let the loader's microtask callbacks (fetch completions ->
/// scheduler) run.
Future<void> _flush() async {
  for (var i = 0; i < 5; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

/// An [ImageProvider] that decodes only when the test completes
/// [completer] — mirrors the reader's real providers: nothing
/// arrives until the bytes do, then the whole frame at once.
/// (Copied from test/reader_per_page_retry_test.dart.)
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

/// Solid PNG bytes of exactly [width]x[height] pixels (drawn with
/// dart:ui). Must run inside runAsync: rasterization is real async
/// work. (Copied from test/reader_per_page_retry_test.dart.)
Future<Uint8List> _png(int width, int height) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    ui.Paint()..color = const ui.Color(0xFF223344),
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  return data!.buffer.asUint8List();
}

void main() {
  group('ReaderPageLoader — concurrent, position-aware (v1.7.0)', () {
    test('3 fetches in flight at once; a stalled first fetch does '
        'not block the others', () async {
      final urls = ['u1', 'u2', 'u3', 'u4', 'u5', 'u6'];
      final fetch = _GatedFetch(urls);
      final loader = ReaderPageLoader(
        urls: urls,
        isLocal: (_) => false,
        fetch: fetch.call,
        backoffs: const [Duration.zero],
        maxRounds: 0,
      );
      final run = loader.start();
      await _flush();
      // The first burst is 3 at once — u1 is stalled, but u2/u3
      // are already in flight alongside it.
      expect(fetch.fetched, ['u1', 'u2', 'u3']);
      // u2 and u3 finish while u1 is still stalled: the freed
      // slots fill at once with u4 and u5.
      fetch.complete('u2');
      fetch.complete('u3');
      await _flush();
      expect(fetch.fetched, ['u1', 'u2', 'u3', 'u4', 'u5']);
      expect(loader.loadedCount, 2);
      // u1 finally arrives: the last slot fills with u6.
      fetch.complete('u1');
      await _flush();
      expect(fetch.fetched, ['u1', 'u2', 'u3', 'u4', 'u5', 'u6']);
      expect(loader.loadedCount, 3);
      fetch.completeAll();
      await run;
      expect(loader.loadedCount, 6);
      expect(loader.isDone, isTrue);
    });

    test('a position jump reorders the queue: pages ahead of the '
        'new position load first', () async {
      final urls = [for (var i = 1; i <= 10; i++) 'u$i'];
      final fetch = _GatedFetch(urls);
      final loader = ReaderPageLoader(
        urls: urls,
        isLocal: (_) => false,
        fetch: fetch.call,
        backoffs: const [Duration.zero],
        maxRounds: 0,
      );
      final run = loader.start();
      await _flush();
      expect(fetch.fetched, ['u1', 'u2', 'u3']);
      // u1 finishes: the next pick in reading order is u4.
      fetch.complete('u1');
      await _flush();
      expect(fetch.fetched, ['u1', 'u2', 'u3', 'u4']);
      // The user jumps to page 8 (index 7) while u2/u3/u4 are
      // still in flight: no new fetch starts (no free slot), but
      // the next pick must come from the new position, not the
      // old reading order.
      loader.setPosition(7);
      await _flush();
      expect(fetch.fetched, ['u1', 'u2', 'u3', 'u4']);
      fetch.complete('u2');
      await _flush();
      // u8 is the new current page — it jumps the queue ahead of
      // u5/u6/u7, which are now behind the reader.
      expect(fetch.fetched, ['u1', 'u2', 'u3', 'u4', 'u8']);
      expect(fetch.fetched, isNot(contains('u5')));
      fetch.completeAll();
      await run;
      expect(loader.loadedCount, 10);
      expect(loader.isDone, isTrue);
    });

    test('a page failing several times still eventually loads, '
        'with no tap', () async {
      // Page 2 fails 3 times, then succeeds: pass 1 + 3 retries.
      final fetch = _FakeFetch({'u2': 3}, {});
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
      expect(fetch.order.where((u) => u == 'u2').length, 4,
          reason: 'first attempt + 3 retries, no manual retry');
      expect(ready, contains(1));
    });

    test('onDone fires on natural completion, not on stop', () async {
      var doneCalls = 0;
      final loader = ReaderPageLoader(
        urls: const ['u1', 'u2'],
        isLocal: (_) => false,
        fetch: _FakeFetch(const {}, {}).call,
        backoffs: const [Duration.zero],
        maxRounds: 0,
        onDone: () => doneCalls++,
      );
      await loader.start();
      expect(doneCalls, 1);

      // A stopped run never fires onDone: the next chapter's
      // warm-up must not start for a chapter the user left.
      doneCalls = 0;
      final gated = Completer<Uint8List>();
      final loader2 = ReaderPageLoader(
        urls: const ['u1', 'u2'],
        isLocal: (_) => false,
        fetch: (_) => gated.future,
        backoffs: const [Duration.zero],
        maxRounds: 0,
        onDone: () => doneCalls++,
      );
      final run2 = loader2.start();
      await _flush();
      loader2.stop();
      gated.complete(Uint8List.fromList(const [1]));
      await run2;
      expect(doneCalls, 0);
    });

    testWidgets('stop() mid-backoff ends the wait at once and leaves '
        'no pending Timer', (tester) async {
      // u2 never succeeds, backoff 30 s: after u1 loads and u2
      // fails, the loader arms a 30 s wait for the retry.
      final fetch = _FakeFetch(const {}, {'u2'});
      final loader = ReaderPageLoader(
        urls: const ['u1', 'u2'],
        isLocal: (_) => false,
        fetch: fetch.call,
        backoffs: const [Duration(seconds: 30)],
      );
      final run = loader.start();
      await tester.pump(const Duration(milliseconds: 100));
      loader.stop();
      await run.timeout(
        const Duration(seconds: 5),
        onTimeout: () =>
            throw StateError('stop() did not end the backoff wait'),
      );
      expect(loader.isRunning, isFalse);
      // No pump past 30 s here on purpose: if stop() had left
      // the backoff Timer pending, this test's teardown would
      // fail with "A Timer is still pending even after the widget
      // tree was disposed".
    });
  });

  group('ReaderPageImage — stall tile heals without a tap (v1.7.0)', () {
    testWidgets('stall is reported, and a remount with the delivered '
        'bytes shows the page', (tester) async {
      final stalled = <int>[];
      final stalling = Completer<Uint8List>(); // never completes
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ReaderPageImage(
              key: const ValueKey('stall-0'),
              imageProvider: _ControlledImageProvider(stalling),
              pageNumber: 1,
              paged: true,
              stallUiTimeout: const Duration(milliseconds: 100),
              onStalled: () => stalled.add(1),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 150));
      expect(find.textContaining('taking too long'), findsOneWidget);
      // The stall is reported to the reader exactly once — this is
      // the hook the loader's onPageReady remount keys off, so a
      // stalled slot heals the same way a failed slot does.
      expect(stalled, [1]);

      // The loader delivers the bytes: the reader remounts the
      // slot with a fresh key (its _pageRetryCount bump) and the
      // page's provider now resolves from the scraper cache.
      final bytes = await tester.runAsync(() => _png(400, 600));
      final good = Completer<Uint8List>();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ReaderPageImage(
              key: const ValueKey('stall-1'),
              imageProvider: _ControlledImageProvider(good),
              pageNumber: 1,
              paged: true,
              stallUiTimeout: const Duration(milliseconds: 100),
            ),
          ),
        ),
      );
      await tester.runAsync(() async {
        good.complete(bytes!);
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      for (var i = 0;
          i < 20 && find.byType(ShimmerBox).evaluate().isNotEmpty;
          i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pump();
      expect(find.textContaining('taking too long'), findsNothing);
      expect(find.byType(ShimmerBox), findsNothing);
    });
  });
}
