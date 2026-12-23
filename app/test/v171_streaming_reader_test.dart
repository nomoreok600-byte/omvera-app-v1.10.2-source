// Streaming reader (v1.7.1) — adult gallery chapters stuck loading forever.
//
// User report (2026-12-02 ~09:09, on v1.7.0): HentaiFox, HentaiDB,
// nhentai — "those info load very slow but it works but chapter is
// stuck a loading forever. Other work perfectly."
//
// Mechanism (parent-verified, live-measured): the reader blocked on
// the FULL page list before showing anything (10-min deadline, and a
// timeout discarded ALL progress). A gallery chapter needs ONE 80 KB
// HTML reader page per gallery page to learn ONE image URL (nhentai:
// URL at byte 46,630 of 79,975), so a 21-page gallery is ~1.7 MB
// ≈ 28 min at the user's ~1 KB/s — never inside 10 min.
//
// Fix, in three layers (all covered here):
// 1. SEQUENTIAL STREAMING CRAWL (lib/sources/common.dart,
//    streamGalleryReader): one stream gets the whole pipe, pages
//    resolve in order, each reported through onPage the moment it
//    resolves; alreadyKnown pages are never re-fetched. Same end
//    rules as the batched crawl (404 ends, 3 failures pause,
//    repair, completion probe).
// 2. PERSISTED PAGE LISTS (lib/store.dart, savePageList /
//    savedPageList): the resolved list is saved per chapter; a
//    timeout or Retry resumes from it. Saves MERGE — a shorter
//    partial never wipes a longer saved list.
// 3. STREAMING READER (lib/screens/reader.dart): opens on the
//    first resolved page, appends as the crawl continues, holes
//    render as loading slots in their true positions, a stalled
//    crawl keeps the resolved pages with a Retry note instead of
//    the bare error state.
//
// No live network is used here: crawl fetches are scripted through
// a MockClient injected via the @visibleForTesting hook, and the
// reader tests use a manually-driven fake streaming source.
//
// Run with: flutter test test/v171_streaming_reader_test.dart
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus_platform_interface/wakelock_plus_platform_interface.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/downloads.dart';
import 'package:xcomix/image_scraper.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/reader_page_loader.dart';
import 'package:xcomix/screens/reader.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/sources/manga_source.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

// ---------------------------------------------------------------------------
// Crawl fixtures (same live shapes as test/v170_crawl_count_fix_test.dart)
// ---------------------------------------------------------------------------

/// One gallery reader page carrying its image (live shape: the real
/// <img> plus the logo, which the extractor excludes).
String _readerPageHtml(String imgUrl) => '''
<html><head><title>Page</title></head><body>
<img src="/img/logo.svg" alt="logo" width="46" height="30">
<div id="image-container">
<a href="/g/123/2/"><img src="$imgUrl" class="fit-horizontal" alt="Page"></a>
</div>
</body></html>
''';

/// A reader page with NO image: the live shape of a page past the
/// true end (nhentai serves a 200 shell with an empty container for
/// any page number), and of a transiently imageless page.
const _imagelessReaderHtml = '''
<html><head><title>Page</title></head><body>
<img src="/img/logo.svg" alt="logo" width="46" height="30">
<div id="image-container"></div>
</body></html>
''';

/// Scripted MockClient: [script] maps a request path to the list of
/// responses served for successive calls to that path (the last entry
/// repeats). [calls] records how many times each path was fetched.
class _ScriptedClient {
  _ScriptedClient(this.script);

  final Map<String, List<http.Response>> script;
  final Map<String, int> calls = {};

  MockClient get client => MockClient((request) async {
        final path = request.url.path;
        final n = (calls[path] ?? 0) + 1;
        calls[path] = n;
        final responses = script[path] ?? script['*']!;
        final index = n <= responses.length ? n - 1 : responses.length - 1;
        return responses[index];
      });
}

http.Response _ok(String body) => http.Response(body, 200);
http.Response _fail(int code) => http.Response('error', code);

const _origin = 'https://nhentai.to';
const _gallery = '123';

String _img(int page) => 'https://i.nhentai.net/galleries/1/$page.jpg';

