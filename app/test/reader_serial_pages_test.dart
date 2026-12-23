/// Reader serial-pages tests (v1.4.2 FIX 2, reworked v1.4.3).
///
/// User report (2026-11-09): "images popping out of nowhere, make them
/// appear in serial not between jumps" — in the webtoon reader, page
/// images popped in late and out of order and the scroll position
/// jumped as images loaded.
///
/// Root cause (see [ReaderPageImage]): the old `_pageImage` rendered a
/// bare `Image` with no reserved height, and its `loadingBuilder`
/// treated `progress == null` as "loaded" — but the framework passes
/// null progress BOTH before any bytes arrive AND after load, and
/// `ScrapedImageProvider`/`FileImage` never emit chunk events, so the
/// shimmer branch was dead code. Every page started at 0px and jumped
/// to its natural height at its own decode time.
///
/// v1.4.2 fixed that with a FIXED 2:3 reserved slot — but that created
/// the next user report (2026-11-09): "chapter images are not perfect
/// fit with each other". A fixed slot letterboxes: a page taller than
/// 2:3 renders narrower with black bars on both sides, a wider page
/// renders full-width. The slot was uniform but the rendered images
/// were not.
///
/// v1.4.3: the slot still reserves 2:3 before load, then resizes ONCE
/// to the image's true aspect when its first frame decodes, so every
/// rendered page spans the full width with no letterbox bars
/// ([BoxFit.contain] inside an exactly-matching box paints full-bleed).
/// The trade-off (see [ReaderPageImage]): uniform width wins over zero
/// jump — a page whose true aspect differs from 2:3 shifts the pages
/// below it by the height delta, once, when it decodes. The
/// precache-ahead (6 pages) means that almost always happens off-screen
/// below the viewport.
///
/// What this verifies, using the real [ReaderPageImage] widget with a
/// controllable provider (pages complete only when the test completes
/// them, with images whose aspects differ from the 2:3 slot, so a
/// resize would show):
/// 1. A webtoon slot reserves its full 2:3 size before its image loads
///    (no 0px page, no 420px shimmer guess — 390 wide -> 585 tall).
/// 2. Pages occupy serial positions 1, 2, 3, ... from the first frame.
/// 3. A loaded image resizes its slot ONCE to its true aspect.
/// 4. A late image — including one completing OUT OF ORDER (page 3
///    before page 1) and one completing while it sits ABOVE the
///    viewport — moves the pages below it by exactly the resize delta,
///    once, and never changes the scroll OFFSET value.
/// 5. Mixed-aspect consecutive pages render at a uniform full width
///    with no letterbox: each slot's aspect equals its image's true
///    aspect, so the painted image fills the whole slot.
/// 6. The paged slot fills the viewport before and after load.
/// 7. A failed page keeps its reserved size (error tile in place).
///
/// Run with: flutter test test/reader_serial_pages_test.dart
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xcomix/fx.dart';
import 'package:xcomix/screens/reader.dart';

/// An [ImageProvider] that decodes only when the test completes
/// [completer] — the reader's real providers ([ScrapedImageProvider],
/// [FileImage]) are both `MultiFrameImageStreamCompleter`-based and
/// never emit chunk events, so this mirrors their timing behaviour:
/// nothing arrives until the bytes do, then the whole frame at once.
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

/// 1x1 transparent PNG bytes (the same bytes flutter_test's
/// `kTransparentImage` carries; this SDK's flutter_test does not export
/// it, so they are inlined here).
final Uint8List _onePxPng = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8Xw8AAwMCAO+ip1sAAAAASUVORK5CYII=');

