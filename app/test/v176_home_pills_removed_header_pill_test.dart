// v1.7.6 — Home-top Safe/18+ pills REMOVED + header pill restyled.
//
// The user circled the Safe/18+ pills above the Featured hero and asked
// for them to go: the switch already exists in the header pill and in
// the profile/Settings, so the Home-top pills were redundant and the
// screen is cleaner without them. The header pill itself was restyled
// at the same time: the old generic NeonPill read as plain/unfinished
// in Safe mode (dim glass) — the new _ModePill is solid mode fill in
// BOTH states (cyan in Safe, ember in Adult) with a mode icon and a
// letterspaced label. Function is unchanged: tapping still flips the
// mode through the shared 18+ confirm before the adult switch.

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus_platform_interface/wakelock_plus_platform_interface.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/downloads.dart';
import 'package:xcomix/image_scraper.dart';
import 'package:xcomix/main.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/home.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

class _FakePathProvider extends PathProviderPlatform {
  _FakePathProvider(this._base);
  final String _base;

  @override
  Future<String?> getApplicationDocumentsPath() async => _base;
}

class _FakeWakelock extends WakelockPlusPlatformInterface {
  @override
  Future<bool> get enabled async => false;
}

class _FixtureImageClient extends http.BaseClient {
  final Map<String, Uint8List> _byUrl;

  _FixtureImageClient(this._byUrl);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final bytes = _byUrl[request.url.toString()];
    if (bytes == null) {
      return http.StreamedResponse(const Stream.empty(), 404,
          contentLength: 0, request: request);
    }
    return http.StreamedResponse(Stream.value(bytes), 200,
        contentLength: bytes.length,
        request: request,
        headers: {'content-type': 'image/jpeg'});
  }
}

const _coverListing =
    'https://manhuahot.com/wp-content/uploads/2021/04/pic_001-175x238.jpg';
const _coverFull =
    'https://manhuahot.com/wp-content/uploads/2021/04/pic_001.jpg';

Future<void> _loadTestFonts() async {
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
}

/// Pumps until [finder] matches (or 4s of fake time).
Future<bool> _waitFor(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 40; i++) {
    if (finder.evaluate().isNotEmpty) return true;
    await tester.pump(const Duration(milliseconds: 100));
  }
  return finder.evaluate().isNotEmpty;
}

Future<void> _settleProbes(WidgetTester tester) async {
  await tester.runAsync(() async {
    await Future<void>.delayed(const Duration(milliseconds: 300));
  });
}

/// Flushes pending Entrance/timer work, then disposes the store
/// (its view-event timer must not outlive the test).
Future<void> _finish(WidgetTester tester, AppStore store) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 300));
  }
  await _settleProbes(tester);
  store.dispose();
}

// ---------------------------------------------------------------------------
// Home fakes (same shape as the v174 harness)
// ---------------------------------------------------------------------------

class _V176Source implements SourceClient {
  _V176Source({
    required this.key,
    required this.origin,
    required this.isAdult,
    Map<int, List<ListItem>>? latestPages,
    List<ListItem>? popular,
  })  : _latestPages = latestPages ?? const {},
        _popular = popular ?? const [];

  @override
  final String key;
  @override
  final String origin;
  @override
  final bool isAdult;
  @override
  String get defaultType => 'Manga';

  final Map<int, List<ListItem>> _latestPages;
  final List<ListItem> _popular;

  @override
  Future<List<ListItem>> latest({int page = 1}) async =>
      _latestPages[page] ?? const [];

  @override
  Future<List<ListItem>> popular() async => _popular;

  @override
  Future<List<ListItem>> completed({int page = 1}) async => const [];

  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async => const [];

  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async =>
      const [];

  @override
  Future<List<Genre>> genreList() async => [
        Genre(
          id: '$key--romance',
          name: 'Romance',
          slug: 'romance',
          partition: isAdult ? 'adult' : 'safe',
          isAdult: isAdult,
          slugsBySource: {key: 'romance'},
        ),
      ];

  @override
  Future<MangaDetail> detail(String detailUrl) async => MangaDetail(
        manga:
            makeManga(source: key, sourceUrl: detailUrl, title: 'Detail Title'),
        genres: const [],
        chapters: const [],
        author: '',
        synopsis: '',
        ratingCount: 0,
      );

  @override
  Future<List<String>> chapterPages(String chapterUrl, String mangaUrl) async =>
      [];
}

/// AppStore whose catalog is the fake sources (one per mode).
class _V176CatalogStore extends AppStore {
  final _V176Source safeSource;
  final _V176Source adultSource;

  _V176CatalogStore({required this.safeSource, required this.adultSource})
      : _fake = CatalogService(
          safeSources: [safeSource],
          adultSources: [adultSource],
        );

  final CatalogService _fake;

  @override
  CatalogService get catalog => _fake;
}