void main() {
  late Directory tmpDocs;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    // flutter_secure_storage has no platform implementation in tests:
    // an unmocked read NEVER completes, so AppStore.init() hangs
    // forever without this mock.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null,
    );
    WakelockPlusPlatformInterface.instance = _FakeWakelock();
    tmpDocs = await Directory.systemTemp.createTemp('xcomix-v171-stream-');
    PathProviderPlatform.instance = _FakePathProvider(tmpDocs.path);
    await DownloadManager.instance.init();
  });

  group('streamGalleryReader — sequential streaming crawl (v1.7.1)', () {
    tearDown(() {
      testSourceHttpClient = null;
    });

    test('returns the full list in order, onPage fires 1..N in order, '
        'onComplete fires once', () async {
      final scripted = _ScriptedClient({
        for (var p = 1; p <= 5; p++)
          '/g/$_gallery/$p/': [_ok(_readerPageHtml(_img(p)))],
        '/g/$_gallery/6/': [_fail(404)],
      });
      testSourceHttpClient = scripted.client;
      final emitted = <int>[];
      var completeCalls = 0;
      List<String>? completed;
      final urls = await streamGalleryReader(
        origin: _origin,
        galleryId: _gallery,
        referer: '$_origin/g/$_gallery/',
        onPage: (page, url) {
          emitted.add(page);
          expect(url, _img(page));
        },
        onComplete: (list) {
          completeCalls += 1;
          completed = list;
        },
      );
      expect(urls, [for (var p = 1; p <= 5; p++) _img(p)]);
      expect(emitted, [1, 2, 3, 4, 5]);
      expect(completeCalls, 1);
      expect(completed, urls);
      // Sequential, in order: page 2 is never fetched before page 1.
      expect(scripted.calls['/g/$_gallery/1/'], 1);
      expect(scripted.calls['/g/$_gallery/5/'], 1);
    });

    test('a mid-gallery transient failure heals in the repair pass and '
        'is reported late, full list in order', () async {
      final scripted = _ScriptedClient({
        '/g/$_gallery/1/': [_ok(_readerPageHtml(_img(1)))],
        '/g/$_gallery/2/': [_ok(_readerPageHtml(_img(2)))],
        // Page 3 fails twice inside _fetchGalleryReaderPage (500,
        // 500), so the forward walk records it and moves on; the
        // repair pass heals it on its first attempt.
        '/g/$_gallery/3/': [
          _fail(500),
          _fail(500),
          _ok(_readerPageHtml(_img(3))),
        ],
        '/g/$_gallery/4/': [_ok(_readerPageHtml(_img(4)))],
        '/g/$_gallery/5/': [_ok(_readerPageHtml(_img(5)))],
        '/g/$_gallery/6/': [_fail(404)],
      });
      testSourceHttpClient = scripted.client;
      final emitted = <int>[];
      final urls = await streamGalleryReader(
        origin: _origin,
        galleryId: _gallery,
        referer: '$_origin/g/$_gallery/',
        onPage: (page, url) => emitted.add(page),
      );
      expect(urls, [for (var p = 1; p <= 5; p++) _img(p)]);
      // Page 3 resolves AFTER 4 and 5 — the walk never blocked on it.
      expect(emitted, [1, 2, 4, 5, 3]);
    });

    test('unknown count + 404 ends the crawl at once, later pages '
        'never fetched', () async {
      final scripted = _ScriptedClient({
        for (var p = 1; p <= 3; p++)
          '/g/$_gallery/$p/': [_ok(_readerPageHtml(_img(p)))],
        '/g/$_gallery/4/': [_fail(404)],
      });
      testSourceHttpClient = scripted.client;
      final urls = await streamGalleryReader(
        origin: _origin,
        galleryId: _gallery,
        referer: '$_origin/g/$_gallery/',
      );
      expect(urls, [_img(1), _img(2), _img(3)]);
      expect(scripted.calls['/g/$_gallery/5/'], isNull);
    });

    test('alreadyKnown pages are never re-fetched and are reported '
        'first, crawl fetches only the rest', () async {
      final scripted = _ScriptedClient({
        '/g/$_gallery/3/': [_ok(_readerPageHtml(_img(3)))],
        '/g/$_gallery/4/': [_ok(_readerPageHtml(_img(4)))],
        '/g/$_gallery/5/': [_fail(404)],
      });
      testSourceHttpClient = scripted.client;
      final emitted = <int>[];
      final urls = await streamGalleryReader(
        origin: _origin,
        galleryId: _gallery,
        referer: '$_origin/g/$_gallery/',
        alreadyKnown: {1: _img(1), 2: _img(2)},
        onPage: (page, url) => emitted.add(page),
      );
      expect(urls, [for (var p = 1; p <= 4; p++) _img(p)]);
      expect(emitted, [1, 2, 3, 4]);
      expect(scripted.calls['/g/$_gallery/1/'], isNull);
      expect(scripted.calls['/g/$_gallery/2/'], isNull);
      expect(scripted.calls['/g/$_gallery/3/'], 1);
    });

    test('known count bounds the crawl: pages past the count are '
        'never fetched', () async {
      final scripted = _ScriptedClient({
        for (var p = 1; p <= 3; p++)
          '/g/$_gallery/$p/': [_ok(_readerPageHtml(_img(p)))],
        // Past the true end nhentai serves a 200 shell with an empty
        // container (never a 404): one imageless page past the known
        // count ends the walk.
        '/g/$_gallery/4/': [_ok(_imagelessReaderHtml)],
      });
      testSourceHttpClient = scripted.client;
      final urls = await streamGalleryReader(
        origin: _origin,
        galleryId: _gallery,
        referer: '$_origin/g/$_gallery/',
        knownPages: 3,
      );
      expect(urls, [_img(1), _img(2), _img(3)]);
      // The walk verifies one page past the count, then stops: page 5
      // (and everything past it) is never attempted — the count
      // bounds the crawl, it just is not trusted blindly.
      expect(scripted.calls['/g/$_gallery/5/'], isNull);
    });

    test('unknown count + unhealable imageless run: the probe '
        'discovers pages past the stopping point', () async {
      final scripted = _ScriptedClient({
        '/g/$_gallery/1/': [_ok(_readerPageHtml(_img(1)))],
        '/g/$_gallery/2/': [_ok(_readerPageHtml(_img(2)))],
        // Pages 3-5 are imageless on every attempt: the forward
        // walk pauses after 3 consecutive failures and the repair
        // pass cannot heal them — but 6 and 7 are real pages past
        // the run, and the probe must find them.
        '/g/$_gallery/3/': [_ok(_imagelessReaderHtml)],
        '/g/$_gallery/4/': [_ok(_imagelessReaderHtml)],
        '/g/$_gallery/5/': [_ok(_imagelessReaderHtml)],
        '/g/$_gallery/6/': [_ok(_readerPageHtml(_img(6)))],
        '/g/$_gallery/7/': [_ok(_readerPageHtml(_img(7)))],
        '/g/$_gallery/8/': [_fail(404)],
      });
      testSourceHttpClient = scripted.client;
      final emitted = <int, String>{};
      final urls = await streamGalleryReader(
        origin: _origin,
        galleryId: _gallery,
        referer: '$_origin/g/$_gallery/',
        onPage: (page, url) => emitted[page] = url,
      );
      // The returned list is DENSE (v1.7.5): the holes at 3-5 stay
      // as '' at their true positions — never a truncation of the
      // pages after them, and never a silent renumbering (the old
      // compacted list dropped the holes and shifted 6-7 down to
      // positions 3-4, so a chapter that lost pages mid-crawl read
      // with the wrong page numbers and the missing pages simply
      // vanished). The reader renders the '' entries as loading
      // slots, and as retryable failed slots once the crawl ends.
      expect(urls, [_img(1), _img(2), '', '', '', _img(6), _img(7)]);
      expect(emitted[6], _img(6));
      expect(emitted[7], _img(7));
      expect(emitted.containsKey(3), isFalse);
    });
  });

  group('store: savePageList / savedPageList (v1.7.1)', () {
    Future<void> clearSavedPageLists() async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('xcomix_saved_page_lists');
    }

    Future<AppStore> makeStore() async {
      final store = AppStore();
      await store.init();
      addTearDown(store.dispose);
      await clearSavedPageLists();
      return store;
    }

    test('round-trips a dense list incl. interior holes', () async {
      final store = await makeStore();
      await store.savePageList('ch1', ['u1', '', 'u3']);
      expect(
        store.savedPageList('ch1'),
        ['u1', '', 'u3'],
      );
    });

    test('returns null when nothing saved', () async {
      final store = await makeStore();
      expect(store.savedPageList('never-saved'), isNull);
    });

    test('a shorter partial save never wipes a longer saved list — '
        'saves MERGE', () async {
      final store = await makeStore();
      await store.savePageList('ch1', ['u1', 'u2', 'u3', 'u4', 'u5']);
      // A fresh crawl that only resolved 2 pages so far.
      await store.savePageList('ch1', ['u1', 'u2']);
      expect(
        store.savedPageList('ch1'),
        ['u1', 'u2', 'u3', 'u4', 'u5'],
      );
      // A later crawl fills a hole and extends the list.
      await store.savePageList('ch1', ['u1', '', 'u3-new', 'u4', 'u5', 'u6']);
      expect(
        store.savedPageList('ch1'),
        ['u1', 'u2', 'u3-new', 'u4', 'u5', 'u6'],
      );
    });

    test('an all-empty save is a no-op', () async {
      final store = await makeStore();
      await store.savePageList('ch1', ['u1', 'u2']);
      await store.savePageList('ch1', ['', '']);
      expect(store.savedPageList('ch1'), ['u1', 'u2']);
      await store.savePageList('ch2', ['', '']);
      expect(store.savedPageList('ch2'), isNull);
    });

    test('corrupt stored JSON returns null, never throws', () async {
      final store = AppStore();
      await store.init();
      addTearDown(store.dispose);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('xcomix_saved_page_lists', '{not json');
      expect(store.savedPageList('ch1'), isNull);
      await clearSavedPageLists();
    });

    test('keeps only the 50 most recently saved chapters', () async {
      final store = await makeStore();
      for (var i = 0; i < 55; i++) {
        await store.savePageList('ch$i', ['u$i']);
      }
      expect(store.savedPageList('ch0'), isNull);
      expect(store.savedPageList('ch4'), isNull);
      expect(store.savedPageList('ch5'), ['u5']);
      expect(store.savedPageList('ch54'), ['u54']);
    });
  });

  group('ReaderPageLoader — growing URL list (v1.7.1)', () {
    test('a loader with urlsComplete false never reports done until '
        'markUrlsComplete', () async {
      final fetched = <String>[];
      var doneCalls = 0;
      final loader = ReaderPageLoader(
        urls: ['a', 'b'],
        isLocal: (_) => false,
        fetch: (url) async {
          fetched.add(url);
          return Uint8List(0);
        },
        backoffs: [Duration.zero],
        maxConcurrent: 3,
        urlsComplete: false,
        onDone: () => doneCalls += 1,
      );
      final done = loader.start();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(loader.loadedCount, 2);
      expect(loader.isDone, isFalse);
      expect(doneCalls, 0);
      expect(fetched, ['a', 'b']);
      loader.markUrlsComplete();
      await done;
      expect(loader.isDone, isTrue);
      expect(doneCalls, 1);
    });

    test('notifyUrlsChanged lets a healed hole load', () async {
      final urls = ['a', '', 'c'];
      final loaded = <int>[];
      final loader = ReaderPageLoader(
        urls: urls,
        isLocal: (_) => false,
        fetch: (url) async => Uint8List(0),
        backoffs: [Duration.zero],
        maxConcurrent: 3,
        // The crawl is still running: the loader has not finished
        // (it never reports done while the list is still growing),
        // which is exactly when holes heal in production — a
        // finished loader is a documented no-op for notify.
        urlsComplete: false,
        onPageReady: (index) => loaded.add(index),
      );
      final done = loader.start();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(loaded, containsAll([0, 2]));
      expect(loaded, isNot(contains(1)));
      // The crawl heals the hole: same list object, new URL.
      urls[1] = 'b';
      loader.notifyUrlsChanged();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(loaded, contains(1));
      expect(loader.isDone, isFalse);
      loader.markUrlsComplete();
      await done;
      expect(loader.isDone, isTrue);
    });

    test('appending a URL grows the run', () async {
      final urls = ['a'];
      final loaded = <int>[];
      final loader = ReaderPageLoader(
        urls: urls,
        isLocal: (_) => false,
        fetch: (url) async => Uint8List(0),
        backoffs: [Duration.zero],
        maxConcurrent: 3,
        urlsComplete: false,
        onPageReady: (index) => loaded.add(index),
      );
      final done = loader.start();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(loaded, [0]);
      expect(loader.isDone, isFalse);
      urls.add('b');
      loader.notifyUrlsChanged();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(loaded, [0, 1]);
      loader.markUrlsComplete();
      await done;
      expect(loader.isDone, isTrue);
    });
  });

  group('reader streaming — opens on first page, appends, resumes '
      '(v1.7.1)', () {
    // One tag per test: chapter ids — and therefore the persisted
    // page lists and the reader's page cache — never leak across
    // tests (mock prefs are global across the file).
    Manga streamManga(String tag) => makeManga(
          source: 'katana',
          sourceUrl: 'https://mangakatana.com/manga/stream-test-$tag.1',
          title: 'Stream Test $tag',
        );

    List<Chapter> streamChapters(Manga manga, String tag) => [
          for (var i = 1; i <= 3; i++)
            Chapter(
              id: 'https://mangakatana.com/manga/stream-test-$tag.1/c$i',
              mangaId: manga.id,
              number: '$i',
              title: 'Chapter $i',
            ),
        ];

    String pageUrl(String tag, int page) => 'https://img.test/$tag/p$page';

    /// Let the real DNS probe from AppStore.init()'s connectivity
    /// check finish (it cancels its 5s timeout timer). Call after
    /// init and again before disposing the store at the end of a
    /// widget test — a pending timer fails the test at teardown.
    Future<void> settleProbes(WidgetTester tester) async {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
    }

    Future<_StreamingCatalogStore> makeStore(_StreamingSource source) async {
      final store = _StreamingCatalogStore(source);
      await store.init();
      return store;
    }

    Future<void> pumpReader(
      WidgetTester tester,
      AppStore store,
      Manga manga,
      Chapter chapter,
      List<Chapter> allChapters,
    ) async {
      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      // Pre-initialise the DownloadManager singleton inside runAsync:
      // the reader's _loadChapter awaits its cached init future, and
      // real dart:io futures never complete in the testWidgets
      // fake-async zone, so without this the chapter load hangs on
      // shimmer forever (see offline_mode_test.dart).
      await tester.runAsync(() async {
        await DownloadManager.instance.init();
      });
      await tester.pumpWidget(
        ChangeNotifierProvider<AppStore>.value(
          value: store,
          child: MaterialApp(
            theme: XcomixTheme.themeFor(false),
            home: ReaderScreen(
              manga: manga,
              chapter: chapter,
              allChapters: allChapters,
            ),
          ),
        ),
      );
      // Part of _initReader / _loadChapter only resolves in real time
      // (not fake pumps), so settle real async first, then pump.
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 500));
      });
    }

    /// Wait until the fake source's chapterPagesStreaming has been
    /// entered for [chapterId] (its onPage is armed).
    Future<_StreamScript> waitForScript(
      WidgetTester tester,
      _StreamingSource source,
      String chapterId,
    ) async {
      for (var i = 0; i < 20; i++) {
        final script = source.scripts[chapterId];
        if (script != null && script.onPage != null) return script;
        await tester.pump(const Duration(milliseconds: 200));
      }
      fail('streaming crawl never started for $chapterId');
    }

    /// Poll until the store holds the expected persisted page list
    /// (saves are unawaited fire-and-forget from the reader).
    Future<void> waitForSavedList(
      WidgetTester tester,
      AppStore store,
      String chapterId,
      List<String> expected,
    ) async {
      for (var i = 0; i < 20; i++) {
        final saved = store.savedPageList(chapterId);
        if (saved != null && saved.length == expected.length) {
          var match = true;
          for (var j = 0; j < expected.length; j++) {
            if (saved[j] != expected[j]) match = false;
          }
          if (match) return;
        }
        await tester.pump(const Duration(milliseconds: 100));
      }
      fail('persisted page list for $chapterId never became $expected '
          '(got ${store.savedPageList(chapterId)})');
    }

    Future<void> endTest(WidgetTester tester, AppStore store) async {
      await settleProbes(tester);
      await tester.pumpWidget(const SizedBox.shrink());
      store.dispose();
    }

    testWidgets(
        'opens on the first resolved page and appends as the crawl '
        'resolves more, with holes as loading slots', (tester) async {
      const tag = 'a';
      final source = _StreamingSource();
      final store = await makeStore(source);
      await settleProbes(tester);
      final manga = streamManga(tag);
      final chapters = streamChapters(manga, tag);
      final script = source.scriptFor(chapters[0].id);
      await pumpReader(tester, store, manga, chapters[0], chapters);
      await waitForScript(tester, source, chapters[0].id);

      // Page 1 resolves: the reader opens at once, long before the
      // crawl finishes — no waiting for the full list.
      script.emit(1, pageUrl(tag, 1));
      await tester.pump();
      expect(find.text('1 / 1'), findsOneWidget);
      expect(find.text('Page 1 · Still loading'), findsNothing);

      // Page 3 resolves out of order: the total grows and page 2
      // stays a loading slot in place — never an error tile.
      script.emit(3, pageUrl(tag, 3));
      await tester.pump();
      expect(find.text('1 / 3'), findsOneWidget);
      expect(find.text('Page 2 · Still loading'), findsOneWidget);

      // Page 2 fills the hole in place.
      script.emit(2, pageUrl(tag, 2));
      await tester.pump();
      expect(find.text('Page 2 · Still loading'), findsNothing);
      expect(find.text('1 / 3'), findsOneWidget);

      script.finish();
      await tester.pump();
      await tester.pump();
      expect(find.text('1 / 3'), findsOneWidget);
      await waitForSavedList(tester, store, chapters[0].id,
          [pageUrl(tag, 1), pageUrl(tag, 2), pageUrl(tag, 3)]);
      expect(
        find.text(
            "Couldn't finish loading this chapter — showing the pages found so far."),
        findsNothing,
      );
      await endTest(tester, store);
    });

    testWidgets(
        'a failed crawl keeps the resolved pages, shows the stalled '
        'note, and Retry resumes from the persisted partial list',
        (tester) async {
      const tag = 'b';
      final source = _StreamingSource();
      final store = await makeStore(source);
      await settleProbes(tester);
      final manga = streamManga(tag);
      final chapters = streamChapters(manga, tag);
      final script = source.scriptFor(chapters[0].id);
      await pumpReader(tester, store, manga, chapters[0], chapters);
      await waitForScript(tester, source, chapters[0].id);

      script.emit(1, pageUrl(tag, 1));
      script.emit(2, pageUrl(tag, 2));
      await tester.pump();
      expect(find.text('1 / 2'), findsOneWidget);

      // The crawl dies mid-gallery: the reader keeps the two pages
      // and says so, instead of the bare error state.
      script.fail(StateError('pipe died'));
      await tester.pump();
      await tester.pump();
      expect(find.text('1 / 2'), findsOneWidget);
      expect(
        find.text(
            "Couldn't finish loading this chapter — showing the pages found so far."),
        findsOneWidget,
      );
      expect(find.text('Retry'), findsOneWidget);
      await waitForSavedList(
          tester, store, chapters[0].id, [pageUrl(tag, 1), pageUrl(tag, 2)]);

      // Retry resumes from the persisted list: the second crawl is
      // handed pages 1–2 as alreadyKnown and never re-fetches them.
      // The tap only starts the new load — and the new load only
      // resolves once real async settles (reader_history's
      // settleReal pattern: fake pumps alone never complete it), so
      // interleave real-time settles with pumps until the second
      // crawl has actually entered chapterPagesStreaming.
      await tester.tap(find.text('Retry'));
      for (var i = 0; i < 10 && source.callsFor(chapters[0].id) < 2; i++) {
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 300));
        });
        await tester.pump(const Duration(milliseconds: 200));
      }
      expect(source.callsFor(chapters[0].id), 2);
      final script2 = await waitForScript(tester, source, chapters[0].id);
      expect(source.alreadyKnownByChapter[chapters[0].id], hasLength(2));
      expect(
        source.alreadyKnownByChapter[chapters[0].id]![1],
        {1: pageUrl(tag, 1), 2: pageUrl(tag, 2)},
      );
      script2.emit(3, pageUrl(tag, 3));
      script2.finish();
      await tester.pump();
      await tester.pump();
      expect(find.text('1 / 3'), findsOneWidget);
      expect(
        find.text(
            "Couldn't finish loading this chapter — showing the pages found so far."),
        findsNothing,
      );
      await waitForSavedList(tester, store, chapters[0].id,
          [pageUrl(tag, 1), pageUrl(tag, 2), pageUrl(tag, 3)]);
      await endTest(tester, store);
    });

    testWidgets(
        'a 10-minute timeout ends the wait, not the crawl: the '
        'partial chapter stays readable and a late finish clears the '
        'stalled note', (tester) async {
      const tag = 'c';
      final source = _StreamingSource();
      final store = await makeStore(source);
      await settleProbes(tester);
      final manga = streamManga(tag);
      final chapters = streamChapters(manga, tag);
      final script = source.scriptFor(chapters[0].id);
      await pumpReader(tester, store, manga, chapters[0], chapters);
      await waitForScript(tester, source, chapters[0].id);

      script.emit(1, pageUrl(tag, 1));
      script.emit(2, pageUrl(tag, 2));
      await tester.pump();
      expect(find.text('1 / 2'), findsOneWidget);

      // The crawl never completes: pump past the 10-min backstop in
      // 1-min steps. The timeout fires, the two pages stay on
      // screen, and the stalled note appears.
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(minutes: 1));
      }
      await tester.pump();
      expect(find.text('1 / 2'), findsOneWidget);
      expect(
        find.text(
            "Couldn't finish loading this chapter — showing the pages found so far."),
        findsOneWidget,
      );

      // The crawl is still alive behind the timeout: a late page 3
      // and finish land in the same generation and clear the note.
      script.emit(3, pageUrl(tag, 3));
      script.finish();
      await tester.pump();
      await tester.pump();
      expect(find.text('1 / 3'), findsOneWidget);
      expect(
        find.text(
            "Couldn't finish loading this chapter — showing the pages found so far."),
        findsNothing,
      );
      await waitForSavedList(tester, store, chapters[0].id,
          [pageUrl(tag, 1), pageUrl(tag, 2), pageUrl(tag, 3)]);
      await endTest(tester, store);
    });

    testWidgets(
        'a hole that survives the crawl shows a failed tile with '
        'Retry — and Retry heals it (v1.7.5)', (tester) async {
      // USER REPORT (2026-12-03, on v1.7.4): in a chapter, some images
      // load and show, then a few images just keep loading forever —
      // while the images BELOW them load fine — and those few stay
      // stuck. ROOT CAUSE (gallery chapters): a page the crawl could
      // not resolve (repair + probes exhausted) stayed a hole — a
      // "Page N · Still loading" shimmer with NO deadline, NO retry
      // and NO failed state — for the whole crawl, and at completion
      // the old compacted onComplete list silently DROPPED it and
      // renumbered the chapter around it, so the page was lost with
      // no trace. THE FIX (v1.7.5): the crawl's final list is DENSE
      // ('' keeps the hole's true position), and a hole that survives
      // the crawl becomes a retryable failed tile; Retry re-runs the
      // crawl for the gaps only (alreadyKnown).
      const tag = 'd';
      // Every image fetch answers the same valid 1x1 PNG, so the
      // resolved pages load instead of failing on the fake img.test
      // host — otherwise their error tiles would also carry a
      // 'Retry page' button and the hole tile's button would be
      // ambiguous. (The same bytes MockClient.pngResponse serves.)
      final tinyPng = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDw'
        'AEhQGAhKmMIQAAAABJRU5ErkJggg==',
      );
      ImageScraper.instance.testClient = MockClient((request) async =>
          http.Response.bytes(tinyPng, 200, request: request));
      addTearDown(() {
        ImageScraper.instance.testClient = null;
      });
      final source = _StreamingSource();
      final store = await makeStore(source);
      await settleProbes(tester);
      final manga = streamManga(tag);
      final chapters = streamChapters(manga, tag);
      final script = source.scriptFor(chapters[0].id);
      await pumpReader(tester, store, manga, chapters[0], chapters);
      await waitForScript(tester, source, chapters[0].id);

      // Pages 1 and 3 resolve; page 2 never does. While the crawl
      // is still running it is a loading slot, not a failure.
      script.emit(1, pageUrl(tag, 1));
      script.emit(3, pageUrl(tag, 3));
      await tester.pump();
      expect(find.text('1 / 3'), findsOneWidget);
      expect(find.text('Page 2 · Still loading'), findsOneWidget);
      expect(find.text("Page 2 couldn't load"), findsNothing);

      // The crawl ends with page 2 still missing: the dense list is
      // [url1, '', url3] — the chapter keeps its true length (1 / 3,
      // never renumbered to 1 / 2) and the hole becomes a failed
      // tile with Retry instead of an endless "Still loading".
      script.finish();
      await tester.pump();
      await tester.pump();
      expect(find.text('1 / 3'), findsOneWidget);
      expect(find.text('Page 2 · Still loading'), findsNothing);
      expect(find.text("Page 2 couldn't load"), findsOneWidget);
      expect(find.text('Retry page'), findsOneWidget);
      await waitForSavedList(tester, store, chapters[0].id,
          [pageUrl(tag, 1), '', pageUrl(tag, 3)]);

      // Retry re-runs the crawl with pages 1+3 as alreadyKnown (never
      // re-fetched) and heals page 2 in place. The hole sits below
      // the fold (page 1's decoded frame fills the viewport), so
      // scroll it into the middle of the screen first, like a user
      // would — a bare ensureVisible parks the button under the
      // reader's translucent top bar, and the tap then hits the bar
      // instead of the button (this Flutter version has no alignment
      // parameter on ensureVisible/scrollUntilVisible, so drag the
      // list until the button sits mid-screen).
      for (var i = 0; i < 5; i++) {
        final center = tester.getCenter(find.text('Retry page'));
        if (center.dy > 150 && center.dy < 700) break;
        await tester.drag(
            find.byType(ListView).first, const Offset(0, -300));
        await tester.pump();
      }
      await tester.tap(find.text('Retry page'));
      for (var i = 0; i < 10 && source.callsFor(chapters[0].id) < 2; i++) {
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 300));
        });
        await tester.pump(const Duration(milliseconds: 200));
      }
      expect(source.callsFor(chapters[0].id), 2);
      final script2 = await waitForScript(tester, source, chapters[0].id);
      expect(source.alreadyKnownByChapter[chapters[0].id]![1],
          {1: pageUrl(tag, 1), 3: pageUrl(tag, 3)});
      script2.emit(2, pageUrl(tag, 2));
      await tester.pump();
      expect(find.text("Page 2 couldn't load"), findsNothing);
      script2.finish();
      await tester.pump();
      await tester.pump();
      expect(find.text('1 / 3'), findsOneWidget);
      await waitForSavedList(tester, store, chapters[0].id,
          [pageUrl(tag, 1), pageUrl(tag, 2), pageUrl(tag, 3)]);
      await endTest(tester, store);
    });

    testWidgets(
        'reader chrome follows the mode in adult mode: picker '
        'selection, top-bar and mode-toggle accents are ember, not '
        'cyan (v1.7.5 audit)', (tester) async {
      // AUDIT ROUND 2 (v1.7.5): the reader's chrome used fixed
      // safe-mode cyan for the chapter-picker selection, the top-bar
      // 'Series' icon and the reading-mode toggle — so in adult mode
      // those controls stayed cyan while the rest of the app was
      // ember/crimson. The fix swaps them to modePrimary(adult)
      // (cyan in safe mode, ember in adult) and drops the fixed
      // panel backgrounds on the refresh SnackBars and the two bottom
      // sheets so the mode-aware theme values apply. The SnackBar /
      // sheet backgrounds are asserted by construction (the override
      // is gone — the theme supplies the mode-aware value); the
      // accents are asserted on the rendered widgets below.
      const tag = 'e';
      final tinyPng = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDw'
        'AEhQGAhKmMIQAAAABJRU5ErkJggg==',
      );
      ImageScraper.instance.testClient = MockClient((request) async =>
          http.Response.bytes(tinyPng, 200, request: request));
      addTearDown(() {
        ImageScraper.instance.testClient = null;
      });
      final source = _StreamingSource();
      final store = await makeStore(source);
      // Adult mode BEFORE pumping: the reader's chrome is built with
      // the mode at load time (setMode is the raw setter — the 18+
      // dialog gates the call sites, not the setter).
      await store.setMode(ContentMode.adult);
      await settleProbes(tester);
      final manga = streamManga(tag);
      final chapters = streamChapters(manga, tag);
      final script = source.scriptFor(chapters[0].id);
      await pumpReader(tester, store, manga, chapters[0], chapters);
      await waitForScript(tester, source, chapters[0].id);

      script.emit(1, pageUrl(tag, 1));
      script.emit(2, pageUrl(tag, 2));
      script.emit(3, pageUrl(tag, 3));
      script.finish();
      await tester.pump();
      await tester.pump();

      // The accent in adult mode is ember (modePrimary(true)), never
      // the safe-mode cyan: the top-bar 'Series' icon and the
      // bottom-bar reading-mode toggle icon.
      final ember = XcomixTheme.modePrimary(true);
      expect(ember, isNot(XcomixTheme.cyan));
      expect(tester.widget<Icon>(find.byIcon(Icons.menu_book)).color,
          ember);
      expect(tester.widget<Icon>(find.byIcon(Icons.auto_stories)).color,
          ember);

      // Open the chapter picker from the bottom-bar chapter title
      // (the top bar shows the same text, so scope the tap to the
      // TextButton — the bottom-bar title).
      await tester.tap(find.descendant(
          of: find.byType(TextButton),
          matching: find.text('Chapter 1')));
      await tester.pump(const Duration(milliseconds: 400));
      // The selected chapter's title carries the mode accent, and
      // its check icon too.
      final selectedTile = find.ancestor(
          of: find.byIcon(Icons.check), matching: find.byType(ListTile));
      expect(selectedTile, findsOneWidget);
      final titleText = tester.widget<Text>(find.descendant(
          of: selectedTile, matching: find.byType(Text)).first);
      expect(titleText.style?.color, ember);
      expect(tester.widget<Icon>(find.byIcon(Icons.check)).color, ember);
      await endTest(tester, store);
    });
  });
}

