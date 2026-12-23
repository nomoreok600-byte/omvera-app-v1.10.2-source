/// Continue Reading cover re-resolve v1.4.9 regression tests (Issue 7
/// — the "The Young Mas…" card showed a blank/logo cover).
///
/// The snapshot recorded by [AppStore.recordContinue] can carry an
/// empty or stale cover URL (the reader records the Manga it was
/// opened with; Agent E's source hardening only stops NEW snapshots
/// going stale). Home's Continue Reading card now re-resolves the
/// title once via `catalog.detail` when its snapshot cover is empty
/// or fails to load, and persists the refreshed snapshot with
/// `store.recordContinue(refreshedManga, chapterId)`.
///
/// What this verifies, at true phone width (390x844, DPR 3):
/// 1. Empty snapshot cover -> detail is called once and the stored
///    snapshot gains the real cover URL (the card heals itself).
/// 2. Broken snapshot cover URL (404) -> the image error fires the
///    same re-resolve and the snapshot is healed the same way.
/// 3. A detail fetch that throws leaves the card on screen with no
///    exception and exactly ONE detail call (no retry loop, no
///    duplicate snapshot).
///
/// Harness: same shape as v149_hero_slider_test.dart — fake path
/// provider + wakelock + fonts, real fixture bytes for covers via
/// [ImageScraper.testClient], fake catalog source whose detail()
/// returns a Manga with a real cover URL.
///
/// Run with: flutter test test/v149_continue_reading_reresolve_test.dart
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus_platform_interface/wakelock_plus_platform_interface.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/image_scraper.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/home.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

// ---------------------------------------------------------------------------
// Fakes (same harness shape as v149_hero_slider_test.dart)
// ---------------------------------------------------------------------------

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

const _coverFull =
    'https://manhuahot.com/wp-content/uploads/2021/04/pic_001.jpg';
const _detailUrl = 'https://manhuahot.com/manga/young-master/';
const _seedTitle = 'The Young Master Is Too Cunning';

ListItem _item(String path, String title) => ListItem(
      url: 'https://manhuahot.com/manga/$path/',
      title: title,
      coverUrl: _coverFull,
      status: 'Ongoing',
      genres: ['Action'],
    );

/// Fake source whose detail() returns the title WITH a real cover, and
/// counts calls so the tests can prove "exactly once".
class _ReresolveSource implements SourceClient {
  _ReresolveSource({this.failDetail = false});

  final bool failDetail;
  int detailCalls = 0;

  @override
  String get key => 'manhuahot';
  @override
  String get origin => 'https://manhuahot.com';
  @override
  bool get isAdult => false;
  @override
  String get defaultType => 'Manga';

  @override
  Future<List<ListItem>> latest({int page = 1}) async =>
      [_item('shield-hero', 'Shield Hero'), _item('cuckoo', 'Cuckoo')];

  @override
  Future<List<ListItem>> popular() async => [_item('shield-hero', 'Shield Hero')];

  @override
  Future<List<ListItem>> completed({int page = 1}) async => [];

  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async => [];

  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async => [];

  @override
  Future<List<Genre>> genreList() async => [];

  @override
  Future<MangaDetail> detail(String detailUrl) async {
    detailCalls++;
    if (failDetail) throw StateError('detail failed (test)');
    return MangaDetail(
      manga: makeManga(
          source: key,
          sourceUrl: detailUrl,
          title: _seedTitle,
          coverUrl: _coverFull),
      genres: [],
      chapters: [],
      author: '',
      synopsis: '',
      ratingCount: 0,
    );
  }

  @override
  Future<List<String>> chapterPages(String chapterUrl, String mangaUrl) async =>
      [];
}

/// AppStore whose catalog is the fake source.
class _ReresolveStore extends AppStore {
  _ReresolveStore(this.source)
      : _fake = CatalogService(
          safeSources: [source],
          adultSources: [],
        );

  final _ReresolveSource source;
  final CatalogService _fake;

  @override
  CatalogService get catalog => _fake;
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
    tmpDocs = await Directory.systemTemp.createTemp('xcomix-v149-reresolve-');
    PathProviderPlatform.instance = _FakePathProvider(tmpDocs.path);

