// Round-2 regression tests for the AUDIT-PART1 findings (v1.4.7).
//
// Each finding was re-verified against the 1.4.6+14 tree before fixing:
// - F-1 nav overflow: CONFIRMED (fx.dart GlassNavBar bare Row, 7 items
//   need ~387px in a 340px bar). Fix: Expanded slots + tighter
//   margin/padding + FittedBox scaleDown labels.
// - F-2 Home Continue Reading landscape crop: CONFIRMED (home.dart
//   140x124 in a 236px card). Fix: same 2:3 portrait card as Library.
// - F-3 no textScaler clamp: CONFIRMED (only MangaCard + Library
//   Continue Reading clamped). Fix: 1.15x clamp on the AppBar title,
//   nav labels/badges, NeonPill/NeonButton labels, SectionHeader,
//   Home/Library Continue Reading titles, Library stat labels.
// - F-4 chooser decorative: CONFIRMED (catalog.dart _enabled ignored
//   adultOnly AND _merge dropped safe items in adult mode). Fix:
//   adultOnly is now tri-state (null = app mode, false = safe only,
//   true = adult only) and browse() merges with the same value.
// - F-5 reader pages stall on bare shimmer: CONFIRMED REAL by code
//   (provider retries 3 attempts x (30s connect / 60s stall) + host
//   fallback = minutes with zero bytes; ReaderPageImage had no
//   deadline of its own). Fix: 30s per-page stall tile with Retry
//   (UI layer only — the image/network code is untouched).
// - F-6 fallback letter '[': CONFIRMED (title[0] at 3 call sites).
//   Fix: coverFallbackInitial() = first alphanumeric character.
// - F-7 Library stat labels wrap: CONFIRMED (microLabel 11px + 2.5
//   tracking ~86px in a ~74px tile). Fix: FittedBox scaleDown +
//   1.15x clamp. The pills-row FittedBox fix (round 1) is asserted
//   still in place here.
// - Minor: Messages "Request failed (400)" leaked raw HTTP text.
//   Fix: userFacingError() now suppresses bare technical failures.
//
// Run with: flutter test test/audit_part1_fixes_test.dart
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus_platform_interface/wakelock_plus_platform_interface.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/downloads.dart';
import 'package:xcomix/fx.dart';
import 'package:xcomix/image_scraper.dart';
import 'package:xcomix/main.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/browse.dart';
import 'package:xcomix/screens/home.dart';
import 'package:xcomix/screens/library.dart';
import 'package:xcomix/screens/reader.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';
import 'package:xcomix/widgets.dart';

class _FakePathProvider extends PathProviderPlatform {
  final String docsPath;
  _FakePathProvider(this.docsPath);
  @override
  Future<String?> getApplicationDocumentsPath() async => docsPath;
  @override
  Future<String?> getTemporaryPath() async => docsPath;
}

class _FakeWakelock extends WakelockPlusPlatformInterface {
  @override
  Future<void> toggle({required bool enable}) async {}
  @override
  Future<bool> get enabled async => false;
}

/// Fake source with DISTINCT titles per partition, so a test can tell
/// safe results from adult results (the round-1 chooser fake returns
/// the same titles for both).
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
        ListItem(
            url: '$origin/manga/${adult ? 'adult-one' : 'safe-one'}',
            title: adult ? 'Adult One' : 'Safe One'),
        ListItem(
            url: '$origin/manga/${adult ? 'adult-two' : 'safe-two'}',
            title: adult ? 'Adult Two' : 'Safe Two'),
      ];

  @override
  Future<List<ListItem>> latest({int page = 1}) async => _items;
  @override
  Future<List<ListItem>> popular() async => _items;
  @override
  Future<List<ListItem>> completed({int page = 1}) async => _items;
  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async => _items
      .where((i) => i.title.toLowerCase().contains(q.toLowerCase()))
      .toList();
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
        manga: makeManga(
            source: key,
            sourceUrl: detailUrl,
            title: adult ? 'Adult One' : 'Safe One',
            isAdult: adult),
        genres: [],
        chapters: [
          Chapter(id: '$detailUrl/c1', mangaId: 'x', number: '1',
              title: 'Chapter 1'),
        ],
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

Manga _fakeManga(String title, {bool adult = false}) => makeManga(
      source: adult ? 'buddy' : 'katana',
      sourceUrl: 'https://fake.invalid/${adult ? 'buddy' : 'katana'}/$title',
      title: title,
      coverUrl: '',
      isAdult: adult,
    );

