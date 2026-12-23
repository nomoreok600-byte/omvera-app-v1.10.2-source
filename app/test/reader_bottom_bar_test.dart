/// Visual verification for the reader bottom bar redesign (v1.4.1).
///
/// The user reported the bottom page section "looks like shit": a
/// gradient "Page 3 / 165" pill and a 3px progress track whose 2% fill
/// read as a broken sliver. The bar is now a solid progress bar with
/// a knob plus plain "3 / 165" text — no gradient, no pill.
///
/// Goldens render the row inside a replica of the real bar panel
/// (same near-opaque fill 0xF20A0D1F, radius 18, padding) on the
/// #030409 reader background at phone width (390). Run with:
///   flutter test test/reader_bottom_bar_test.dart
/// First run creates the goldens (and fails); inspect the PNGs in
/// test/goldens/ with your own eyes, then re-run to pass.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xcomix/screens/reader.dart';
import 'package:xcomix/theme.dart';

/// The real bar panel, replicated for the golden: same fill, radius,
/// padding and background as _bottomBar's GlassPanel on #030409.
Widget barPanel(Widget child) {
  return MaterialApp(
    theme: XcomixTheme.themeFor(false),
    home: Scaffold(
      backgroundColor: XcomixTheme.readerBackground,
      body: Center(
        child: SizedBox(
          width: 390,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
              decoration: BoxDecoration(
                color: const Color(0xF20A0D1F),
                borderRadius: BorderRadius.circular(18),
              ),
              child: child,
            ),
          ),
        ),
      ),
    ),
  );
}

void main() {
  // Load the real Roboto weights so goldens render actual glyphs
  // instead of tofu blocks (flutter test has no system fonts).
  setUpAll(() async {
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
  });

  group('ReaderProgressRow goldens (phone width)', () {
    testWidgets('page 3 of 165 — the reported case', (tester) async {
      await tester.pumpWidget(barPanel(const ReaderProgressRow(
        current: 3,
        total: 165,
        fraction: 3 / 165,
        fillColor: XcomixTheme.cyan,
      )));
      await tester.pumpAndSettle();
      await expectLater(
        find.byType(ReaderProgressRow),
        matchesGoldenFile('goldens/reader_bottom_bar_3_of_165.png'),
      );
    });

    testWidgets('page 82 of 165 — half way', (tester) async {
      await tester.pumpWidget(barPanel(const ReaderProgressRow(
        current: 82,
        total: 165,
        fraction: 82 / 165,
        fillColor: XcomixTheme.cyan,
      )));
      await tester.pumpAndSettle();
      await expectLater(
        find.byType(ReaderProgressRow),
        matchesGoldenFile('goldens/reader_bottom_bar_82_of_165.png'),
      );
    });

    testWidgets('page 165 of 165 — complete', (tester) async {
      await tester.pumpWidget(barPanel(const ReaderProgressRow(
        current: 165,
        total: 165,
        fraction: 1.0,
        fillColor: XcomixTheme.cyan,
      )));
      await tester.pumpAndSettle();
      await expectLater(
        find.byType(ReaderProgressRow),
        matchesGoldenFile('goldens/reader_bottom_bar_165_of_165.png'),
      );
    });

    testWidgets('single page chapter', (tester) async {
      await tester.pumpWidget(barPanel(const ReaderProgressRow(
        current: 1,
        total: 1,
        fraction: 1.0,
        fillColor: XcomixTheme.cyan,
      )));
      await tester.pumpAndSettle();
      await expectLater(
        find.byType(ReaderProgressRow),
        matchesGoldenFile('goldens/reader_bottom_bar_1_of_1.png'),
      );
    });
  });

  group('ReaderProgressRow rules', () {
    testWidgets('shows plain count, no gradient anywhere', (tester) async {
      await tester.pumpWidget(barPanel(const ReaderProgressRow(
        current: 3,
        total: 165,
        fraction: 3 / 165,
        fillColor: XcomixTheme.cyan,
      )));
      await tester.pumpAndSettle();
      expect(find.text('3 / 165'), findsOneWidget);
      // The old pill text must be gone.
      expect(find.text('Page 3 / 165'), findsNothing);
      // No gradient decoration anywhere in the row's subtree.
      var gradients = 0;
      void visit(Element e) {
        final w = e.widget;
        if (w is Container) {
          final d = w.decoration;
          if (d is BoxDecoration && d.gradient != null) gradients++;
        }
        e.visitChildren(visit);
      }
      find
          .byType(ReaderProgressRow)
          .evaluate()
          .forEach(visit);
      expect(gradients, 0, reason: 'the progress row must contain no gradient');
    });
  });

  group('webtoonPageFromFraction', () {
    test('edges and middle', () {
      expect(webtoonPageFromFraction(0.0, 165), 1);
      expect(webtoonPageFromFraction(1.0, 165), 165);
      expect(webtoonPageFromFraction(0.5, 165), 83);
      expect(webtoonPageFromFraction(0.018, 165), 3);
      expect(webtoonPageFromFraction(0.0, 1), 1);
      expect(webtoonPageFromFraction(1.0, 1), 1);
      expect(webtoonPageFromFraction(-0.5, 165), 1);
      expect(webtoonPageFromFraction(1.5, 165), 165);
      expect(webtoonPageFromFraction(0.5, 0), 1);
    });
  });
}