    final cover = await File('test/fixtures/hero_manhuahot_full.jpg')
        .readAsBytes();
    ImageScraper.instance.testClient = _FixtureImageClient({
      _coverFull: cover,
    });
  });

  tearDownAll(() {
    ImageScraper.instance.testClient = null;
  });

  setUp(() {
    clearHomeModeCacheForTest();
  });

  Future<void> pumpHome(WidgetTester tester, AppStore store) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: Scaffold(body: HomeScreen(onGoBrowse: () {})),
        ),
      ),
    );
  }

  /// Polls until [check] is true (pumping between polls) or times out.
  /// Image loads run in real async (fetch + decode), so each poll
  /// gives them a real 100 ms slice via runAsync before pumping —
  /// plain pumps alone never let an image finish or fail.
  Future<bool> waitFor(WidgetTester tester, bool Function() check) async {
    for (var i = 0; i < 80; i++) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pump(const Duration(milliseconds: 100));
      if (check()) return true;
    }
    return check();
  }

  /// Drains the 5 s DNS-timeout timer [AppStore.init] starts via
  /// checkConnectivity (unawaited): the test framework fails a test
  /// that ends with a timer pending, so pump past it before dispose.
  /// The rebuild the timeout triggers mounts fresh Entrance widgets,
  /// so flush their delay timers too (same pattern as the v149 hero
  /// test) — a single long pump leaves a timer created mid-pump
  /// pending past the pump window.
  Future<void> settleConnectivityTimer(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 6));
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 300));
    }
  }

  Future<_ReresolveStore> seededStore(
    _ReresolveSource source, {
    String seedCover = '',
  }) async {
    final store = _ReresolveStore(source);
    await store.init();
    await store.recordContinue(
      makeManga(
          source: 'manhuahot',
          sourceUrl: _detailUrl,
          title: _seedTitle,
          coverUrl: seedCover),
      'ch-12',
    );
    return store;
  }

  testWidgets('empty snapshot cover is re-resolved and healed',
      (tester) async {
    final source = _ReresolveSource();
    final store = await seededStore(source, seedCover: '');
    expect(store.continueReading().first.manga.coverUrl, isEmpty,
        reason: 'seed really has the reported empty cover');

    await pumpHome(tester, store);
    expect(
        await waitFor(
            tester, () => find.text('Continue Reading').evaluate().isNotEmpty),
        isTrue,
        reason: 'Continue Reading section renders');
    expect(find.text(_seedTitle), findsWidgets);

    // The card's empty cover triggers one detail() call; the stored
    // snapshot is then rewritten with the real cover URL.
    expect(
        await waitFor(tester,
            () => store.continueReading().first.manga.coverUrl == _coverFull),
        isTrue,
        reason: 'snapshot healed with the re-resolved cover');
    expect(source.detailCalls, 1,
        reason: 'exactly one re-resolve for the empty cover');

    // Settle: no second attempt once the snapshot carries a cover.
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(source.detailCalls, 1, reason: 'no re-resolve loop');
    expect(store.continueReading().first.manga.coverUrl, _coverFull);
    expect(tester.takeException(), isNull);
    await settleConnectivityTimer(tester);
    store.dispose();
  }, timeout: const Timeout(Duration(minutes: 3)));

  testWidgets('broken snapshot cover URL is re-resolved on image error',
      (tester) async {
    const broken = 'https://manhuahot.com/broken-cover.jpg';
    final source = _ReresolveSource();
    final store = await seededStore(source, seedCover: broken);
    expect(store.continueReading().first.manga.coverUrl, broken);

    await pumpHome(tester, store);
    expect(
        await waitFor(
            tester, () => find.text('Continue Reading').evaluate().isNotEmpty),
        isTrue);
    expect(find.text(_seedTitle), findsWidgets);

    // The 404 fires ScrapedImage's error path, which triggers the
    // same one-shot re-resolve and heals the snapshot.
    expect(
        await waitFor(tester,
            () => store.continueReading().first.manga.coverUrl == _coverFull),
        isTrue,
        reason: 'snapshot healed after the cover 404');
    expect(source.detailCalls, 1);
    expect(tester.takeException(), isNull);
    await settleConnectivityTimer(tester);
    store.dispose();
  }, timeout: const Timeout(Duration(minutes: 3)));

  testWidgets('failed re-resolve leaves the card, no retry loop',
      (tester) async {
    final source = _ReresolveSource(failDetail: true);
    final store = await seededStore(source, seedCover: '');
    await pumpHome(tester, store);
    expect(
        await waitFor(
            tester, () => find.text('Continue Reading').evaluate().isNotEmpty),
        isTrue);
    expect(find.text(_seedTitle), findsWidgets);

    // One attempt only, even after many frames; the card stays
    // usable and no exception escapes the background refresh.
    expect(await waitFor(tester, () => source.detailCalls == 1), isTrue);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(source.detailCalls, 1, reason: 'no retry loop on failure');
    expect(store.continueReading().first.manga.coverUrl, isEmpty);
    expect(find.text(_seedTitle), findsWidgets,
        reason: 'card still on screen after a failed re-resolve');
    expect(tester.takeException(), isNull);
    await settleConnectivityTimer(tester);
    store.dispose();
  }, timeout: const Timeout(Duration(minutes: 3)));
}
