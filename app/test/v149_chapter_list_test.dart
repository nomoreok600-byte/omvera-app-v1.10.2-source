// v1.4.9 Issue 3 + Issue 4 regression tests (detail chapter list).
//
// Issue 3 — CHAPTER LIST PAGINATION BLANKS THE SCREEN. The user's
// video (Nagatoro, 207 chapters) showed the chapter list going to a
// BLACK screen while scrolling (frames seq012–016), with rows coming
// back DIMMED/faded (seq014, seq017, seq018). Root cause, verified
// in code: there was NO pagination in the list at all — all 207 rows
// were one SliverList — but every row was wrapped in `Entrance`
// (lib/fx.dart), which starts at Opacity 0 and fades in over 450ms
// after a delay of up to 360ms. SliverChildBuilderDelegate builds
// rows lazily, so during a fast scroll every newly visible row was a
// fresh row at opacity ~0: a viewport full of transparent rows on a
// near-black background reads as a black screen, and rows caught
// mid-fade read as dimmed. The lone grey dot in the black frames is
// the screen recording's touch indicator, not an app spinner — the
// detail screen never had a spinner in the chapter list. Fix
// (lib/screens/detail.dart only): rows render fully opaque on first
// build (Entrance removed from chapter rows), and the already-loaded
// list is windowed — first 50 rows, then 50 more appended per page
// as a bottom sentinel scrolls into view, with only a small
// "Loading more chapters…" indicator at the bottom. Already-loaded
// rows are never removed or rebuilt by paging.
//
// Issue 4 — CHAPTER .5 SORTING. VERDICT: NOT A BUG, no fix. The
// comparator is numeric (compareChapterNumbers, lib/sources/
// common.dart: double.tryParse compare), every source sorts ascending
// with it, and detail.dart reverses for the newest-first display —
// so the shown order is strictly descending numeric and 9.9 comes
// before 9.5. The frames agree: seq014 shows 96, 95, 94.5, 94;
// seq017 shows 26, 25, 24, 23.9, 23.4, 23.3, 23.2, 23.1, 23; seq018
// shows 10.4, 10.3, 10.2, 10.1. No supplied frame shows the 9.x
// range at full opacity, so the "9.5 before 9.9" report is most
// plausibly a mid-fade misread while 9.9 was still at opacity 0.
// The test below pins the correct order so any future regression is
// caught.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/downloads.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/detail.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

MangaDetail _nagatoroDetail({List<String>? numbers}) {
  final manga = makeManga(
    source: 'mangatown',
    sourceUrl: 'https://www.mangatown.com/manga/please_dont_bully_me_nagatoro',
    title: "Please don't bully me, Nagatoro",
    coverUrl: '',
    status: 'Ongoing',
    type: 'Manga',
    genres: ['Comedy', 'Romance', 'School Life'],
  );
  // Source order is ASCENDING (what every source parser returns);
  // detail.dart reverses it for the newest-first display.
  final nums = numbers ??
      List<String>.generate(207, (i) => '${i + 1}');
  final chapters = nums
      .map((n) => Chapter(
            id: '${manga.sourceUrl}/c$n',
            mangaId: manga.id,
            number: n,
            title: 'Nagatoro Ch. $n',
          ))
      .toList();
  return MangaDetail(
    manga: manga,
    genres: const [],
    chapters: chapters,
    author: '774 House (774)',
    synopsis: 'Nagatoro is a freshman girl in high school who loves '
        'bullying her Senpai.',
    ratingCount: 0,
  );
}

class _DetailSource implements SourceClient {
  final MangaDetail canned;
  _DetailSource(this.canned);

  @override
  String get key => 'mangatown';
  @override
  String get origin => 'https://www.mangatown.com';
  @override
  bool get isAdult => false;
  @override
  String get defaultType => 'Manga';

  @override
  Future<List<ListItem>> latest({int page = 1}) async => [];
  @override
  Future<List<ListItem>> popular() async => [];
  @override
  Future<List<ListItem>> completed({int page = 1}) async => [];
  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async => [];
  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async =>
      [];
  @override
  Future<List<Genre>> genreList() async => [];
  @override
  Future<MangaDetail> detail(String detailUrl) async => canned;
  @override
  Future<List<String>> chapterPages(String chapterUrl, String mangaUrl) async =>
      [];
}

class _DetailStore extends AppStore {
  final CatalogService _fake;
  _DetailStore(MangaDetail canned)
      : _fake = CatalogService(
          safeSources: [_DetailSource(canned)],
          adultSources: [_DetailSource(canned)],
        );

  @override
  CatalogService get catalog => _fake;
}

class _FakePathProvider extends PathProviderPlatform {
  final String docsPath;
  _FakePathProvider(this.docsPath);

  @override
  Future<String?> getApplicationDocumentsPath() async => docsPath;

  @override
  Future<String?> getTemporaryPath() async => docsPath;
}

