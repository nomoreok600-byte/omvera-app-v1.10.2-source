// Reader loading-state tests (v1.4.9, Issue 9).
//
// Video seq073–075: opening a chapter showed a black void — the old
// loading state was three dim shimmer boxes (white at 6% opacity) on
// the near-black reader background (#030409), effectively invisible,
// with no title, no spinner and no progress until the first page's
// "Downloading… 14 KB" pill appeared. The reader now shows its real
// chrome from the first frame: the top bar with the chapter title
// (known synchronously from the opener), a centered spinner with the
// series + chapter titles and an indeterminate progress bar, and the
// bottom bar with an indeterminate progress row.
//
// What this verifies, with a fake source whose chapterPages NEVER
// completes (the stall, not a fast failure):
// 1. The loading state shows the series title, the chapter title
//    (top bar, center, bottom bar), a spinner and progress text —
//    and NO shimmer boxes (the black-void regression).
// 2. The chapter title falls back to "Chapter <number>", then to the
//    series title, when the chapter carries no title.
// 3. Once the chapter load completes, the loading state is replaced
//    by the pages and the real "1 / 2" progress row.
//
// Harness mirrors test/reader_load_timeout_test.dart (fake path
// provider so DownloadManager reads/writes inside a temp dir, fake
// wakelock, mocked secure-storage channel — an unmocked read NEVER
// completes in tests — and the real DNS probe settled via runAsync).
//
// Run with: flutter test test/v149_reader_loading_test.dart
import 'dart:async';
import 'dart:io';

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
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/reader.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

// ---------------------------------------------------------------------------
// Fakes
// ---------------------------------------------------------------------------

/// A source whose chapter fetch NEVER completes — the stall, not a
/// fast failure.
class _StalledSource implements SourceClient {
  @override
  String get key => 'katana';
  @override
  String get origin => 'https://stalled-unreachable.invalid';
  @override
  bool get isAdult => false;
  @override
  String get defaultType => 'Manga';

  @override
  Future<List<ListItem>> latest({int page = 1}) async =>
      throw UnimplementedError();
  @override
  Future<List<ListItem>> popular() async => throw UnimplementedError();
  @override
  Future<List<ListItem>> completed({int page = 1}) async =>
      throw UnimplementedError();
  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async =>
      throw UnimplementedError();
  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async =>
      throw UnimplementedError();
  @override
  Future<List<Genre>> genreList() async => throw UnimplementedError();
  @override
  Future<MangaDetail> detail(String detailUrl) async =>
      throw UnimplementedError();
  @override
  Future<List<String>> chapterPages(String chapterUrl, String mangaUrl) =>
      Completer<List<String>>().future;
}

/// A source whose chapter fetch completes only when the test says so.
class _CompleterSource implements SourceClient {
  final Completer<List<String>> completer;

  _CompleterSource(this.completer);

  @override
  String get key => 'katana';
  @override
  String get origin => 'https://completer-unreachable.invalid';
  @override
  bool get isAdult => false;
  @override
  String get defaultType => 'Manga';

  @override
  Future<List<ListItem>> latest({int page = 1}) async =>
      throw UnimplementedError();
  @override
  Future<List<ListItem>> popular() async => throw UnimplementedError();
  @override
  Future<List<ListItem>> completed({int page = 1}) async =>
      throw UnimplementedError();
  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async =>
      throw UnimplementedError();
  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async =>
      throw UnimplementedError();
  @override
  Future<List<Genre>> genreList() async => throw UnimplementedError();
  @override
  Future<MangaDetail> detail(String detailUrl) async =>
      throw UnimplementedError();
  @override
  Future<List<String>> chapterPages(String chapterUrl, String mangaUrl) =>
      completer.future;
}

/// AppStore whose catalog is the given fake sources. The base class
/// builds a real catalog in init(); the override shadows it.
class _FakeCatalogStore extends AppStore {
  final CatalogService _fake;

  _FakeCatalogStore(List<SourceClient> sources)
      : _fake = CatalogService(
          safeSources: sources,
          adultSources: sources,
        );

  @override
  CatalogService get catalog => _fake;
}

/// Fake path provider so DownloadManager reads/writes inside a temp dir.
class _FakePathProvider extends PathProviderPlatform {
  final String docsPath;

  _FakePathProvider(this.docsPath);

  @override
  Future<String?> getApplicationDocumentsPath() async => docsPath;
}

/// Wakelock is a no-op in tests (no platform channel on the VM).
class _FakeWakelock extends WakelockPlusPlatformInterface {
  @override
  Future<void> toggle({required bool enable}) async {}

  @override
  Future<bool> get enabled async => false;
}

