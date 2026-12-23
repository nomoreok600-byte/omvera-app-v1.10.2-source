// v1.9.1 NOVEL READER CONTROLS: every control tapped — center/side
// tap zones, prev/next direction with a newest-first chapter list,
// auto-scroll start/pause/drag-stop, settings theme + all sliders
// apply and persist, chapter drawer order/select/close, Novel info
// (pop when opened from detail, push otherwise), back, end-card
// next/prev/info, and error-card retry/info/back.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/novels/novel_downloads.dart';
import 'package:xcomix/novels/novel_reader.dart';
import 'package:xcomix/screens/detail.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

class _FakePathProvider extends PathProviderPlatform {
  _FakePathProvider(this.docsPath);
  final String docsPath;
  @override
  Future<String?> getApplicationDocumentsPath() async => docsPath;
  @override
  Future<String?> getTemporaryPath() async => docsPath;
}

const _mangaId = 'fwn-net--shadow-slave';

Manga _novel() => Manga(
      id: _mangaId,
      slug: 'shadow-slave',
      title: 'Shadow Slave',
      coverUrl: '',
      status: 'Ongoing',
      type: 'Novel',
      source: 'fwn-net',
      sourceUrl: 'https://freewebnovel.net/shadow-slave.html',
      isAdult: false,
    );

Chapter _chapter(int n) => Chapter(
      id: 'https://freewebnovel.net/shadow-slave/chapter-$n.html',
      mangaId: _mangaId,
      number: '$n',
      title: 'Chapter $n',
    );

class _Harness {
  _Harness(this.store, this.manga, this.chapters);
  final AppStore store;
  final Manga manga;

  /// Ascending, chapter 1 first.
  final List<Chapter> chapters;
}

Future<_Harness> _setup(
  WidgetTester tester, {
  int chapterCount = 3,
  int paragraphs = 40,
  Set<int> skipDownload = const {},
}) async {
  SharedPreferences.setMockInitialValues({});
  // 540 wide: DetailScreen (pushed by Novel info) overflows a row
  // by 91px at 400 wide — pre-existing, outside this file's scope.
  tester.view.physicalSize = const Size(540, 960);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final dir = (await tester
      .runAsync(() => Directory.systemTemp.createTemp('novel_v191_')))!;
  addTearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });
  PathProviderPlatform.instance = _FakePathProvider(dir.path);
  final store = AppStore();
  await tester.runAsync(() => store.init());
  final manga = _novel();
  final chapters = [for (var n = 1; n <= chapterCount; n++) _chapter(n)];
  // Pre-download so the reader opens offline instantly.
  NovelDownloads.instance.resetForTest();
  final toDownload = [
    for (final c in chapters)
      if (!skipDownload.contains(int.parse(c.number))) c
  ];
  final result =
      await tester.runAsync(() => NovelDownloads.instance.downloadChapters(
            manga,
            toDownload,
            fetch: (c) async => [
              for (var i = 0; i < paragraphs; i++)
                'Chapter ${c.number} paragraph $i. The nightmare stretched '
                    'on, long enough to fill the page with clean readable '
                    'text for the reader control tests.'
            ],
          ));
  expect(result!.done, toDownload.length);
  expect(result.failed, 0);
  return _Harness(store, manga, chapters);
}

/// Reader load does real file IO (downloaded paragraphs); let it
/// complete on the real event loop, then flush frames.
Future<void> _settleLoad(WidgetTester tester) async {
  await tester
      .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 500)));
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _pumpReader(
  WidgetTester tester,
  _Harness h, {
  int current = 2,
  bool openedFromDetail = false,
  bool placeholder = false,
}) async {
  // Detail displays newest-first; hand the reader that order on
  // purpose — it must normalize to ascending itself.
  final newestFirst = h.chapters.reversed.toList();
  final reader = NovelReaderScreen(
    manga: h.manga,
    chapter: _chapter(current),
    allChapters: newestFirst,
    openedFromDetail: openedFromDetail,
  );
  await tester.runAsync(() async {
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: h.store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: placeholder
              ? Builder(
                  builder: (context) => Scaffold(
                    body: Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text('DETAIL PLACEHOLDER'),
                          FilledButton(
                            onPressed: () => Navigator.of(context).push(
                                MaterialPageRoute(builder: (_) => reader)),
                            child: const Text('Open reader'),
                          ),
                        ],
                      ),
                    ),
                  ),
                )
              : reader,
        ),
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 600));
  });
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump(const Duration(milliseconds: 400));
  if (placeholder) {
    await _openFromPlaceholder(tester);
  }
}