// ---------------------------------------------------------------------------
// Widget-test fakes (streaming reader group only)
// ---------------------------------------------------------------------------

/// One scripted streaming crawl: the test drives page resolution by
/// hand, exactly like a slow pipe delivering one reader page at a
/// time. [emit] reports a resolved page through onPage, [finish]
/// reports the final list through onComplete and completes the
/// awaited future, [fail] fails the awaited future (the reader then
/// takes its timeout/error path — the callbacks already delivered
/// stay delivered).
class _StreamScript {
  _StreamScript(this.chapterId, {this.totalPages = 3});

  final String chapterId;
  final int totalPages;
  final Map<int, String> resolved = {};
  void Function(int page, String url)? onPage;
  void Function(List<String> urls)? onComplete;
  final Completer<List<String>> _done = Completer<List<String>>();

  Future<List<String>> get future => _done.future;

  List<String> get urls => [
        for (var i = 1; i <= totalPages; i++) resolved[i] ?? '',
      ];

  void emit(int page, String url) {
    resolved[page] = url;
    onPage?.call(page, url);
  }

  void finish() {
    final list = urls;
    onComplete?.call(list);
    if (!_done.isCompleted) _done.complete(list);
  }

  void fail(Object error) {
    if (!_done.isCompleted) _done.completeError(error);
  }
}

