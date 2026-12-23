// Regression tests for the Safe/Adult chooser layout (v1.4.7,
// issues 3 + 6).
//
// What was broken (reproduced at true phone width, 390x844, before
// the fix — see test/goldens/chooser_browse_first_visit.png history):
// - Browse first-visit chooser: the GlassPanel had NO padding, so the
//   title clipped at the panel edge and the buttons touched the panel
//   sides; both options were identical crimson NeonButtons, so the
//   pair read as ONE merged bar instead of two separate choices.
// - Home mode switch: both options lived inside ONE shared pill
//   container — a single combined control, not two separate buttons.
//
// The fix (layout only, same design language):
// - Browse: panel padding 16, each option its own button with its own
//   fill (violet = Safe, crimson = 18+), label and caption, 12px gap.
// - Home: each option its own pill with its own border/fill
//   (cyan = Safe, ember = 18+), 10px gap, no shared container.
//
// These tests prove, at 390px wide, that both options render as
// separate tappable buttons fully inside the screen bounds, with a
// real gap between them, and that tapping each one works.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/browse.dart';
import 'package:xcomix/screens/home.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';
import 'package:xcomix/widgets.dart';

class _FakeSource implements SourceClient {
  final bool adult;
  _FakeSource({this.adult = false});
  @override
  String get key => adult ? 'buddy' : 'katana';
  @override
  String get origin => 'https://fake.invalid';
  @override
  bool get isAdult => adult;
  @override
  String get defaultType => 'Manga';

  List<ListItem> get _items => [
        ListItem(url: '$origin/manga/one-piece', title: 'One Piece'),
        ListItem(url: '$origin/manga/naruto', title: 'Naruto'),
      ];

  @override
  Future<List<ListItem>> latest({int page = 1}) async => _items;
  @override
  Future<List<ListItem>> popular() async => _items;
  @override
  Future<List<ListItem>> completed({int page = 1}) async => [];
  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async => _items;
  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async =>
      _items;
  @override
  Future<List<Genre>> genreList() async => [
        Genre(
            id: 'action',
            name: 'Action',
            slug: 'action',
            partition: 'safe',
            isAdult: false),
        Genre(
            id: 'romance-a',
            name: 'Romance',
            slug: 'romance',
            partition: 'adult',
            isAdult: true),
      ];
  @override
  Future<MangaDetail> detail(String detailUrl) async => MangaDetail(
        manga:
            makeManga(source: key, sourceUrl: detailUrl, title: 'One Piece'),
        genres: [],
        chapters: [],
        author: '',
        synopsis: '',
        ratingCount: 0,
      );
  @override
  Future<List<String>> chapterPages(String chapterUrl, String mangaUrl) async =>
      ['$origin/pages/1.jpg'];
}