void main() {
  late Directory tmpDocs;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    // flutter_secure_storage has no platform implementation in tests:
    // an unmocked read NEVER completes (and fake timers never fire a
    // .timeout), so AppStore.init() hangs forever without this mock.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null,
    );
    WakelockPlusPlatformInterface.instance = _FakeWakelock();
    tmpDocs = await Directory.systemTemp.createTemp('xcomix-v149-test-');
    PathProviderPlatform.instance = _FakePathProvider(tmpDocs.path);
  });

  /// Let the real DNS probe from AppStore.init()'s connectivity check
  /// finish (it cancels its 5s timeout timer). Call after init and
  /// again before disposing the store at the end of a widget test —
  /// a pending timer fails the test at teardown.
  Future<void> settleProbes(WidgetTester tester) async {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
  }

  void setPhoneSize(WidgetTester tester) {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Manga testManga() => makeManga(
        source: 'katana',
        sourceUrl: 'https://mangakatana.com/manga/test-title',
        title: 'Test Title',
        isAdult: false,
      );

  /// Pump the real ReaderScreen for [chapter] with a store whose
  /// catalog is [store]. Unique chapter ids per test: ReaderScreen's
  /// in-memory _pagesCache is keyed by chapter id, so a reused id
  /// would serve an earlier test's pages to a later one.
  Future<AppStore> pumpReader(
    WidgetTester tester,
    AppStore store,
    Manga manga,
    Chapter chapter,
  ) async {
    await tester.runAsync(() async {
      await DownloadManager.instance.init();
    });
    await store.init();
    await settleProbes(tester);
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: ReaderScreen(
            manga: manga,
            chapter: chapter,
            allChapters: [chapter],
          ),
        ),
      ),
    );
    // Part of _initReader / _loadChapter only resolves in real time
    // (not fake pumps), so settle real async first, then pump.
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    await tester.pump(const Duration(milliseconds: 200));
    return store;
  }

  testWidgets('loading state shows the chapter title, a spinner and '
      'progress immediately — never a black void', (tester) async {
    setPhoneSize(tester);
    final manga = testManga();
    final chapter = Chapter(
      id: 'https://mangakatana.com/manga/test-title/c-v149-loading',
      mangaId: manga.id,
      number: '1',
      title: 'Chapter 1',
    );
    final store = _FakeCatalogStore([_StalledSource()]);
    await pumpReader(tester, store, manga, chapter);

    // The series title (center) and the chapter title in all three
    // places that carry it: top bar, center, bottom bar.
    expect(find.text('Test Title'), findsOneWidget);
    expect(find.text('Chapter 1'), findsNWidgets(3));
    // A real spinner + real progress text, not empty shimmer boxes.
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('Loading chapter…'), findsOneWidget);
    expect(find.text('Loading…'), findsOneWidget);
    // Two indeterminate progress bars: center + bottom bar.
    expect(find.byType(LinearProgressIndicator), findsNWidgets(2));
    // The black-void regression: no shimmer boxes anywhere in the
    // chapter-loading state (the old state was three of them on a
    // near-black background — effectively invisible).
    expect(find.byType(ShimmerBox), findsNothing);
    // Real chrome, not empty bars: the top bar's Series button is
    // there, and reload is disabled while a load already runs.
    expect(find.text('Series'), findsOneWidget);
    // find.byIcon matches the Icon, not the button — go up to the
    // enclosing IconButton to read its onPressed.
    Finder buttonFor(IconData icon) => find.ancestor(
          of: find.byIcon(icon),
          matching: find.byType(IconButton),
        );
    expect(tester.widget<IconButton>(buttonFor(Icons.refresh)).onPressed,
        isNull);
    // Prev/next have nothing to go to before the chapter list loads.
    expect(
        tester.widget<IconButton>(buttonFor(Icons.skip_previous)).onPressed,
        isNull);
    expect(tester.widget<IconButton>(buttonFor(Icons.skip_next)).onPressed,
        isNull);

    // The stalled load's 10 min .timeout() timer is still pending:
    // pump past the deadline (as reader_load_timeout_test.dart does)
    // so it fires instead of failing teardown — and assert the
    // timeout error replaces the loading state, not a black void.
    var errored = false;
    for (var i = 0; i < 660 && !errored; i++) {
      await tester.pump(const Duration(seconds: 1));
      errored = find
          .text('Loading timed out. Please try again.')
          .evaluate()
          .isNotEmpty;
    }
    expect(errored, isTrue,
        reason: 'a stalled chapter fetch must surface the timeout '
            'error state, not sit on the loading state forever');
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('Loading chapter…'), findsNothing);
    await settleProbes(tester);
    store.dispose();
  });

  testWidgets('loading title falls back to the chapter number when '
      'the chapter has no title', (tester) async {
    setPhoneSize(tester);
    final manga = testManga();
    final chapter = Chapter(
      id: 'https://mangakatana.com/manga/test-title/c-v149-noname',
      mangaId: manga.id,
      number: '7',
      title: '',
    );
    final store = _FakeCatalogStore([_StalledSource()]);
    await pumpReader(tester, store, manga, chapter);

    expect(find.text('Chapter 7'), findsNWidgets(3));
    expect(find.text('Test Title'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byType(ShimmerBox), findsNothing);

    // The stalled load's 10 min .timeout() timer is still pending:
    // pump past the deadline so it fires instead of failing
    // teardown — and the timeout error must replace the loading
    // state, not a black void.
    var errored = false;
    for (var i = 0; i < 660 && !errored; i++) {
      await tester.pump(const Duration(seconds: 1));
      errored = find
          .text('Loading timed out. Please try again.')
          .evaluate()
          .isNotEmpty;
    }
    expect(errored, isTrue,
        reason: 'a stalled chapter fetch must surface the timeout '
            'error state, not sit on the loading state forever');
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await settleProbes(tester);
    store.dispose();
  });

  testWidgets('loading title falls back to the series title when the '
      'chapter has neither title nor number', (tester) async {
    setPhoneSize(tester);
    final manga = testManga();
    final chapter = Chapter(
      id: 'https://mangakatana.com/manga/test-title/c-v149-blank',
      mangaId: manga.id,
      number: '',
      title: '',
    );
    final store = _FakeCatalogStore([_StalledSource()]);
    await pumpReader(tester, store, manga, chapter);

    // Series title in all four places: center manga line, center
    // chapter line, top bar, bottom bar.
    expect(find.text('Test Title'), findsNWidgets(4));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byType(ShimmerBox), findsNothing);

    // Same pending-timer drain as the test above: pump past the
    // stalled load's 10 min deadline so its .timeout() fires.
    var errored = false;
    for (var i = 0; i < 660 && !errored; i++) {
      await tester.pump(const Duration(seconds: 1));
      errored = find
          .text('Loading timed out. Please try again.')
          .evaluate()
          .isNotEmpty;
    }
    expect(errored, isTrue,
        reason: 'a stalled chapter fetch must surface the timeout '
            'error state, not sit on the loading state forever');
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await settleProbes(tester);
    store.dispose();
  });

  testWidgets('loading state renders at true phone width (golden)',
      (tester) async {
    setPhoneSize(tester);
    final manga = testManga();
    final chapter = Chapter(
      id: 'https://mangakatana.com/manga/test-title/c-v149-golden',
      mangaId: manga.id,
      number: '1',
      title: 'Chapter 1',
    );
    final store = _FakeCatalogStore([_StalledSource()]);
    await pumpReader(tester, store, manga, chapter);

    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await expectLater(
      find.byType(ReaderScreen),
      matchesGoldenFile('goldens/v149_reader_loading.png'),
    );

    // Drain the stalled load's 10 min deadline timer (see above).
    var errored = false;
    for (var i = 0; i < 660 && !errored; i++) {
      await tester.pump(const Duration(seconds: 1));
      errored = find
          .text('Loading timed out. Please try again.')
          .evaluate()
          .isNotEmpty;
    }
    expect(errored, isTrue);
    await settleProbes(tester);
    store.dispose();
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('once the chapter loads, the loading state is replaced '
      'by the pages and the real progress row', (tester) async {
    setPhoneSize(tester);
    final manga = testManga();
    final chapter = Chapter(
      id: 'https://mangakatana.com/manga/test-title/c-v149-completes',
      mangaId: manga.id,
      number: '1',
      title: 'Chapter 1',
    );
    final completer = Completer<List<String>>();
    final store = _FakeCatalogStore([_CompleterSource(completer)]);
    await pumpReader(tester, store, manga, chapter);

    // Loading state first.
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('Loading chapter…'), findsOneWidget);
    expect(find.text('1 / 2'), findsNothing);

    // The fetch completes with two pages: the loading state must go
    // away and the real progress row must read "1 / 2".
    completer.complete([
      'https://i1.mangakatana.com/token/slow-load/0.jpg',
      'https://i1.mangakatana.com/token/slow-load/1.jpg',
    ]);
    var loaded = false;
    for (var i = 0; i < 10 && !loaded; i++) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      await tester.pump(const Duration(milliseconds: 500));
      loaded = find.text('1 / 2').evaluate().isNotEmpty;
    }
    expect(loaded, isTrue,
        reason: 'a chapter whose fetch completes must open with the '
            'real progress row, not stay on the loading state');
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('Loading chapter…'), findsNothing);
    // (Page-level shimmer inside the page slots is expected while
    // the fake image URLs resolve — that is ReaderPageImage's own
    // loading state, not the chapter-loading state under test.)

    await settleProbes(tester);
    store.dispose();
  }, timeout: const Timeout(Duration(minutes: 2)));
}