/// A fake Katana on the Mihon contract ([HttpMangaSource]) so the
/// real [CatalogService._streamChapterPages] dispatches to its
/// native [chapterPagesStreaming] — a plain [SourceClient] fake
/// would take the fetch-whole-list-then-replay branch and could
/// never stream. Every crawl is manually driven through a
/// [_StreamScript]; chapters with no script get one on first use
/// (its future never completes — the next-chapter warm-up just
/// hangs harmlessly in the background).
class _StreamingSource extends HttpMangaSource {
  final Map<String, _StreamScript> scripts = {};
  final Map<String, int> calls = {};
  final Map<String, List<Map<int, String>>> alreadyKnownByChapter = {};

  _StreamScript scriptFor(String chapterId, {int totalPages = 3}) =>
      scripts.putIfAbsent(
          chapterId, () => _StreamScript(chapterId, totalPages: totalPages));

  int callsFor(String chapterId) => calls[chapterId] ?? 0;

  @override
  int get id => 999001;

  @override
  String get key => 'katana';

  @override
  String get name => 'Katana (streaming test)';

  @override
  String get lang => 'en';

  @override
  String get origin => 'https://mangakatana.com';

  @override
  bool get isAdult => false;

  @override
  String get defaultType => 'Manga';

  @override
  int get versionId => 1;