class _FakeStore extends AppStore {
  final CatalogService _fake;
  _FakeStore()
      : _fake = CatalogService(
          safeSources: [_FakeSource()],
          adultSources: [_FakeSource(adult: true)],
        );
  @override
  CatalogService get catalog => _fake;
}

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    // flutter_secure_storage has no platform implementation in tests:
    // an unmocked read NEVER completes, so AppStore.init() hangs.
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
  });

  void setPhoneSize(WidgetTester tester) {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  /// Shared teardown: let the DNS probe from AppStore.init settle so
  /// no pending timer fails the test, then dispose the store.
  Future<void> settleAndDispose(
      WidgetTester tester, AppStore store) async {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(seconds: 2));
    });
    await tester.pump(const Duration(seconds: 6));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    store.dispose();
  }

  /// Option labels, excluding the small '18+' badges on adult title
  /// cards (10px) — chooser labels are 16px, pills 13px, so a size
  /// cut keeps the finder unambiguous once titles load behind the
  /// chooser.
  Finder optionLabel(String label) => find.byWidgetPredicate(
        (w) =>
            w is Text &&
            w.data == label &&
            (w.style?.fontSize ?? 14) > 11,
      );

  /// Two option labels must be two separate buttons: each fully inside
  /// the 390-wide screen, not overlapping, with a real gap between
  /// them, and no layout overflow reported.
  void expectTwoSeparateButtons(
      WidgetTester tester, String first, String second) {
    final dynamic err = tester.takeException();
    expect(err, isNull, reason: 'no layout overflow: $err');
    final firstRect = tester.getRect(optionLabel(first).first);
    final secondRect = tester.getRect(optionLabel(second).first);
    expect(firstRect.left >= 0 && firstRect.right <= 390, isTrue,
        reason: '$first button inside screen: $firstRect');
    expect(secondRect.left >= 0 && secondRect.right <= 390, isTrue,
        reason: '$second button inside screen: $secondRect');
    expect(firstRect.overlaps(secondRect), isFalse,
        reason: 'option buttons must not overlap');
    expect(secondRect.left - firstRect.right, greaterThanOrEqualTo(8),
        reason: 'a visible gap must separate the two options');
  }

  Future<AppStore> pumpBrowseChooser(WidgetTester tester) async {
    setPhoneSize(tester);
    final store = _FakeStore();
    await store.init();
    await store.setMode(ContentMode.adult);
    // The mock SharedPreferences persist across tests in this file, so
    // an earlier test's choice would hide the chooser here — clear it
    // so every test starts from the true first-visit state.
    await store.setBrowseContent(null);
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(true),
          home: const Scaffold(
            backgroundColor: XcomixTheme.adultBackground,
            body: BrowseScreen(),
          ),
        ),
      ),
    );
    // Pump until the chooser question appears (genres must load first).
    var shown = false;
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 200));
      if (find.text('What do you want to browse?').evaluate().isNotEmpty) {
        shown = true;
        break;
      }
    }
    expect(shown, isTrue,
        reason: 'chooser must appear on first adult browse visit');
    return store;
  }

  testWidgets('browse chooser: Safe and 18+ are separate buttons',
      (tester) async {
    final store = await pumpBrowseChooser(tester);
    expectTwoSeparateButtons(tester, 'Safe', '18+');
    // Each option has its own fill: violet for Safe, crimson for 18+.
    Color fillOf(String label) {
      final ink = tester.widget<Ink>(find
          .ancestor(
              of: optionLabel(label), matching: find.byType(Ink))
          .first);
      return (ink.decoration as BoxDecoration).color!;
    }

    expect(fillOf('Safe'), XcomixTheme.violet,
        reason: 'Safe option must be violet, not the same as 18+');
    expect(fillOf('18+'), XcomixTheme.crimson,
        reason: '18+ option must be crimson');
    // Captions make the choice unambiguous.
    expect(find.text('All ages'), findsOneWidget);
    expect(find.text('Adults only'), findsOneWidget);
    // The title sits inside the panel with padding — it must not start
    // at the panel edge (pre-fix it clipped at x=12, the panel edge).
    final titleRect = tester.getRect(find.text('What do you want to browse?'));
    expect(titleRect.left, greaterThanOrEqualTo(24),
        reason: 'title must have panel padding around it: $titleRect');
    // Titles load behind the chooser; wait for them, then let the
    // card entrance animations finish (cards start at opacity 0) so
    // the golden shows the real screen, not fading-in cards.
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 200));
      if (find.byType(MangaCard).evaluate().isNotEmpty) break;
    }
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }
    await expectLater(
      find.byType(BrowseScreen),
      matchesGoldenFile('goldens/chooser_browse_first_visit.png'),
    );
    await settleAndDispose(tester, store);
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('browse chooser: tapping Safe dismisses it; tapping 18+ too',
      (tester) async {
    final store = await pumpBrowseChooser(tester);
    await tester.tap(optionLabel('Safe'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('What do you want to browse?'), findsNothing,
        reason: 'chooser must go away after picking Safe');
    expect(store.browseContent, 'safe');
    // After choosing, the two separate pills replace the chooser.
    expectTwoSeparateButtons(tester, 'Safe', '18+');
    await settleAndDispose(tester, store);
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('browse chooser: tapping 18+ picks adult content',
      (tester) async {
    final store = await pumpBrowseChooser(tester);
    await tester.tap(optionLabel('18+'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('What do you want to browse?'), findsNothing,
        reason: 'chooser must go away after picking 18+');
    expect(store.browseContent, 'adult');
    expectTwoSeparateButtons(tester, 'Safe', '18+');
    await settleAndDispose(tester, store);
  }, timeout: const Timeout(Duration(minutes: 2)));

  /// Warm the app logo asset into the image cache BEFORE the screen
  /// pumps (mirrors the audit harness). The fallback cover tiles
  /// paint `assets/logo.png`; its decode is real-async, so without
  /// this the logo sometimes hasn't painted when the home golden is
  /// captured and the diff varies run to run (v1.4.8: the
  /// chooser_home_adult golden was regenerated logo-absent, then
  /// failed logo-present in the next run). Precaching makes the logo
  /// paint on the first frame, deterministically.
  Future<void> warmLogo(WidgetTester tester) async {
    late BuildContext ctx;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (c) {
            ctx = c;
            return const SizedBox();
          },
        ),
      ),
    );
    await tester.runAsync(() async {
      await precacheImage(const AssetImage('assets/logo.png'), ctx);
    });
  }

  Future<AppStore> pumpHome(
      WidgetTester tester, ContentMode mode) async {
    setPhoneSize(tester);
    await warmLogo(tester);
    final store = _FakeStore();
    await store.init();
    await store.setMode(mode);
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(mode == ContentMode.adult),
          home: Scaffold(
            backgroundColor: mode == ContentMode.adult
                ? XcomixTheme.adultBackground
                : XcomixTheme.background,
            body: HomeScreen(onGoBrowse: () {}),
          ),
        ),
      ),
    );
    var loaded = false;
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 200));
      if (find.text('Trending Romance').evaluate().isNotEmpty ||
          find.text('Latest').evaluate().isNotEmpty) {
        loaded = true;
        break;
      }
    }
    expect(loaded, isTrue, reason: 'home must load sections');
    return store;
  }

  testWidgets('home mode switch: the Safe/18+ pills are gone (v1.7.6)',
      (tester) async {
    // v1.7.6 (user verdict): the Safe/18+ pills above the Featured
    // hero are removed — the switch already exists in the header pill
    // and in the profile/Settings, so the Home-top pills were
    // redundant and the screen is cleaner without them. Home shows
    // no mode control at all; the hero moves up into their place.
    // (The golden was regenerated for this intentional removal; the
    // diff is the pills gone + the hero shifted up — see
    // V176-ASSEMBLY-NOTES.md.)
    final store = await pumpHome(tester, ContentMode.adult);
    expect(optionLabel('Safe'), findsNothing,
        reason: 'no Safe pill on Home any more');
    expect(optionLabel('18+'), findsNothing,
        reason: 'no 18+ pill on Home any more (card badges are 10px, '
            'excluded by optionLabel)');
    expect(store.adult, isTrue,
        reason: 'removing the pills must not change the mode');
    // Let the card entrance animations finish so the golden shows the
    // real screen (cards start at opacity 0).
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }
    await expectLater(
      find.byType(HomeScreen),
      matchesGoldenFile('goldens/chooser_home_adult.png'),
    );
    await settleAndDispose(tester, store);
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('home mode switch: no pills on Home in safe mode either',
      (tester) async {
    // Same removal as above, from the safe side: no 'Safe' text and
    // no '18+' text anywhere on Home (safe mode shows no adult
    // titles, so no card badges either). The 18+ confirm still
    // precedes the adult switch — but it now runs from the header
    // pill / profile / Settings, covered by the v176 + v175 tests.
    final store = await pumpHome(tester, ContentMode.safe);
    expect(find.text('Safe'), findsNothing,
        reason: 'no Safe pill on Home any more');
    expect(find.text('18+'), findsNothing,
        reason: 'no 18+ pill on Home any more');
    expect(store.adult, isFalse);
    await settleAndDispose(tester, store);
  }, timeout: const Timeout(Duration(minutes: 2)));
}