ListItem _item(String origin, String slug, String title) => ListItem(
      url: '$origin/manga/$slug/',
      title: title,
      coverUrl: _coverListing,
      status: 'Ongoing',
      genres: const ['Action'],
    );

/// [count] titles "$prefix001" .. "$prefixNNN" starting at [start]
/// (1-based), each with its own detail URL (hence its own manga key).
List<ListItem> _page(String origin, String prefix, int start, int count) =>
    List.generate(count, (i) {
      final n = start + i;
      final num = n.toString().padLeft(3, '0');
      return _item(origin, '$prefix-$num', '$prefix$num');
    });

_V176Source _safeSource() => _V176Source(
      key: 'manhuahot',
      origin: 'https://manhuahot.com',
      isAdult: false,
      latestPages: {
        1: _page('https://manhuahot.com', 'S', 1, 10),
      },
      popular: [
        _item('https://manhuahot.com', 'pop-a', 'Pop A'),
        _item('https://manhuahot.com', 'pop-b', 'Pop B'),
      ],
    );

_V176Source _adultSource() => _V176Source(
      key: 'hentaifox',
      origin: 'https://hentaifox.com',
      isAdult: true,
      latestPages: {
        1: _page('https://hentaifox.com', 'A', 1, 10),
      },
      popular: [
        _item('https://hentaifox.com', 'pop-c', 'Pop C'),
        _item('https://hentaifox.com', 'pop-d', 'Pop D'),
      ],
    );