  @override
  Future<List<ListItem>> latest({int page = 1}) async => [];

  @override
  Future<List<ListItem>> popular() async => [];

  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async => [];

  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async =>
      [];

  @override
  Future<List<Genre>> genreList() async => [];

  @override
  Future<MangaDetail> detail(String detailUrl) async =>
      throw UnimplementedError('detail is not used by the streaming tests');

  @override
  Future<List<String>> chapterPages(String chapterUrl, String mangaUrl) =>
      throw UnimplementedError(
          'chapterPages is not used: the streaming path overrides it');

  @override
  Future<List<String>> chapterPagesStreaming(
    String chapterUrl,
    String mangaUrl, {
    void Function(int page, String url)? onPage,
    void Function(List<String> urls)? onComplete,
    Map<int, String>? alreadyKnown,
  }) async {
    calls[chapterUrl] = (calls[chapterUrl] ?? 0) + 1;
    (alreadyKnownByChapter[chapterUrl] ??= [])
        .add(Map<int, String>.from(alreadyKnown ?? {}));
    var script = scripts[chapterUrl];
    if (script == null) {
      // Next-chapter warm-up (the test never drives it): complete at
      // once with a full list, so the reader's 10-min warm-up timeout
      // timer is cancelled instead of staying pending at teardown
      // (a pending fake-async timer fails the test).
      final list = [
        for (var i = 1; i <= 3; i++) 'https://img.test/warm/$i',
      ];
      for (var i = 0; i < list.length; i++) {
        onPage?.call(i + 1, list[i]);
      }
      onComplete?.call(list);
      return list;
    }
    if (script._done.isCompleted) {
      // A Retry after a failed crawl: the old script's future is
      // spent (completed with the error), so the new crawl needs a
      // fresh one. The persisted pages arrive via alreadyKnown below.
      script = _StreamScript(chapterUrl, totalPages: script.totalPages);
      scripts[chapterUrl] = script;
    }
    script.onPage = onPage;
    script.onComplete = onComplete;
    // Resumed pages are re-reported at once: the reader already
    // holds them, so they are no-ops there — but the report proves
    // the crawl was given the persisted list.
    for (final entry in (alreadyKnown ?? {}).entries) {
      script.resolved[entry.key] = entry.value;
      onPage?.call(entry.key, entry.value);
    }
    return script.future;
  }
}

/// AppStore whose catalog serves ONLY the fake streaming source, so
/// the reader's real catalog path (source resolution +
/// _streamChapterPages) is exercised end to end.
class _StreamingCatalogStore extends AppStore {
  final CatalogService _streamCatalog;

  _StreamingCatalogStore(_StreamingSource source)
      : _streamCatalog = CatalogService(
          safeSources: [source],
          adultSources: [],
        );

  @override
  CatalogService get catalog => _streamCatalog;
}

class _FakePathProvider extends PathProviderPlatform {
  final String docsPath;
  _FakePathProvider(this.docsPath);

  @override
  Future<String?> getApplicationDocumentsPath() async => docsPath;

  @override
  Future<String?> getTemporaryPath() async => docsPath;
}

/// Wakelock is a no-op in tests (no platform channel on the VM): the
/// reader enables it on open, and an unmocked toggle throws a
/// PlatformException that leaks into the next test.
class _FakeWakelock extends WakelockPlusPlatformInterface {
  @override
  Future<void> toggle({required bool enable}) async {}

  @override
  Future<bool> get enabled async => false;
}