/// Solid PNG bytes of exactly [width]x[height] pixels (drawn with
/// dart:ui so tests can use pages of any aspect, not just the 1x1).
/// Must run inside runAsync: rasterization is real async work.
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

  group('readerPagePlaceholderHeight', () {
    test('phone width reserves a 2:3 manga page', () {
      expect(readerPagePlaceholderHeight(390), 585);
      expect(readerPagePlaceholderHeight(800), 1200);
      expect(kReaderPageAspectRatio, 2 / 3);
    });
  });

  group('ReaderPageImage — webtoon slot', () {
    testWidgets('reserves full size before the image loads',
        (tester) async {
      final completer = Completer<Uint8List>();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: pageWidth,
                child: ReaderPageImage(
                  imageProvider: _ControlledImageProvider(completer),
                  pageNumber: 1,
                  paged: false,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      // Not 0px (the old bug) and not the old 420px shimmer guess:
      // the slot is already its final size, shimmer filling it.
      expect(tester.getSize(find.byType(ReaderPageImage)),
          const Size(pageWidth, slotHeight));
      expect(find.byType(ShimmerBox), findsOneWidget);
      expect(find.text('Page 1 failed to load'), findsNothing);
    });

    testWidgets('a loaded image resizes the slot once to its true '
        'aspect', (tester) async {
      // v1.4.3: the fixed 2:3 slot is only the placeholder. A 1x1
      // image (aspect 1:1) resizes its slot to 390x390 — that is what
      // makes it render full-width instead of letterboxed. (v1.4.2
      // asserted the opposite: the slot stayed 390x585. That was the
      // "not perfect fit" bug: the slot was uniform but the rendered
      // image inside it was not.)
      // NOTE: the image must be a generated PNG, not the hardcoded
      // 1x1 transparent stub below: in the flutter_test environment
      // a separately-attached ImageStreamListener never fires for
      // those exact stub bytes (verified: a plain MemoryImage + a
      // separate listener also never fires for them, while the Image
      // widget itself still renders — a test-env codec quirk, not a
      // reader bug). A generated 1x1 exercises the real path.
      final completer = Completer<Uint8List>();
      final squarePng = await tester.runAsync(() => _png(1, 1));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: pageWidth,
                child: ReaderPageImage(
                  imageProvider: _ControlledImageProvider(completer),
                  pageNumber: 1,
                  paged: false,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.getSize(find.byType(ReaderPageImage)),
          const Size(pageWidth, slotHeight));
      await tester.runAsync(() async {
        completer.complete(squarePng!);
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      for (var i = 0;
          i < 20 && find.byType(ShimmerBox).evaluate().isNotEmpty;
          i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.byType(ShimmerBox), findsNothing,
          reason: 'the 1x1 image must have loaded');
      // One more frame: the aspect resize lands via setState on the
      // same image arrival as the shimmer clearing, a pump later.
      await tester.pump();
      expect(tester.getSize(find.byType(ReaderPageImage)),
          const Size(pageWidth, pageWidth),
          reason: 'a 1:1 image resizes its 2:3 slot to 390x390');
    });

    testWidgets('a failed page keeps its reserved size', (tester) async {
      final completer = Completer<Uint8List>();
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
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.runAsync(() async {
        completer.completeError(Exception('boom'));
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      for (var i = 0;
          i < 20 && find.text('Page 2 failed to load').evaluate().isEmpty;
          i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('Page 2 failed to load'), findsOneWidget);
      // The old error tile was 300px tall vs the 420px shimmer vs the
      // natural image height — a failure shifted layout. Now it holds
      // the same slot (a failed page never learns a true aspect, so
      // the 2:3 placeholder stands).
      expect(tester.getSize(find.byType(ReaderPageImage)),
          const Size(pageWidth, slotHeight));
    });
  });

  group('ReaderPageImage — uniform full width (v1.4.3)', () {
    testWidgets('mixed-aspect consecutive pages render at uniform '
        'full width, no letterbox', (tester) async {
      // The reported case: two consecutive pages whose true aspects
      // differ — a tall 1:2 page and a wide 2:1 page. Under the fixed
      // 2:3 slot the tall page painted 292px wide (black side bars)
      // and the wide page painted 390x195 inside a 390x585 slot (top
      // and bottom bars). Now each slot resizes to its page's true
      // aspect, so BoxFit.contain paints full-bleed in both: both
      // rendered images span the full 390 width, adjacent with no gap.
      tester.view.physicalSize = const Size(pageWidth, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final tallPng = await tester.runAsync(() => _png(100, 200));
      final widePng = await tester.runAsync(() => _png(200, 100));
      final completers =
          List.generate(2, (_) => Completer<Uint8List>());

      Future<void> completePage(int index, Uint8List bytes) async {
        await tester.runAsync(() async {
          completers[index].complete(bytes);
          await Future<void>.delayed(const Duration(milliseconds: 300));
        });
        for (var i = 0;
            i < 20 && find.byType(ShimmerBox).evaluate().isNotEmpty;
            i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        await tester.pump();
      }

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

      Offset top(int page) =>
          tester.getTopLeft(find.byKey(ValueKey('page-$page')));
      Size size(int page) =>
          tester.getSize(find.byKey(ValueKey('page-$page')));

      // Before load: both slots reserve the 2:3 placeholder.
      expect(find.byType(ShimmerBox), findsNWidgets(2));
      expect(size(1), const Size(pageWidth, slotHeight));
      expect(size(2), const Size(pageWidth, slotHeight));
      expect(top(2), const Offset(0, slotHeight));

      await completePage(0, tallPng!);
      await completePage(1, widePng!);
      expect(find.byType(ShimmerBox), findsNothing);

      // Each slot's aspect now equals its image's true aspect, so
      // BoxFit.contain paints full-bleed — no letterbox bars on any
      // side. Both rendered images are the full 390 wide.
      expect(size(1), const Size(pageWidth, 780),
          reason: '1:2 page renders 390 wide x 780 tall');
      expect(size(2), const Size(pageWidth, 195),
          reason: '2:1 page renders 390 wide x 195 tall');
      // Adjacent, no gap between the two rendered pages.
      expect(top(2), const Offset(0, 780));
      // The Image widgets themselves fill their slots exactly.
      expect(tester.getSize(find.byType(Image).at(0)),
          const Size(pageWidth, 780));
      expect(tester.getSize(find.byType(Image).at(1)),
          const Size(pageWidth, 195));
    });
  });

  group('ReaderPageImage — serial order, no scroll jump', () {
    testWidgets(
        'pages sit in serial order and late out-of-order loads move '
        'pages by exactly the resize delta, never the offset',
        (tester) async {
      // Viewport 1200 tall so all three slots are built from the
      // first frame: a ListView only builds cached items, so with a
      // phone-height viewport the third slot would be built once
      // scrolled near it — at the same placeholder size. The scroll
      // assertions below still exercise a real scroll offset.
      tester.view.physicalSize = const Size(pageWidth, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      // Mixed aspects: page 1 tall (1:2 -> 780), page 2 exactly 2:3
      // (585 — no resize, the control case), page 3 square (1:1 ->
      // 390). Totals stay above the 1200 viewport at every step, so
      // the scroll offset is never clamped by a shrinking chapter.
      final tallPng = await tester.runAsync(() => _png(100, 200));
      final ratioPng = await tester.runAsync(() => _png(200, 300));
      final squarePng = await tester.runAsync(() => _png(100, 100));
      final bytes = [tallPng!, ratioPng!, squarePng!];
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      final completers =
          List.generate(3, (_) => Completer<Uint8List>());

      Future<void> completePage(int index) async {
        final before = find.byType(ShimmerBox).evaluate().length;
        await tester.runAsync(() async {
          completers[index].complete(bytes[index]);
          await Future<void>.delayed(const Duration(milliseconds: 300));
        });
        // Pump until this page's shimmer is gone (or 2s, then the
        // expects below fail with a clear message).
        for (var i = 0;
            i < 20 &&
                find.byType(ShimmerBox).evaluate().length >= before;
            i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        // One more frame: the aspect resize lands via setState on the
        // same image arrival, and the size asserts below read it.
        await tester.pump();
      }

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            // Same shape as _buildWebtoonReader: a ListView.builder of
            // page slots with the reader's 1200px cache extent.
            body: ListView.builder(
              controller: scroll,
              cacheExtent: 1200,
              padding: EdgeInsets.zero,
              itemCount: 3,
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

      Offset top(int page) =>
          tester.getTopLeft(find.byKey(ValueKey('page-$page')));
      Size size(int page) =>
          tester.getSize(find.byKey(ValueKey('page-$page')));

      // Before ANY image loads: all three slots already exist, in
      // serial order, each at the 2:3 placeholder size. No 0px gaps
      // that later "suddenly fill".
      expect(find.byType(ShimmerBox), findsNWidgets(3));
      expect(top(1), const Offset(0, 0));
      expect(top(2), const Offset(0, slotHeight));
      expect(top(3), const Offset(0, slotHeight * 2));
      for (var p = 1; p <= 3; p++) {
        expect(size(p), const Size(pageWidth, slotHeight));
      }
      expect(scroll.offset, 0.0);

      // Scroll 200px so page 1 sits partly ABOVE the viewport — the
      // case that used to yank the page being read when the page above
      // it grew.
      const scrolledTo = 200.0;
      scroll.jumpTo(scrolledTo);
      await tester.pump();
      expect(top(1), const Offset(0, -scrolledTo));
      expect(top(2), const Offset(0, slotHeight - scrolledTo));
      expect(top(3), const Offset(0, slotHeight * 2 - scrolledTo));
      expect(scroll.offset, scrolledTo);

      // Complete page 1 (above the viewport) FIRST, then page 3 —
      // deliberately out of order, the old pop-in pattern.
      // Page 1 resizes 585 -> 780 (+195): the pages below it move
      // down by exactly that delta, ONCE. The scroll OFFSET value
      // itself never changes.
      await completePage(0);
      expect(find.byType(ShimmerBox), findsNWidgets(2),
          reason: 'page 1 must have loaded');
      expect(scroll.offset, scrolledTo,
          reason: 'the scroll offset value must not move when a page '
              'above the viewport resizes');
      expect(size(1), const Size(pageWidth, 780));
      expect(top(2), const Offset(0, 780 - scrolledTo),
          reason: 'page 2 moves down by exactly the +195 resize delta');
      expect(top(3), const Offset(0, 780 + 585 - scrolledTo));

      await completePage(2);
      expect(find.byType(ShimmerBox), findsNWidgets(1),
          reason: 'page 3 must have loaded out of order');
      expect(scroll.offset, scrolledTo);
      expect(size(3), const Size(pageWidth, 390));
      // Page 3's own resize does not move its own top.
      expect(top(3), const Offset(0, 780 + 585 - scrolledTo));
      expect(top(2), const Offset(0, 780 - scrolledTo));

      // Finally page 2: its true aspect IS 2:3, so no resize at all —
      // nothing moves.
      await completePage(1);
      expect(find.byType(ShimmerBox), findsNothing);
      expect(scroll.offset, scrolledTo);
      expect(top(1), const Offset(0, -scrolledTo));
      expect(top(2), const Offset(0, 780 - scrolledTo));
      expect(top(3), const Offset(0, 780 + 585 - scrolledTo));
      expect(size(1), const Size(pageWidth, 780));
      expect(size(2), const Size(pageWidth, 585));
      expect(size(3), const Size(pageWidth, 390));
    });
  });

  group('ReaderPageImage — paged slot', () {
    testWidgets('fills the viewport before and after load',
        (tester) async {
      tester.view.physicalSize = const Size(pageWidth, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final completer = Completer<Uint8List>();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ReaderPageImage(
              imageProvider: _ControlledImageProvider(completer),
              pageNumber: 1,
              paged: true,
            ),
          ),
        ),
      );
      await tester.pump();
      // Paged never had a height jump (full-screen box), but the old
      // loadingBuilder returned a blank 0-content page while loading.
      // The shimmer must fill the viewport from frame one.
      expect(tester.getSize(find.byType(ReaderPageImage)),
          const Size(pageWidth, 844));
      expect(find.byType(ShimmerBox), findsOneWidget);

      await tester.runAsync(() async {
        completer.complete(_onePxPng);
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      for (var i = 0;
          i < 20 && find.byType(ShimmerBox).evaluate().isNotEmpty;
          i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.byType(ShimmerBox), findsNothing);
      expect(tester.getSize(find.byType(ReaderPageImage)),
          const Size(pageWidth, 844));
    });
  });
}