void main() {
  late Directory tmpDocs;

  setUpAll(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null,
    );
    WakelockPlusPlatformInterface.instance = _FakeWakelock();
    await _loadTestFonts();
    tmpDocs = await Directory.systemTemp.createTemp('xcomix-v176-');
    PathProviderPlatform.instance = _FakePathProvider(tmpDocs.path);
    await DownloadManager.instance.init();

    final manhuahot =
        await File('test/fixtures/hero_manhuahot_full.jpg').readAsBytes();
    ImageScraper.instance.testClient = _FixtureImageClient({
      _coverFull: manhuahot,
      _coverListing: manhuahot,
    });
  });

  tearDownAll(() {
    ImageScraper.instance.testClient = null;
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    clearHomeModeCacheForTest();
  });

  Future<_V176CatalogStore> pumpHome(
    WidgetTester tester, {
    bool adult = false,
  }) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = _V176CatalogStore(
        safeSource: _safeSource(), adultSource: _adultSource());
    await store.init();
    if (adult) await store.setMode(ContentMode.adult);
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(adult),
          home: Scaffold(body: HomeScreen(onGoBrowse: () {})),
        ),
      ),
    );
    return store;
  }

  /// Pumps the real app shell (MainShell) with the fake store, so the
  /// header pill can be exercised end to end.
  Future<_V176CatalogStore> pumpShell(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = _V176CatalogStore(
        safeSource: _safeSource(), adultSource: _adultSource());
    await store.init();
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: const MainShell(),
        ),
      ),
    );
    return store;
  }

  /// Settles the shell's timers (MainShell builds all tabs eagerly;
  /// the social screens start backend requests with 40s timeouts on
  /// mount, and AppStore runs a 30s view-event timer). Mirrors the
  /// landing-screenshots settle: unmount, pump past the timeouts,
  /// dispose the store, pump again.
  Future<void> settleShell(WidgetTester tester, AppStore store) async {
    await tester.pumpWidget(Container());
    await tester.pump(const Duration(seconds: 60));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(seconds: 2));
    });
    await tester.pump(const Duration(seconds: 60));
    store.dispose();
    await tester.pump(const Duration(seconds: 60));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(seconds: 2));
    });
    await tester.pump(const Duration(seconds: 60));
  }

  /// The header pill's fill colour, read off the AnimatedContainer
  /// that wraps the pill's icon + label.
  Color pillFill(WidgetTester tester, IconData icon) {
    final container = tester.widget<AnimatedContainer>(
      find
          .ancestor(
            of: find.byIcon(icon),
            matching: find.byType(AnimatedContainer),
          )
          .first,
    );
    return (container.decoration as BoxDecoration).color!;
  }

  /// Brings a Latest item into view under the shell. The AppBar +
  /// bottom nav shrink the viewport, so the first Latest item sits
  /// just below the fold and its sliver does not build it until
  /// scrolled into view (a bare HomeScreen pump has the full height
  /// and shows it without scrolling).
  Future<void> revealLatest(WidgetTester tester, String title) async {
    for (var i = 0; i < 4; i++) {
      if (find.text(title).evaluate().isNotEmpty) return;
      await tester.drag(
          find.byType(CustomScrollView).first, const Offset(0, -500));
      await tester.pump();
    }
    expect(find.text(title), findsOneWidget,
        reason: 'Latest item $title must load under the shell');
  }

  group('Home-top pills removed (v1.7.6)', () {
    testWidgets('no Safe/18+ pills on Home in safe mode, hero at the top',
        (tester) async {
      final store = await pumpHome(tester);
      expect(await _waitFor(tester, find.text('S001')), isTrue,
          reason: 'safe Home must load first');
      expect(find.text('Safe'), findsNothing,
          reason: 'no Safe pill on Home any more');
      expect(find.text('18+'), findsNothing,
          reason: 'no 18+ pill on Home any more');
      // The layout closes up: the hero slider used to sit below the
      // pills (~72px down); now its own 20px top padding is all
      // that separates it from the top of the screen.
      final heroTop = tester.getTopLeft(find.byType(PageView)).dy;
      expect(heroTop, lessThan(40),
          reason: 'hero must move up into the pills\' place: $heroTop');
      await _finish(tester, store);
    }, timeout: const Timeout(Duration(minutes: 2)));

    testWidgets('no Safe pill on Home in adult mode either',
        (tester) async {
      final store = await pumpHome(tester, adult: true);
      expect(await _waitFor(tester, find.text('A001')), isTrue,
          reason: 'adult Home must load first');
      expect(find.text('Safe'), findsNothing,
          reason: 'no Safe pill on Home any more');
      // Adult title cards still carry their small 10px '18+' badges;
      // the 13px pill label must be gone.
      final badges = find.text('18+').evaluate().map((e) => e.widget as Text);
      expect(badges, isNotEmpty,
          reason: 'adult cards still show their badges');
      expect(
          badges.every((t) => (t.style?.fontSize ?? 14) <= 11), isTrue,
          reason: 'the only 18+ texts on Home are 10px card badges, '
              'not a pill');
      await _finish(tester, store);
    }, timeout: const Timeout(Duration(minutes: 2)));
  });


  group('Header pill restyled (v1.7.6)', () {
    testWidgets(
        'Safe pill is solid cyan with shield icon; tap asks first, '
        'confirm flips to adult ember; tap again flips back with no '
        'confirm', (tester) async {
      final store = await pumpShell(tester);
      expect(await _waitFor(tester, find.text('S001')), isTrue,
          reason: 'safe Home must load first');
      expect(store.adult, isFalse);
      // The Latest feed loads too — it just sits below the fold
      // under the shell, so it needs a scroll to be built.
      await revealLatest(tester, 'S001');

      // Safe state: solid cyan fill (not the old dim glass), shield
      // icon, letterspaced SAFE label.
      expect(find.text('SAFE'), findsOneWidget,
          reason: 'header pill shows SAFE in safe mode');
      expect(find.byIcon(Icons.shield_outlined), findsOneWidget);
      expect(pillFill(tester, Icons.shield_outlined), XcomixTheme.cyan,
          reason: 'Safe pill fill must be the mode cyan, not dim glass');
      expect(find.text('Safe'), findsNothing,
          reason: 'the old plain "Safe" label is gone');

      // Tapping the pill asks first — the shared 18+ confirm, not a
      // silent flip.
      await tester.tap(find.byIcon(Icons.shield_outlined));
      await tester.pump();
      expect(find.text('Enable 18+ content?'), findsOneWidget,
          reason: 'the 18+ confirm still precedes the adult switch');
      expect(store.adult, isFalse,
          reason: 'mode must not flip before confirming');
      await tester.tap(find.text("I'm 18+"));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(store.adult, isTrue);

      // Adult state: solid ember fill, flame icon, '18+' label —
      // equally polished as the Safe state, not a different shape.
      expect(await _waitFor(tester, find.text('A001')), isTrue,
          reason: 'adult Home must arrive after the flip');
      await revealLatest(tester, 'A001');
      expect(find.byIcon(Icons.local_fire_department), findsOneWidget);
      expect(pillFill(tester, Icons.local_fire_department),
          XcomixTheme.ember,
          reason: 'adult pill fill must be the mode ember');
      expect(
          find.descendant(
            of: find.ancestor(
              of: find.byIcon(Icons.local_fire_department),
              matching: find.byType(AnimatedContainer),
            ),
            matching: find.text('18+'),
          ),
          findsOneWidget,
          reason: 'adult pill label is 18+');

      // Tapping again flips straight back to Safe — no confirm
      // needed to turn adult mode off.
      await tester.tap(find.byIcon(Icons.local_fire_department));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Enable 18+ content?'), findsNothing,
          reason: 'turning off needs no confirmation');
      expect(store.adult, isFalse);
      expect(await _waitFor(tester, find.text('S001')), isTrue,
          reason: 'safe Home must come back');
      await revealLatest(tester, 'S001');
      expect(find.text('SAFE'), findsOneWidget);
      expect(pillFill(tester, Icons.shield_outlined), XcomixTheme.cyan);

      await settleShell(tester, store);
    }, timeout: const Timeout(Duration(minutes: 3)));
  });
}
