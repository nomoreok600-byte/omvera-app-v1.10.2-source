// Reader per-page retry (v1.4.3).
//
// User report (2026-11-09, screenshot 12:39): "Chapter 1: Lights,
// Camera, ..." (Kekkai Sensen - Back 2 Back ch 1), page 1/115, with
// "Page 2 failed to load" — and a second "Reload chapter" button cut
// off at the top, i.e. page 1 had failed too. The chapter's images
// have no alternate host on any source (see
// test/manganato_chapter_fallback_test.dart), so a transient host /
// connection failure left the first pages failed — and the only
// recovery the error tile offered was reloading the WHOLE chapter
// (re-scrape + reload every page), which on a flaky connection
// usually fails the same pages again.
//
// The fix, all inside the reader (fetching untouched): the error
// tile's button now retries just that page — the reader evicts the
// page from Flutter's image cache and remounts it (its key carries a
// per-page retry count), so it re-fetches. The whole-chapter reload
// still lives on the top bar's refresh button.
//
// What this verifies, using the real [ReaderPageImage] widget with a
// controllable provider (pages complete only when the test completes
// them):
// 1. The error tile offers "Retry page", not "Reload chapter", and
//    tapping it calls onRetry exactly once.
// 2. A single failed page does not fail the chapter: in a two-page
//    list the good page still loads and paints while the failed page
//    shows its tile in place — in either order.
// 3. Remounting with a new key re-attempts the load (the mechanism
//    the reader's per-page retry relies on): a page that failed under
//    one key loads under the next.
//
// Run with: flutter test test/reader_per_page_retry_test.dart
import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xcomix/fx.dart';
import 'package:xcomix/screens/reader.dart';