/// A chapter row must have NO ancestor Opacity below 1.0: after the
/// v1.4.9 fix the row is built fully opaque (the old Entrance fade
/// put an Opacity(0..1) above every row, which is what blanked the
/// screen mid-scroll). Scoped to one row on purpose: the hero
/// fallback and the comments section below the list legitimately use
/// static/fading opacity and are not chapter rows.
void _expectRowFullyOpaque(WidgetTester tester, String titleText) {
  final finder = find.text(titleText);
  expect(finder, findsWidgets,
      reason: 'chapter row "$titleText" must be built');
  final element = finder.evaluate().first;
  var faded = false;
  element.visitAncestorElements((ancestor) {
    final w = ancestor.widget;
    if (w is Opacity && w.opacity < 1.0) faded = true;
    return true;
  });
  expect(faded, isFalse,
      reason: 'chapter row "$titleText" must be fully opaque immediately, '
          'not mid-fade (v1.4.9 Issue 3)');
}

/// How many chapter rows are currently built (on screen + cache).
int _builtChapterRowCount(WidgetTester tester) => find
    .byWidgetPredicate((w) =>
        w is Text &&
        w.data != null &&
        w.data!.startsWith('Nagatoro Ch. '))
    .evaluate()
    .length;

/// Jump to a chapter through the pagination bar (v1.8.7: 25/page
/// replaced the 50-row append window).
Future<void> _jumpTo(WidgetTester tester, String number) async {
  await tester.scrollUntilVisible(
    find.byKey(const Key('detail-chapter-jump')).first,
    500,
    scrollable: find
        .descendant(
            of: find.byType(CustomScrollView),
            matching: find.byType(Scrollable))
        .first,
  );
  await tester.enterText(
      find.byKey(const Key('detail-chapter-jump')).first, number);
  await tester.testTextInput.receiveAction(TextInputAction.done);
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  late Directory tmpDocs;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null,
    );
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
    tmpDocs = await Directory.systemTemp.createTemp('xcomix-v149-test-');
    PathProviderPlatform.instance = _FakePathProvider(tmpDocs.path);
    await DownloadManager.instance.init();
  });

  Future<AppStore> readyStore(MangaDetail canned) async {
    final store = _DetailStore(canned);
    await store.init();
    return store;
  }

  Future<AppStore> pumpDetail(WidgetTester tester, MangaDetail canned) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = await readyStore(canned);
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: DetailScreen(manga: canned.manga),
        ),
      ),
    );
    var loaded = false;
    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(milliseconds: 200));
      if (find.text('${canned.chapters.length} chapters')
          .evaluate()
          .isNotEmpty) {
        loaded = true;
        break;
      }
    }
    expect(loaded, isTrue, reason: 'detail must load');
    expect(tester.takeException(), isNull);
    return store;
  }

  /// Settle async work so no timer is left pending at teardown
  /// (mirrors detail_screen_test.dart: real time for the comments
  /// fetch, fake time past its timeouts).
  Future<void> settle(WidgetTester tester, AppStore store) async {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(seconds: 2));
    });
    await tester.pump(const Duration(seconds: 20));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(seconds: 2));
    });
    await tester.pump(const Duration(seconds: 20));
    store.dispose();
  }

  testWidgets('Issue 3: chapter rows are fully opaque immediately, '
      'even rows built for the first time mid-scroll', (tester) async {
    final canned = _nagatoroDetail();
    final store = await pumpDetail(tester, canned);
    // Scroll straight to a row that has NEVER been built before
    // (chapter 150 sits deep in the list). With the old Entrance
    // fade this row would be at Opacity 0 for up to 360ms delay +
    // 450ms fade after first build — exactly the black/dimmed
    // viewport in video seq012–018. No fake time is advanced here
    // beyond the scroll's own pumps, so a fade would still be at 0.
    await _jumpTo(tester, '150');
    await tester.scrollUntilVisible(find.text('Nagatoro Ch. 150'), 500,
        scrollable: find
            .descendant(
                of: find.byType(CustomScrollView),
                matching: find.byType(Scrollable))
            .first);
    _expectRowFullyOpaque(tester, 'Nagatoro Ch. 150');
    _expectRowFullyOpaque(tester, 'Nagatoro Ch. 151');
    _expectRowFullyOpaque(tester, 'Nagatoro Ch. 149');
    expect(tester.takeException(), isNull);
    await settle(tester, store);
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('Issue 3: paging to the end never blanks the list '
      '(v1.8.7 pagination)', (tester) async {
    final canned = _nagatoroDetail();
    final store = await pumpDetail(tester, canned);
    // 207 chapters, 25/page. Drag within page 1: viewport never
    // empty; then jump to chapter 1 (last page newest-first).
    final scrollable = find.byType(CustomScrollView);
    for (var step = 0; step < 6; step++) {
      await tester.drag(scrollable, const Offset(0, -700));
      await tester.pump();
      expect(_builtChapterRowCount(tester), greaterThanOrEqualTo(3),
          reason: 'chapter list must never blank mid-scroll (step $step)');
    }
    await _jumpTo(tester, '1');
    await tester.scrollUntilVisible(find.text('Nagatoro Ch. 1'), 500,
        scrollable: find
            .descendant(
                of: find.byType(CustomScrollView),
                matching: find.byType(Scrollable))
            .first);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Nagatoro Ch. 1'), findsOneWidget);
    expect(find.text('Loading more chapters…'), findsNothing);
    _expectRowFullyOpaque(tester, 'Nagatoro Ch. 1');
    // Back to the newest chapter via jump: fully opaque on return.
    // Scroll back up first so the top pagination bar is built.
    for (var step = 0; step < 8; step++) {
      await tester.drag(scrollable, const Offset(0, 700));
      await tester.pump();
    }
    await _jumpTo(tester, '207');
    await tester.scrollUntilVisible(find.text('Nagatoro Ch. 207'), 500,
        scrollable: find
            .descendant(
                of: find.byType(CustomScrollView),
                matching: find.byType(Scrollable))
            .first);
    expect(find.text('Nagatoro Ch. 207'), findsOneWidget);
    _expectRowFullyOpaque(tester, 'Nagatoro Ch. 207');
    expect(tester.takeException(), isNull);
    await settle(tester, store);
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('Issue 3: short lists show every chapter at once, '
      'no sentinel', (tester) async {
    final canned = _nagatoroDetail(numbers: ['1', '2', '3']);
    final store = await pumpDetail(tester, canned);
    // The 3 rows sit below the hero fold: scroll them into view
    // (lazy slivers only build rows on screen).
    await tester.scrollUntilVisible(find.text('Nagatoro Ch. 1'), 500);
    expect(find.text('Nagatoro Ch. 1'), findsOneWidget);
    expect(find.text('Nagatoro Ch. 3'), findsOneWidget);
    expect(find.text('Loading more chapters…'), findsNothing);
    expect(tester.takeException(), isNull);
    await settle(tester, store);
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('Issue 4: .x chapters sort strictly descending numeric — '
      '9.9 before 9.5 (sort was already correct, no fix)', () {
    // The exact numbers from the report, in the order a source
    // parser returns them (ascending, via the numeric comparator).
    const numbers = ['154.5', '94.5', '23.9', '10.3', '9.9', '9.5'];
    final ascending = [...numbers]..sort(compareChapterNumbers);
    expect(ascending, ['9.5', '9.9', '10.3', '23.9', '94.5', '154.5'],
        reason: 'compareChapterNumbers must compare numerically, '
            'not lexicographically (lexicographic would put 9.5 '
            'after 9.9)');
    // What detail.dart displays: the ascending list reversed.
    final displayed = ascending.reversed.toList();
    expect(displayed, ['154.5', '94.5', '23.9', '10.3', '9.9', '9.5']);
    expect(displayed.indexOf('9.9'), lessThan(displayed.indexOf('9.5')),
        reason: 'in descending numeric order 9.9 must come before 9.5');
    // Comparator primitives: 9.9 > 9.5 numerically.
    expect(compareChapterNumbers('9.9', '9.5'), greaterThan(0));
    expect(compareChapterNumbers('9.5', '9.9'), lessThan(0));
    expect(compareChapterNumbers('94.5', '94.5'), 0);
    // Normalised forms sort the same way.
    expect(compareChapterNumbers('09.5', '9.9'), lessThan(0));
  });

  testWidgets('Issue 3: mid-list render at phone width — rows stay '
      'visible while paging (golden)', (tester) async {
    final canned = _nagatoroDetail();
    final store = await pumpDetail(tester, canned);
    // Scroll into the middle of the list: this is the state the
    // user's video showed as a black screen (seq012–016). The
    // golden is viewed with human eyes — rows must be fully opaque,
    // with the chapter numbers and titles readable.
    await _jumpTo(tester, '100');
    await tester.scrollUntilVisible(find.text('Nagatoro Ch. 100'), 500,
        scrollable: find
            .descendant(
                of: find.byType(CustomScrollView),
                matching: find.byType(Scrollable))
            .first);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Nagatoro Ch. 100'), findsOneWidget);
    _expectRowFullyOpaque(tester, 'Nagatoro Ch. 100');
    await expectLater(
      find.byType(DetailScreen),
      matchesGoldenFile('goldens/v149_mid_pagination.png'),
    );
    expect(tester.takeException(), isNull);
    await settle(tester, store);
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('Issue 4: on-screen .x order is strictly descending '
      'numeric', (tester) async {
    final canned = _nagatoroDetail(
        numbers: ['9.5', '9.9', '10.3', '23.9', '94.5', '154.5']);
    final store = await pumpDetail(tester, canned);
    await tester.scrollUntilVisible(find.text('Nagatoro Ch. 9.5'), 500);
    // Newest-first display: 154.5 at the top, 9.5 at the bottom.
    double top(String n) => tester.getTopLeft(find.text(n)).dy;
    expect(top('154.5'), lessThan(top('94.5')));
    expect(top('94.5'), lessThan(top('23.9')));
    expect(top('23.9'), lessThan(top('10.3')));
    expect(top('10.3'), lessThan(top('9.9')));
    expect(top('9.9'), lessThan(top('9.5')),
        reason: '9.9 must render above 9.5 in descending order');
    expect(tester.takeException(), isNull);
    await settle(tester, store);
  }, timeout: const Timeout(Duration(minutes: 2)));
}