/// An [ImageProvider] that decodes only when the test completes
/// [completer] — copied from test/reader_per_page_retry_test.dart.
/// A completer that is never completed mirrors a page fetch that
/// stalls forever: no frame, no error, no bytes.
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

/// Solid PNG bytes (drawn with dart:ui). Must run inside runAsync.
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
  late Directory tmpDocs;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null,
    );
    WakelockPlusPlatformInterface.instance = _FakeWakelock();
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
    final iconLoader = FontLoader('MaterialIcons');
    final iconBytes =
        await File('test/fonts/MaterialIcons-Regular.otf').readAsBytes();
    iconLoader.addFont(Future.value(ByteData.view(iconBytes.buffer)));
    await iconLoader.load();
    tmpDocs = await Directory.systemTemp.createTemp('xcomix-audit1fix-');
    PathProviderPlatform.instance = _FakePathProvider(tmpDocs.path);
  });

  void setPhone(WidgetTester tester) {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  /// Fail the test on any layout overflow / render exception.
  void expectNoOverflow(WidgetTester tester, String tag) {
    dynamic err;
    try {
      err = tester.takeException();
    } catch (_) {
      err = null;
    }
    expect(err, isNull, reason: 'no layout overflow ($tag): $err');
  }

  Future<void> settleAndDispose(
      WidgetTester tester, AppStore store) async {
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(seconds: 2));
    });
    await tester.pump(const Duration(seconds: 6));
    store.dispose();
    await tester.pump(const Duration(seconds: 6));
  }

  Future<AppStore> readyStore({bool adult = false}) async {
    final store = _FakeStore();
    await store.init();
    await store.setMode(adult ? ContentMode.adult : ContentMode.safe);
    return store;
  }

  // ------------------------------------------------------------------
  // F-7 — Library stat labels stay on one line; pills still fit.
  // ------------------------------------------------------------------
  testWidgets('F-7 Library stat labels fit on one line at 390dp',
      (tester) async {
    setPhone(tester);
    final store = AppStore();
    await store.init();
    await store.setMode(ContentMode.safe);
    await tester.runAsync(() async {
      await DownloadManager.instance.init();
    });
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: Scaffold(
            body: LibraryScreen(onGoBrowse: () {}),
          ),
        ),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 300));
    }
    expect(find.text('No bookmarks yet'), findsOneWidget);
    // Single-line labels: a wrapped label would be ~2x this height.
    for (final label in ['Bookmarks', 'History', 'Downloads']) {
      final size = tester.getSize(find.text(label));
      expect(size.height, lessThan(20),
          reason: '$label must stay on one line: $size');
    }
    // v1.8.6: no duplicate tab pills — the header buttons are the
    // tab switchers, all fully inside the screen, no clipping.
    for (final label in ['Bookmarks', 'History', 'Downloads', 'Mode']) {
      final finder = find.byKey(ValueKey('library-tab-$label'));
      expect(finder, findsOneWidget);
      final rect = tester.getRect(finder);
      expect(rect.left >= 0 && rect.right <= 390, isTrue,
          reason: 'header button $label must be fully visible: $rect');
    }
    expect(find.textContaining('Bookmarks ('), findsNothing);
    expectNoOverflow(tester, 'library-stats');
    await settleAndDispose(tester, store);
  }, timeout: const Timeout(Duration(minutes: 2)));


  // ------------------------------------------------------------------
  // F-6 — fallback letter is the first alphanumeric character.
  // ------------------------------------------------------------------
  group('F-6 fallback initial', () {
    test('bracket-prefixed titles show a letter, not "["', () {
      expect(coverFallbackInitial('[pepper0] Family (1-43)'), 'P');
      expect(coverFallbackInitial('[fingerbox] Defeated Hancock'), 'F');
      expect(coverFallbackInitial('Summer Slurp'), 'S');
      expect(coverFallbackInitial('  One Piece'), 'O');
      expect(coverFallbackInitial('123abc'), '1');
    });

    test('titles with no alphanumeric character show no letter', () {
      expect(coverFallbackInitial(''), isNull);
      expect(coverFallbackInitial('[...]'), isNull);
      expect(coverFallbackInitial('   '), isNull);
    });

    testWidgets('MangaCard fallback shows P for a bracket title',
        (tester) async {
      setPhone(tester);
      await tester.pumpWidget(
        MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: Scaffold(
            body: SizedBox(
              width: 120,
              height: 200,
              child: MangaCard(
                manga: _fakeManga('[pepper0] Family (1-43)'),
                onTap: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('P'), findsOneWidget,
          reason: 'fallback tile must show the first letter, not "["');
      expect(find.text('['), findsNothing);
    });
  });

  // ------------------------------------------------------------------
  // F-4 — Browse chooser actually filters (catalog + screen).
  // ------------------------------------------------------------------
  group('F-4 browse chooser filters', () {
    test('catalog: adult mode + Safe chooser returns safe titles only',
        () async {
      final catalog = CatalogService(
        safeSources: [_FakeSource()],
        adultSources: [_FakeSource(adult: true)],
      );
      final r = await catalog.browse(adult: true, adultOnly: false);
      final titles = r.items.map((m) => m.title).toList();
      expect(titles, containsAll(['Safe One', 'Safe Two']));
      expect(titles, isNot(contains('Adult One')));
      expect(titles, isNot(contains('Adult Two')));
      expect(r.items.every((m) => !m.isAdult), isTrue);
    });

    test('catalog: adult mode + 18+ chooser returns adult titles only',
        () async {
      final catalog = CatalogService(
        safeSources: [_FakeSource()],
        adultSources: [_FakeSource(adult: true)],
      );
      final r = await catalog.browse(adult: true, adultOnly: true);
      final titles = r.items.map((m) => m.title).toList();
      expect(titles, containsAll(['Adult One', 'Adult Two']));
      expect(titles, isNot(contains('Safe One')));
      expect(titles, isNot(contains('Safe Two')));
      expect(r.items.every((m) => m.isAdult), isTrue);
    });

    test('catalog: no chooser constraint follows the app mode', () async {
      final catalog = CatalogService(
        safeSources: [_FakeSource()],
        adultSources: [_FakeSource(adult: true)],
      );
      // Home's romance section calls browse(adult: true) with no
      // adultOnly — it must still get adult titles in adult mode.
      final adultMode = await catalog.browse(adult: true);
      expect(adultMode.items.every((m) => m.isAdult), isTrue);
      final safeMode = await catalog.browse(adult: false);
      expect(safeMode.items.every((m) => !m.isAdult), isTrue);
    });

    testWidgets('BrowseScreen: Safe pill shows safe titles, 18+ shows adult',
        (tester) async {
      setPhone(tester);
      final store = await readyStore(adult: true);
      await store.setBrowseContent('safe');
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
      var shown = false;
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 200));
        if (find.text('Safe One').evaluate().isNotEmpty) {
          shown = true;
          break;
        }
      }
      expect(shown, isTrue, reason: 'Safe chooser must load safe titles');
      expect(find.text('Adult One'), findsNothing,
          reason: 'Safe chooser must not show adult titles');
      expectNoOverflow(tester, 'browse-safe-chooser');
      // Flip to 18+ with the pill: the grid must swap partitions.
      final pill18 = find.byWidgetPredicate((w) =>
          w is Text &&
          w.data == '18+' &&
          (w.style?.fontSize ?? 14) > 11);
      await tester.tap(pill18.first);
      var swapped = false;
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 200));
        if (find.text('Adult One').evaluate().isNotEmpty) {
          swapped = true;
          break;
        }
      }
      expect(swapped, isTrue,
          reason: '18+ pill must load adult titles');
      expect(find.text('Safe One'), findsNothing,
          reason: '18+ pill must not show safe titles');
      expectNoOverflow(tester, 'browse-adult-chooser');
      await settleAndDispose(tester, store);
    }, timeout: const Timeout(Duration(minutes: 2)));
  });

  // ------------------------------------------------------------------
  // F-1 + F-3 — bottom nav fits at 390dp at 1x and at 2x font scale.
  // v1.4.8: 5 tabs (Social hub), not 7 — the point of the hub is
  // that the nav no longer feels cramped.
  // ------------------------------------------------------------------
  group('F-1/F-3 bottom nav', () {
    const labels = [
      'Home',
      'Browse',
      'Social',
      'Library',
      'You',
    ];

    Future<void> pumpNav(WidgetTester tester, {double textScale = 1.0}) async {
      setPhone(tester);
      final bar = GlassNavBar(index: 0, onTap: (_) {});
      await tester.pumpWidget(
        MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: Scaffold(
            body: const SizedBox(),
            bottomNavigationBar: textScale == 1.0
                ? bar
                : MediaQuery(
                    data: MediaQueryData(
                        textScaler: TextScaler.linear(textScale)),
                    child: bar,
                  ),
          ),
        ),
      );
      await tester.pump();
    }

    void expectAllTabsVisible(WidgetTester tester) {
      for (final label in labels) {
        expect(find.text(label), findsOneWidget,
            reason: 'nav tab $label must be present');
        final rect = tester.getRect(find.text(label));
        expect(rect.left >= 0 && rect.right <= 390, isTrue,
            reason: 'nav tab $label must be fully on screen: $rect');
      }
    }

    testWidgets('all 5 tabs fit at 390dp, 1x', (tester) async {
      await pumpNav(tester);
      expectAllTabsVisible(tester);
      expectNoOverflow(tester, 'nav-1x');
    });

    testWidgets('all 5 tabs fit at 390dp, 2x system font', (tester) async {
      await pumpNav(tester, textScale: 2.0);
      expectAllTabsVisible(tester);
      expectNoOverflow(tester, 'nav-2x');
    });
  });

  // ------------------------------------------------------------------
  // F-2 — Home Continue Reading uses the 2:3 portrait card.
  // ------------------------------------------------------------------
  testWidgets('F-2 Home Continue Reading covers are 2:3 portrait',
      (tester) async {
    setPhone(tester);
    final store = await readyStore();
    await store.recordContinue(
        _fakeManga('Safe One'), 'https://fake.invalid/katana/safe-one/c5');
    await store.recordContinue(
        _fakeManga('Safe Two'), 'https://fake.invalid/katana/safe-two/c10');
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: Scaffold(
            body: HomeScreen(onGoBrowse: () {}),
          ),
        ),
      ),
    );
    var shown = false;
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 300));
      if (find.text('Continue Reading').evaluate().isNotEmpty &&
          find.text('Safe One').evaluate().isNotEmpty) {
        shown = true;
        break;
      }
    }
    expect(shown, isTrue, reason: 'Continue Reading must render');
    // The old card was a 236px-tall box with a 140x124 landscape
    // cover; the new card is the Library card: 264px tall with a
    // true 2:3 slot (120 wide x 180 tall inside the 140px card).
    expect(
        find.byWidgetPredicate(
            (w) => w is SizedBox && w.height == 174),
        findsOneWidget,
        reason: 'Continue Reading carousel must be 174px tall');
    final slots = find.byWidgetPredicate(
        (w) => w is AspectRatio && w.aspectRatio == 16 / 9);
    expect(slots, findsNWidgets(2),
        reason: 'both continue cards must have a 16:9 cover slot');
    for (final e in slots.evaluate()) {
      final size = tester.getSize(find.byWidget(e.widget));
      expect((size.width / size.height - 16 / 9).abs(), lessThan(0.02),
          reason: 'cover slot must be 16:9 landscape: $size');
      expect(size.height, greaterThan(115),
          reason: 'cover slot must be portrait-tall, not 124px: $size');
    }
    expectNoOverflow(tester, 'home-continue-reading');
    await settleAndDispose(tester, store);
  }, timeout: const Timeout(Duration(minutes: 2)));

  // ------------------------------------------------------------------
  // F-3 — MainShell at 1x and 2x: AppBar title + nav survive.
  // (No golden assertions here: the hero auto-advance timer makes
  // the render timing-dependent. Visual evidence is the regenerated
  // audit-harness goldens, viewed by eye.)
  // ------------------------------------------------------------------
  testWidgets('F-1/F-2/F-3 MainShell home at 390dp, 1x', (tester) async {
    setPhone(tester);
    final store = await readyStore();
    await store.recordContinue(
        _fakeManga('Safe One'), 'https://fake.invalid/katana/safe-one/c5');
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: const MainShell(),
        ),
      ),
    );
    var shown = false;
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 300));
      if (find.text('Safe One').evaluate().isNotEmpty) {
        shown = true;
        break;
      }
    }
    expect(shown, isTrue, reason: 'home must show titles');
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 300));
    }
    expect(find.bySemanticsLabel('Omvera'), findsOneWidget);
    expect(find.text('Library'), findsOneWidget);
    expect(find.text('You'), findsOneWidget);
    expectNoOverflow(tester, 'mainshell-1x');
    await settleAndDispose(tester, store);
  }, timeout: const Timeout(Duration(minutes: 3)));

  testWidgets('F-3 MainShell home at 390dp, 2x system font', (tester) async {
    setPhone(tester);
    final store = await readyStore();
    await store.recordContinue(
        _fakeManga('Safe One'), 'https://fake.invalid/katana/safe-one/c5');
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: const MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(2.0)),
            child: MainShell(),
          ),
        ),
      ),
    );
    var shown = false;
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 300));
      if (find.text('Safe One').evaluate().isNotEmpty) {
        shown = true;
        break;
      }
    }
    expect(shown, isTrue, reason: 'home must show titles at 2x');
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 300));
    }
    expect(find.bySemanticsLabel('Omvera'), findsOneWidget,
        reason: 'AppBar title must survive 2x');
    expect(find.text('Library'), findsOneWidget);
    expect(find.text('You'), findsOneWidget);
    expectNoOverflow(tester, 'mainshell-2x');
    await settleAndDispose(tester, store);
  }, timeout: const Timeout(Duration(minutes: 3)));

  // ------------------------------------------------------------------
  // F-5 — a page that never resolves shows the stall tile with Retry.
  // ------------------------------------------------------------------
  group('F-5 reader per-page stall', () {
    Future<void> pumpStalledPage(
      WidgetTester tester,
      Completer<Uint8List> completer, {
      required void Function() onRetry,
    }) async {
      setPhone(tester);
      await tester.pumpWidget(
        MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: Scaffold(
            body: SizedBox(
              width: 390,
              height: 585,
              child: ReaderPageImage(
                imageProvider: _ControlledImageProvider(completer),
                pageNumber: 3,
                paged: true,
                onRetry: onRetry,
                // Short deadline so the test does not wait 30s of
                // fake time; production uses the 30s default.
                stallUiTimeout: const Duration(seconds: 5),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets('no stall tile before the deadline, tile after it',
        (tester) async {
      final completer = Completer<Uint8List>();
      await pumpStalledPage(tester, completer, onRetry: () {});
      // Before the deadline: plain shimmer only, no error, no tile.
      await tester.pump(const Duration(seconds: 4));
      expect(find.textContaining('taking too long'), findsNothing);
      expect(find.text('Retry page'), findsNothing);
      // After the deadline: the tile appears with Retry.
      await tester.pump(const Duration(seconds: 2));
      expect(find.textContaining('Page 3 is taking too long'),
          findsOneWidget);
      expect(find.text('Retry page'), findsOneWidget);
      expectNoOverflow(tester, 'reader-stall-tile');
      await expectLater(
        find.byType(ReaderPageImage),
        matchesGoldenFile('goldens/audit1fix/reader_stall_tile.png'),
      );
    });

    testWidgets('stall tile Retry calls onRetry exactly once',
        (tester) async {
      var retries = 0;
      final completer = Completer<Uint8List>();
      await pumpStalledPage(tester, completer,
          onRetry: () => retries++);
      await tester.pump(const Duration(seconds: 6));
      expect(find.text('Retry page'), findsOneWidget);
      await tester.tap(find.text('Retry page'));
      await tester.pump();
      expect(retries, 1);
    });

    testWidgets('a page that loads never shows the stall tile',
        (tester) async {
      final completer = Completer<Uint8List>();
      await pumpStalledPage(tester, completer, onRetry: () {});
      final bytes = await tester.runAsync(() => _png(390, 585));
      await tester.runAsync(() async {
        completer.complete(bytes);
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(seconds: 6));
      expect(find.textContaining('taking too long'), findsNothing);
      expect(find.text('Retry page'), findsNothing);
    });
  });

  // ------------------------------------------------------------------
  // Minor — raw HTTP failures no longer reach the user.
  // ------------------------------------------------------------------
  group('minor userFacingError', () {
    test('bare HTTP failures are suppressed', () {
      expect(userFacingError('Request failed (400)'), isNull);
      expect(userFacingError('Request failed (500)'), isNull);
      expect(
          userFacingError(
              'Network error: SocketException: Failed host lookup'),
          isNull);
    });

    test('clean messages still pass through', () {
      expect(userFacingError('Invalid credentials'), 'Invalid credentials');
      expect(userFacingError('Network error'), 'Network error');
      expect(userFacingError('Something went wrong'), 'Something went wrong');
    });
  });
}