/// An [ImageProvider] that decodes only when the test completes
/// [completer] — mirrors the reader's real providers
/// ([ScrapedImageProvider], [FileImage]): nothing arrives until the
/// bytes do, then the whole frame at once. Completing with an error
/// mirrors a failed fetch (503 / timeout / 404).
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
/// dart:ui so tests can use pages of any aspect). Must run inside
/// runAsync: rasterization is real async work.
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
  const pageWidth = 390.0;
  // 390 wide at the 2:3 slot aspect -> 585 tall.
  const slotHeight = 585.0;

  Future<void> failPage(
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

  Future<void> loadPage(
    WidgetTester tester,
    Completer<Uint8List> completer,
    Uint8List bytes,
  ) async {
    await tester.runAsync(() async {
      completer.complete(bytes);
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    for (var i = 0;
        i < 20 && find.byType(ShimmerBox).evaluate().isNotEmpty;
        i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pump();
  }

  group('ReaderPageImage — per-page retry', () {
    testWidgets('error tile offers "Retry page" and tapping it '
        'calls onRetry exactly once', (tester) async {
      final completer = Completer<Uint8List>();
      var retries = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: pageWidth,
                child: ReaderPageImage(
                  imageProvider: _ControlledImageProvider(completer),
                  pageNumber: 2,
                  paged: false,
                  onRetry: () => retries++,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await failPage(tester, completer);
      expect(find.text('Page 2 failed to load'), findsOneWidget);
      // The old label reloaded the whole chapter; the tile now
      // retries just this page.
      expect(find.text('Retry page'), findsOneWidget);
      expect(find.text('Reload chapter'), findsNothing);
      await tester.tap(find.text('Retry page'));
      await tester.pump();
      expect(retries, 1);
    });

    testWidgets('remounting with a new key re-attempts the load '
        '(the retry mechanism)', (tester) async {
      // A page that failed under key 0 must load under key 1: the
      // reader's per-page retry bumps the retry count in the key, so
      // this is the mechanism it relies on. A plain rebuild with the
      // SAME key and a new provider would also reload via
      // didUpdateWidget — but only a key change guarantees a fresh
      // state (fresh aspect listener, fresh load notification).
      final failing = Completer<Uint8List>();
      final good = Completer<Uint8List>();
      final squarePng = await tester.runAsync(() => _png(1, 1));

      Future<void> pumpPage(Key key, _ControlledImageProvider provider) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: pageWidth,
                  child: ReaderPageImage(
                    key: key,
                    imageProvider: provider,
                    pageNumber: 2,
                    paged: false,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
      }

      await pumpPage(
          const ValueKey('retry-0'), _ControlledImageProvider(failing));
      await failPage(tester, failing);
      expect(find.text('Page 2 failed to load'), findsOneWidget);

      await pumpPage(
          const ValueKey('retry-1'), _ControlledImageProvider(good));
      await loadPage(tester, good, squarePng!);
      expect(find.text('Page 2 failed to load'), findsNothing);
      expect(find.byType(ShimmerBox), findsNothing);
      // A 1:1 image resizes its 2:3 slot to 390x390 — it loaded.
      expect(tester.getSize(find.byType(ReaderPageImage)),
          const Size(pageWidth, pageWidth));
    });
  });

  group('ReaderPageImage — one failed page does not fail the chapter',
      () {
    testWidgets('page 1 loads while page 2 fails', (tester) async {
      tester.view.physicalSize = const Size(pageWidth, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final squarePng = await tester.runAsync(() => _png(1, 1));
      final completers =
          List.generate(2, (_) => Completer<Uint8List>());

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView.builder(
              cacheExtent: 1200,
              padding: EdgeInsets.zero,
              itemCount: 2,
              itemBuilder: (_, i) => ReaderPageImage(
                key: ValueKey('page-${i + 1}'),
                imageProvider: _ControlledImageProvider(completers[i]),
                pageNumber: i + 1,
                paged: false,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(ReaderPageImage), findsNWidgets(2));
      expect(find.byType(ShimmerBox), findsNWidgets(2));

      await loadPage(tester, completers[0], squarePng!);
      await failPage(tester, completers[1]);

      // Page 1 loaded (its 1:1 image resized its slot to 390x390);
      // page 2 failed in place (2:3 placeholder, error tile).
      expect(find.byType(ShimmerBox), findsNothing);
      expect(find.text('Page 2 failed to load'), findsOneWidget);
      expect(find.text('Page 1 failed to load'), findsNothing);
      expect(find.text('Retry page'), findsOneWidget);
      expect(
        tester.getSize(find.byKey(const ValueKey('page-1'))),
        const Size(pageWidth, pageWidth),
        reason: 'page 1 loaded and painted despite page 2 failing',
      );
      expect(
        tester.getSize(find.byKey(const ValueKey('page-2'))),
        const Size(pageWidth, slotHeight),
        reason: 'page 2 keeps its reserved size',
      );
      // Both pages are still in the chapter — the failure did not
      // blank anything.
      expect(find.byType(ReaderPageImage), findsNWidgets(2));
    });

    testWidgets('page 1 fails while page 2 loads', (tester) async {
      tester.view.physicalSize = const Size(pageWidth, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final squarePng = await tester.runAsync(() => _png(1, 1));
      final completers =
          List.generate(2, (_) => Completer<Uint8List>());

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView.builder(
              cacheExtent: 1200,
              padding: EdgeInsets.zero,
              itemCount: 2,
              itemBuilder: (_, i) => ReaderPageImage(
                key: ValueKey('page-${i + 1}'),
                imageProvider: _ControlledImageProvider(completers[i]),
                pageNumber: i + 1,
                paged: false,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // The reported shape: the FIRST pages fail (pages 1 and 2 in
      // the screenshot). Page 2 must still load around page 1's
      // failure.
      await failPage(tester, completers[0]);
      await loadPage(tester, completers[1], squarePng!);

      expect(find.byType(ShimmerBox), findsNothing);
      expect(find.text('Page 1 failed to load'), findsOneWidget);
      expect(find.text('Page 2 failed to load'), findsNothing);
      expect(find.text('Retry page'), findsOneWidget);
      expect(
        tester.getSize(find.byKey(const ValueKey('page-1'))),
        const Size(pageWidth, slotHeight),
      );
      expect(
        tester.getSize(find.byKey(const ValueKey('page-2'))),
        const Size(pageWidth, pageWidth),
        reason: 'page 2 loaded and painted despite page 1 failing',
      );
      expect(find.byType(ReaderPageImage), findsNWidgets(2));
    });
  });
}