/// Tap that starts a chapter load. The tap (and the frame that
/// builds a pushed reader) must run inside runAsync: downloaded-
/// paragraph file IO initiated in the fake-async zone never
/// completes, leaving the reader on its spinner.
Future<void> _openFromPlaceholder(WidgetTester tester) async {
  await tester.runAsync(() async {
    await tester.tap(find.text('Open reader'));
    await tester.pump(const Duration(milliseconds: 400));
    await Future<void>.delayed(const Duration(milliseconds: 700));
  });
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump(const Duration(milliseconds: 400));
}

void _expectChapter(int n) {
  expect(find.textContaining('Chapter $n paragraph 0'), findsWidgets,
      reason: 'reader should be showing chapter $n');
}

bool _enabled(WidgetTester tester, String key) =>
    tester.widget<TextButton>(find.byKey(Key(key))).onPressed != null;

double _offset(WidgetTester tester) => tester
    .state<ScrollableState>(find.byType(Scrollable).first)
    .position
    .pixels;

Future<void> _tapAndLoad(WidgetTester tester, Finder finder) async {
  await tester.runAsync(() async {
    await tester.tap(finder);
    await Future<void>.delayed(const Duration(milliseconds: 700));
  });
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('chapter order normalization', () {
    test('newest-first input becomes ascending, deduped, current kept', () {
      final normalized = normalizeNovelChapters(
        [_chapter(3), _chapter(2), _chapter(2), _chapter(1)],
        ensure: _chapter(2),
      );
      expect(normalized.map((c) => c.number), ['1', '2', '3']);
    });

    test('decimal numbers sort; missing current chapter is inserted', () {
      Chapter ch(String number, String title) => Chapter(
          id: 'id-$number-$title',
          mangaId: _mangaId,
          number: number,
          title: title);
      final normalized = normalizeNovelChapters(
        [ch('2', 'Chapter 2'), ch('1.5', 'Chapter 1.5')],
        ensure: ch('1', 'Chapter 1'),
      );
      expect(normalized.map((c) => c.number), ['1', '1.5', '2']);
    });
  });

  group('reader controls', () {
    testWidgets('prev/next direction with newest-first input', (tester) async {
      final h = await _setup(tester);
      await _pumpReader(tester, h, current: 2);
      _expectChapter(2);
      expect(find.text('Prev'), findsOneWidget);
      expect(find.text('Next'), findsOneWidget);
      expect(find.text('Auto'), findsOneWidget);
      expect(find.textContaining('Ch. 2'), findsOneWidget);
      expect(_enabled(tester, 'novel-reader-prev'), isTrue);
      expect(_enabled(tester, 'novel-reader-next'), isTrue);

      // Next must go to the NEWER chapter even though the caller
      // handed over a newest-first list.
      await _tapAndLoad(tester, find.byKey(const Key('novel-reader-next')));
      _expectChapter(3);
      expect(_enabled(tester, 'novel-reader-next'), isFalse,
          reason: 'next disabled only at the latest chapter');
      expect(_enabled(tester, 'novel-reader-prev'), isTrue);

      await _tapAndLoad(tester, find.byKey(const Key('novel-reader-prev')));
      _expectChapter(2);
      await _tapAndLoad(tester, find.byKey(const Key('novel-reader-prev')));
      _expectChapter(1);
      expect(_enabled(tester, 'novel-reader-prev'), isFalse,
          reason: 'prev disabled only at chapter 1');
      expect(_enabled(tester, 'novel-reader-next'), isTrue);

      await _tapAndLoad(tester, find.byKey(const Key('novel-reader-next')));
      _expectChapter(2);
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('center tap toggles chrome; side taps page', (tester) async {
      final h = await _setup(tester);
      await _pumpReader(tester, h, current: 2);
      _expectChapter(2);
      expect(find.byKey(const Key('novel-reader-info')), findsOneWidget);

      // Center tap on the words hides the chrome, again shows it.
      await tester.tapAt(const Offset(270, 480));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const Key('novel-reader-info')), findsNothing);
      expect(find.byKey(const Key('novel-reader-next')), findsNothing);
      await tester.tapAt(const Offset(270, 480));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const Key('novel-reader-info')), findsOneWidget);

      // Right side pages forward, left side pages back.
      final start = _offset(tester);
      await tester.tapAt(const Offset(500, 480));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      final paged = _offset(tester);
      expect(paged, greaterThan(start + 100));
      expect(find.textContaining('0%'), findsNothing,
          reason: 'progress moved off 0%');

      await tester.tapAt(const Offset(40, 480));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      expect(_offset(tester), lessThan(paged - 100));
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('auto-scroll starts, pauses, and stops on drag',
        (tester) async {
      final h = await _setup(tester);
      await _pumpReader(tester, h, current: 2);
      _expectChapter(2);

      await tester.tap(find.byKey(const Key('novel-reader-auto')));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Pause'), findsOneWidget);
      final start = _offset(tester);
      await tester.pump(const Duration(seconds: 2));
      final scrolled = _offset(tester);
      expect(scrolled, greaterThan(start + 30),
          reason: 'auto-scroll moved the text');

      await tester.tap(find.byKey(const Key('novel-reader-auto')));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Auto'), findsOneWidget);
      final pausedAt = _offset(tester);
      await tester.pump(const Duration(seconds: 1));
      expect(_offset(tester), closeTo(pausedAt, 1),
          reason: 'paused auto-scroll stays put');

      // A finger drag takes over and stops auto-scroll.
      await tester.tap(find.byKey(const Key('novel-reader-auto')));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Pause'), findsOneWidget);
      await tester.drag(find.byType(ListView), const Offset(0, -250));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Auto'), findsOneWidget,
          reason: 'drag stopped auto-scroll');
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('settings: theme chip and every slider apply + persist',
        (tester) async {
      final h = await _setup(tester);
      await _pumpReader(tester, h, current: 2);
      _expectChapter(2);

      await tester.tap(find.byKey(const Key('novel-reader-settings')));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Reading settings'), findsOneWidget);
      for (final label in [
        'Font size',
        'Line spacing',
        'Paragraph gap',
        'Brightness',
        'Auto-scroll',
      ]) {
        expect(find.text(label), findsOneWidget, reason: label);
      }
      expect(find.byType(Slider), findsNWidgets(5));

      // Theme chip recolors the reader behind the sheet.
      await tester.tap(find.byKey(const Key('novel-theme-sepia')));
      await tester.pump(const Duration(milliseconds: 300));
      expect(
          tester
              .widget<ChoiceChip>(find.byKey(const Key('novel-theme-sepia')))
              .selected,
          isTrue);
      expect(
          tester.widget<Scaffold>(find.byType(Scaffold).first).backgroundColor,
          const Color(0xFFF3E7CF));

      // Every slider moves its persisted value.
      for (final key in [
        'novel-setting-font',
        'novel-setting-line',
        'novel-setting-para',
        'novel-setting-speed',
      ]) {
        await tester.drag(find.byKey(Key(key)), const Offset(80, 0));
        await tester.pump(const Duration(milliseconds: 200));
      }
      // Brightness starts at full; dragging left dims the reader.
      await tester.drag(
          find.byKey(const Key('novel-setting-bright')), const Offset(-80, 0));
      await tester.pump(const Duration(milliseconds: 300));

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('xcomix_novel_reader_theme'), 'sepia');
      expect(prefs.getDouble('xcomix_novel_reader_font'), greaterThan(18));
      expect(prefs.getDouble('xcomix_novel_reader_line'), greaterThan(1.7));
      expect(prefs.getDouble('xcomix_novel_reader_para'), greaterThan(14));
      expect(prefs.getDouble('xcomix_novel_reader_speed'), greaterThan(42));
      expect(prefs.getDouble('xcomix_novel_reader_bright'), greaterThan(0));

      // Font size visibly applied to the paragraphs.
      await tester.tap(find.byKey(const Key('novel-reader-settings-close')));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Font size'), findsNothing);
      final paragraph = tester
          .widget<Text>(find.textContaining('Chapter 2 paragraph 0').first);
      expect(paragraph.style!.fontSize, greaterThan(18));
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('chapter drawer: ascending, select, close', (tester) async {
      final h = await _setup(tester);
      await _pumpReader(tester, h, current: 2);
      _expectChapter(2);

      await tester.tap(find.byKey(const Key('novel-reader-chapters')));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const Key('novel-reader-drawer-info')), findsOneWidget);
      final dy1 = tester
          .getCenter(find.byKey(ValueKey('novel-drawer-${_chapter(1).id}')))
          .dy;
      final dy2 = tester
          .getCenter(find.byKey(ValueKey('novel-drawer-${_chapter(2).id}')))
          .dy;
      final dy3 = tester
          .getCenter(find.byKey(ValueKey('novel-drawer-${_chapter(3).id}')))
          .dy;
      expect(dy1, lessThan(dy2), reason: 'drawer ascending');
      expect(dy2, lessThan(dy3), reason: 'drawer ascending');

      await _tapAndLoad(
          tester, find.byKey(ValueKey('novel-drawer-${_chapter(3).id}')));
      _expectChapter(3);
      expect(find.byKey(const Key('novel-reader-drawer-info')), findsNothing);

      // Reopen and close without changing chapter.
      await tester.tap(find.byKey(const Key('novel-reader-chapters')));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byKey(const Key('novel-reader-drawer-close')));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const Key('novel-reader-drawer-info')), findsNothing);
      _expectChapter(3);
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('back and Novel info pop when opened from detail',
        (tester) async {
      final h = await _setup(tester);
      await _pumpReader(tester, h,
          current: 2, openedFromDetail: true, placeholder: true);
      _expectChapter(2);

      await tester.tap(find.byKey(const Key('novel-reader-back')));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('DETAIL PLACEHOLDER'), findsOneWidget);
      expect(find.byType(NovelReaderScreen), findsNothing);

      await _openFromPlaceholder(tester);
      _expectChapter(2);
      await tester.tap(find.byKey(const Key('novel-reader-info')));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('DETAIL PLACEHOLDER'), findsOneWidget,
          reason: 'info pops back to the detail it came from');
      expect(find.byType(DetailScreen), findsNothing,
          reason: 'no duplicate detail pushed');
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('Novel info pushes detail when opened elsewhere',
        (tester) async {
      final h = await _setup(tester);
      await _pumpReader(tester, h, current: 2);
      _expectChapter(2);

      await tester.tap(find.byKey(const Key('novel-reader-info')));
      await tester.pump(const Duration(milliseconds: 400));
      await _settleLoad(tester);
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 500));
      }
      expect(find.byType(DetailScreen), findsOneWidget);

      Navigator.of(tester.element(find.byType(DetailScreen))).pop();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(DetailScreen), findsNothing);
      _expectChapter(2);
      // Flush any detail-load deadline timers still in flight.
      await tester.pump(const Duration(seconds: 120));
    });

    testWidgets('end card next, previous and Novel info are tappable',
        (tester) async {
      final h = await _setup(tester, paragraphs: 3);
      await _pumpReader(tester, h,
          current: 2, openedFromDetail: true, placeholder: true);
      _expectChapter(2);

      await tester
          .ensureVisible(find.byKey(const Key('novel-reader-end-next')));
      await tester.pump(const Duration(milliseconds: 300));
      await _tapAndLoad(tester, find.byKey(const Key('novel-reader-end-next')));
      _expectChapter(3);
      expect(find.text('You are at the latest chapter.'), findsOneWidget);

      await tester
          .ensureVisible(find.byKey(const Key('novel-reader-end-prev')));
      await tester.pump(const Duration(milliseconds: 300));
      await _tapAndLoad(tester, find.byKey(const Key('novel-reader-end-prev')));
      _expectChapter(2);

      await tester
          .ensureVisible(find.byKey(const Key('novel-reader-end-info')));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byKey(const Key('novel-reader-end-info')));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('DETAIL PLACEHOLDER'), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('error card retry, Novel info and back are tappable',
        (tester) async {
      final h = await _setup(tester, skipDownload: {2});
      await _pumpReader(tester, h, current: 2, placeholder: true);
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 500));
        if (find
            .byKey(const Key('novel-reader-error-retry'))
            .evaluate()
            .isNotEmpty) {
          break;
        }
      }
      expect(find.byKey(const Key('novel-reader-error-retry')), findsOneWidget);
      expect(find.byKey(const Key('novel-reader-error-info')), findsOneWidget);
      expect(find.byKey(const Key('novel-reader-error-back')), findsOneWidget);

      // Retry really re-runs the load (and fails again offline).
      await tester.tap(find.byKey(const Key('novel-reader-error-retry')));
      await tester.pump(const Duration(milliseconds: 300));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 500));
        if (find
            .byKey(const Key('novel-reader-error-retry'))
            .evaluate()
            .isNotEmpty) {
          break;
        }
      }
      expect(find.byKey(const Key('novel-reader-error-retry')), findsOneWidget);

      await tester.tap(find.byKey(const Key('novel-reader-error-info')));
      await tester.pump(const Duration(milliseconds: 400));
      await _settleLoad(tester);
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 500));
      }
      expect(find.byType(DetailScreen), findsOneWidget);
      Navigator.of(tester.element(find.byType(DetailScreen))).pop();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const Key('novel-reader-error-back')), findsOneWidget);

      await tester.tap(find.byKey(const Key('novel-reader-error-back')));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('DETAIL PLACEHOLDER'), findsOneWidget);
      // Flush any load deadline timers still in flight.
      await tester.pump(const Duration(seconds: 120));
    });
  });
}
