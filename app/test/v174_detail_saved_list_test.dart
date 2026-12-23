// v1.7.4 — Detail pages stop losing a series' information.
//
// USER REPORT (2026-12-03 ~01:43, screenshots, v1.7.3): two history
// titles the user HAS read chapters of — "Pick up a Grimoire, Become
// a Mage" and "The Regressed Mercenary's Machinations" — show the
// saved-copy banner + "0 chapters" + "The chapter list isn't saved
// on this device". His diagnosis: "it doesn't remember where it came
// from which url or site so it can't bring back the information."
//
// ROOT CAUSE (parent-verified in code + live web checks):
// (1) The live detail fetch fails because the title-search fallback
//     cannot find these titles. "Pick up a Grimoire, Become a Mage"
//     is an ALTERNATIVE title — Manganato's canonical title is
//     "Picking up a Grimoire and Becoming a Wizard" (verified live:
//     https://www.manganato.gg/manga/picking-up-a-grimoire-and-becoming-a-wizard
//     lists it under Alternatives), so the exact normalized-title
//     match never hits; the Mercenary title needs up to 8 site
//     searches on a ~1 KB/s connection before the 90 s deadline.
// (2) The app doesn't remember where the title came from: server
//     history rows carry NO source_url (the app sends it, the server
//     never stores it — migration 010 was never deployed), and
//     continue-reading caps at 30 titles, so older titles age out of
//     the only local record of the detail URL.
// (3) Nothing was ever saved for these titles: chapter lists are only
//     persisted on a SUCCESSFUL detail load (v1.7.1) — and the
//     reader's save needs the same failing detail fetch to succeed.
//     Since the live fetch never succeeds for these titles, no saved
//     list exists to fall back to.
//
// THE FIX:
// (a) Derive the detail URL from the last-read chapter id
//     ([CatalogService.detailUrlFromChapterId]): chapter ids are
//     chapter-page URLs, and dropping the chapter segment leaves the
//     detail URL — one direct fetch instead of up to 8 searches.
//     [AppStore.mangaWithLocalSource] now tries that derivation when
//     no snapshot carries the URL, so the detail screen AND the
//     reader fetch direct.
// (b) The reader saves the chapter list on open under the requested
//     id AND the live id (same as the detail screen), with the title.
// (c) Saved lists carry their title now, and
//     [AppStore.savedChapterListFor] falls back to the normalized
//     title (+ slug agreement) when the manga key differs — the same
//     series saved under another source's key still shows.
//
// What these tests lock in:
// (a) the detail URL built from a history entry matches the
//     known-good page URL (recorded URLs — no live network);
// (b) chapter list saved on reader-open, not only on detail load;
// (c) title-fallback lookup finds a saved list when the manga key
//     differs (and refuses a different title / a slug mismatch);
// (d) history entry with read chapters + simulated live-fetch
//     failure shows the saved chapter list (not 0).
//
// Run with: flutter test test/v174_detail_saved_list_test.dart
import 'dart:convert';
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
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/detail.dart';
import 'package:xcomix/screens/reader.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

// ---------------------------------------------------------------------------
// The two reported titles (recorded URLs — no live network in tests)
// ---------------------------------------------------------------------------

/// "The Regressed Mercenary's Machinations" on Manganato (verified
/// live 2026-12-03): canonical title matches the stored title.
const _mercenaryTitle = "The Regressed Mercenary's Machinations";
const _mercenarySlug = 'the-regressed-mercenary-s-machinations';
const _mercenaryId = 'manganato--$_mercenarySlug';
const _mercenaryDetailUrl =
    'https://www.manganato.gg/manga/$_mercenarySlug';
const _mercenaryChapterUrl = '$_mercenaryDetailUrl/chapter-115';

/// The same title on MangaKatana (verified live 2026-12-03): the slug
/// carries Katana's numeric suffix.
const _mercenaryKatanaSlug = 'the-regressed-mercenarys-machinations.27420';
const _mercenaryKatanaId = 'mangakatana--$_mercenaryKatanaSlug';
const _mercenaryKatanaDetailUrl =
    'https://mangakatana.com/manga/$_mercenaryKatanaSlug';
const _mercenaryKatanaChapterUrl = '$_mercenaryKatanaDetailUrl/c115';

/// "Pick up a Grimoire, Become a Mage" on Manganato (verified live
/// 2026-12-03): the stored title is an ALTERNATIVE title — the
/// source's canonical title is "Picking up a Grimoire and Becoming
/// a Wizard", so the title search can never find it.
const _grimoireStoredTitle = 'Pick up a Grimoire, Become a Mage';
const _grimoireDetailUrl =
    'https://www.manganato.gg/manga/picking-up-a-grimoire-and-becoming-a-wizard';
const _grimoireChapterUrl = '$_grimoireDetailUrl/chapter-13';

/// The Manga as a server history row builds it (library.dart):
/// id/slug/title/cover/isAdult/source, NO sourceUrl.
Manga _historyRowManga() => Manga(
      id: _mercenaryId,
      slug: _mercenarySlug,
      title: _mercenaryTitle,
      coverUrl: 'https://example.invalid/cover.jpg',
      status: '',
      type: '',
      isAdult: false,
      source: 'manganato',
    );

/// A continue-reading entry for the same title, as the store holds
/// it: full Manga JSON (deliberately WITHOUT a sourceUrl — the
/// derivation must recover the URL from the chapter id, not from a
/// stored link) + the last-read chapter id.
Map<String, dynamic> _continueSeed() => {
      _mercenaryId: {
        'manga': _historyRowManga().toJson(),
        'chapter_id': _mercenaryChapterUrl,
        'at': DateTime.now().toIso8601String(),
      },
    };

Chapter _chapter(String id, String number, {String? createdAt}) => Chapter(
      id: id,
      mangaId: _mercenaryId,
      number: number,
      title: '',
      createdAt: createdAt,
    );

MangaDetail _cannedDetail() {
  final manga = makeManga(
    source: 'manganato',
    sourceUrl: _mercenaryDetailUrl,
    title: _mercenaryTitle,
    coverUrl: 'https://example.invalid/cover.jpg',
  );
  return MangaDetail(
    manga: manga,
    genres: const [],
    chapters: [
      _chapter('$_mercenaryDetailUrl/chapter-114', '114'),
      _chapter(_mercenaryChapterUrl, '115'),
    ],
    author: '',
    synopsis: '',
    ratingCount: 0,
  );
}

/// Fake Manganato source: detail() records the URL it was called
/// with (proving the fetch went direct) and either returns the canned
/// detail or throws. search() FAILS the test if called — the
/// derivation must keep the fetch off the title-search path.
class _FakeManganatoSource implements SourceClient {
  String? lastDetailUrl;
  int searchCalls = 0;
  final bool throwOnDetail;
  final MangaDetail? canned;
  _FakeManganatoSource({required this.throwOnDetail, this.canned});

  @override
  String get key => 'manganato';
  @override
  String get origin => 'https://www.manganato.gg';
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
  Future<List<ListItem>> search(String q, {int page = 1}) async {
    searchCalls++;
    throw StateError(
        'search must not be called — the fetch must go direct');
  }

  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async =>
      [];
  @override
  Future<List<Genre>> genreList() async => [];
  @override
  Future<MangaDetail> detail(String detailUrl) async {
    lastDetailUrl = detailUrl;
    if (throwOnDetail) throw StateError('live fetch failed');
    return canned!;
  }

  @override
  Future<List<String>> chapterPages(String chapterUrl, String mangaUrl) async =>
      [];
}

class _FakeCatalogStore extends AppStore {
  final CatalogService _fake;
  _FakeCatalogStore(this._fake);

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

class _FakeWakelock extends WakelockPlusPlatformInterface {
  @override
  Future<void> toggle({required bool enable}) async {}

  @override
  Future<bool> get enabled async => false;
}

void main() {
  late Directory tmpDocs;

  setUpAll(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null,
    );
    tmpDocs = await Directory.systemTemp.createTemp('xcomix-v174-detail-');
    PathProviderPlatform.instance = _FakePathProvider(tmpDocs.path);
    WakelockPlusPlatformInterface.instance = _FakeWakelock();
    await DownloadManager.instance.init();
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
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  /// A store whose catalog is the fake Manganato source, with the
  /// continue-reading entry seeded (unless [seedContinue] is false).
  /// The fake is the SAME instance in both lists: _sourceFor picks
  /// the first key match, so two instances would measure the harness.
  Future<(_FakeCatalogStore, _FakeManganatoSource)> readyStore({
    required bool throwOnDetail,
    MangaDetail? canned,
    bool seedContinue = true,
  }) async {
    if (seedContinue) {
      SharedPreferences.setMockInitialValues({
        'xcomix_continue_reading': jsonEncode(_continueSeed()),
      });
    }
    final fake = _FakeManganatoSource(
        throwOnDetail: throwOnDetail,
        canned: throwOnDetail ? null : (canned ?? _cannedDetail()));
    final catalog = CatalogService(
      safeSources: [fake],
      adultSources: [fake],
    );
    final store = _FakeCatalogStore(catalog);
    await store.init();
    return (store, fake);
  }

  Future<void> pumpDetail(WidgetTester tester, AppStore store) async {
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          home: DetailScreen(manga: _historyRowManga()),
        ),
      ),
    );
    // The fake catalog answers immediately; the comments widget's
    // backend fetch fails fast offline. Settle both, then dispose.
    await tester.pump(const Duration(seconds: 2));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(seconds: 2));
    });
    await tester.pump(const Duration(seconds: 5));
  }

  Future<void> clearSavedLists() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('xcomix_saved_chapter_lists');
  }

  /// Poll until the store holds a saved chapter list for [mangaId]
  /// (the reader's save is unawaited fire-and-forget).
  Future<void> waitForSavedList(
      WidgetTester tester, AppStore store, String mangaId) async {
    for (var i = 0; i < 40; i++) {
      if (store.savedChapterList(mangaId) != null) return;
      await tester.pump(const Duration(milliseconds: 100));
    }
    fail('saved chapter list for $mangaId never landed');
  }

  group('detailUrlFromChapterId (v1.7.4)', () {
    test('Manganato chapter URL -> known-good detail URL', () {
      expect(
        CatalogService.detailUrlFromChapterId(_mercenaryChapterUrl),
        _mercenaryDetailUrl,
      );
    });

    test('Katana chapter URL (numeric-suffix slug) -> detail URL', () {
      expect(
        CatalogService.detailUrlFromChapterId(_mercenaryKatanaChapterUrl),
        _mercenaryKatanaDetailUrl,
      );
    });

    test('Grimoire chapter URL -> known-good detail URL', () {
      expect(
        CatalogService.detailUrlFromChapterId(_grimoireChapterUrl),
        _grimoireDetailUrl,
      );
    });

    test('trailing-slash chapter URLs lose the chapter segment', () {
      expect(
        CatalogService.detailUrlFromChapterId(
            'https://manhwabuddy.com/manhwa/harem-king/chapter-60/'),
        'https://manhwabuddy.com/manhwa/harem-king',
      );
      expect(
        CatalogService.detailUrlFromChapterId(
            'https://manhuahot.com/manga/some-title/chap-156/'),
        'https://manhuahot.com/manga/some-title',
      );
      expect(
        CatalogService.detailUrlFromChapterId(
            'https://www.mangatown.com/manga/some-title/c545/'),
        'https://www.mangatown.com/manga/some-title',
      );
    });

    test('a .5 chapter URL loses the chapter segment too', () {
      expect(
        CatalogService.detailUrlFromChapterId(
            'https://www.manganato.gg/manga/some-title/chapter-30-5'),
        'https://www.manganato.gg/manga/some-title',
      );
    });

    test('the Grimoire stored title is an alternative title — the '
        'title search cannot match it', () {
      // Root cause (1) for "Pick up a Grimoire, Become a Mage": the
      // source's canonical title is "Picking up a Grimoire and
      // Becoming a Wizard" (verified live 2026-12-03), so the exact
      // normalized-title match in the title-search fallback never
      // hits — the detail URL has to come from the chapter id.
      expect(
        CatalogService.normalizeTitle(_grimoireStoredTitle),
        isNot(CatalogService.normalizeTitle(
            'Picking up a Grimoire and Becoming a Wizard')),
      );
    });

    test('a gallery id already IS the detail URL', () {
      expect(
        CatalogService.detailUrlFromChapterId('https://nhentai.to/g/123456/'),
        'https://nhentai.to/g/123456',
      );
      expect(
        CatalogService.detailUrlFromChapterId(
            'https://hentaifox.com/gallery/123456/'),
        'https://hentaifox.com/gallery/123456',
      );
    });

    test('non-URLs return null', () {
      expect(CatalogService.detailUrlFromChapterId(''), isNull);
      expect(CatalogService.detailUrlFromChapterId('12345'), isNull);
      expect(CatalogService.detailUrlFromChapterId('chapter-12'), isNull);
      expect(CatalogService.detailUrlFromChapterId('not a url'), isNull);
    });
  });

  group('savedChapterListFor: title fallback (v1.7.4)', () {
    Future<AppStore> plainStore() async {
      final store = AppStore();
      await store.init();
      addTearDown(store.dispose);
      await clearSavedLists();
      return store;
    }

    test('exact key still wins', () async {
      final store = await plainStore();
      await store.saveChapterList(_mercenaryId,
          [_chapter(_mercenaryChapterUrl, '115')],
          title: _mercenaryTitle);
      final found = store.savedChapterListFor(_historyRowManga());
      expect(found, isNotNull);
      expect(found!.map((c) => c.number).toList(), ['115']);
    });

    test('same title under another source key is found', () async {
      final store = await plainStore();
      // Saved when the title was opened from its Katana copy...
      await store.saveChapterList(_mercenaryKatanaId, [
        _chapter('$_mercenaryKatanaDetailUrl/c114', '114'),
        _chapter(_mercenaryKatanaChapterUrl, '115'),
      ], title: _mercenaryTitle);
      // ...looked up from its Manganato history row.
      final found = store.savedChapterListFor(_historyRowManga());
      expect(found, isNotNull,
          reason: 'the normalized-title fallback must bridge the keys');
      expect(found!.map((c) => c.number).toList(), ['114', '115']);
      // Chapters are stamped with the WANTED id, so the rows open
      // the reader for the title the user asked about.
      expect(found.map((c) => c.mangaId).toSet(), {_mercenaryId});
    });

    test('a different title is refused', () async {
      final store = await plainStore();
      await store.saveChapterList(_mercenaryKatanaId,
          [_chapter(_mercenaryKatanaChapterUrl, '115')],
          title: _mercenaryTitle);
      final other = Manga(
        id: 'manganato--some-other-title',
        slug: 'some-other-title',
        title: 'Some Other Title',
        coverUrl: '',
        status: '',
        type: '',
        isAdult: false,
        source: 'manganato',
      );
      expect(store.savedChapterListFor(other), isNull);
    });

    test('same title but a different slug is refused (namesake guard)',
        () async {
      final store = await plainStore();
      await store.saveChapterList(_mercenaryKatanaId,
          [_chapter(_mercenaryKatanaChapterUrl, '115')],
          title: _mercenaryTitle);
      final namesake = Manga(
        id: 'manganato--the-regressed-mercenarys-machinations-doujin',
        slug: 'the-regressed-mercenarys-machinations-doujin',
        title: _mercenaryTitle,
        coverUrl: '',
        status: '',
        type: '',
        isAdult: false,
        source: 'manganato',
      );
      expect(store.savedChapterListFor(namesake), isNull,
          reason: 'the slug must agree too when both sides carry one');
    });

    test('a legacy entry without a title is found by slug', () async {
      final store = await plainStore();
      // Old shape: no title stored (v1.7.1 callers passed none).
      await store.saveChapterList(_mercenaryKatanaId, [
        _chapter('$_mercenaryKatanaDetailUrl/c114', '114'),
        _chapter(_mercenaryKatanaChapterUrl, '115'),
      ]);
      final found = store.savedChapterListFor(_historyRowManga());
      expect(found, isNotNull,
          reason: 'legacy entries fall back to the normalized slug');
      expect(found!.map((c) => c.number).toList(), ['114', '115']);
    });

    test('nothing saved under any key returns null', () async {
      final store = await plainStore();
      expect(store.savedChapterListFor(_historyRowManga()), isNull);
    });

    test('new shape round-trips through savedChapterList', () async {
      final store = await plainStore();
      await store.saveChapterList(_mercenaryId, [
        _chapter('$_mercenaryDetailUrl/chapter-114', '114',
            createdAt: '2026-11-01'),
        _chapter(_mercenaryChapterUrl, '115', createdAt: '2026-11-02'),
      ], title: _mercenaryTitle);
      final saved = store.savedChapterList(_mercenaryId);
      expect(saved, isNotNull);
      expect(saved!.map((c) => c.number).toList(), ['114', '115']);
      expect(saved.map((c) => c.createdAt).toList(),
          ['2026-11-01', '2026-11-02']);
    });
  });

  group('detail screen: derived URL + title fallback (v1.7.4)', () {
    testWidgets('history tap fetches direct from the derived URL, '
        'never by title search', (tester) async {
      final (store, fake) = await readyStore(throwOnDetail: false);
      await clearSavedLists();
      await pumpDetail(tester, store);

      expect(fake.lastDetailUrl, _mercenaryDetailUrl,
          reason: 'the chapter id must yield the detail URL');
      expect(fake.searchCalls, 0,
          reason: 'the fetch must never fall back to title search');
      expect(find.text('2 chapters'), findsOneWidget);
      // The successful load saved the list under the history id.
      final saved = store.savedChapterList(_mercenaryId);
      expect(saved, isNotNull);
      expect(saved!.map((c) => c.number).toList(), ['114', '115']);
      store.dispose();
    }, timeout: const Timeout(Duration(minutes: 2)));

    testWidgets('failed live load shows the saved list even when the '
        'save key differs', (tester) async {
      final (store, fake) = await readyStore(throwOnDetail: true);
      await clearSavedLists();
      // Saved when the title was opened from its Katana copy...
      await store.saveChapterList(_mercenaryKatanaId, [
        _chapter('$_mercenaryKatanaDetailUrl/c114', '114'),
        _chapter(_mercenaryKatanaChapterUrl, '115'),
      ], title: _mercenaryTitle);
      await pumpDetail(tester, store);

      // The derivation still ran (the fetch went direct, then failed).
      expect(fake.lastDetailUrl, _mercenaryDetailUrl);
      expect(fake.searchCalls, 0);
      // ...and the saved copy shows the Katana-saved list, not 0.
      expect(
          find.text('Showing your saved copy — the live page couldn\'t be '
              'reached.'),
          findsOneWidget);
      expect(find.text('2 chapters'), findsOneWidget);
      expect(
          find.text('Saved chapter list — it may be out of date. Tap '
              'Retry to refresh it live.'),
          findsOneWidget);
      expect(
          find.text('The chapter list isn\'t saved on this device — tap '
              'Retry to load it live.'),
          findsNothing);
      expect(find.text('Resume Ch. 115'), findsOneWidget);
      store.dispose();
    }, timeout: const Timeout(Duration(minutes: 2)));
  });

  group('reader: chapter list saved on open (v1.7.4)', () {
    Future<void> pumpReader(
      WidgetTester tester,
      AppStore store,
      Manga manga,
      Chapter chapter,
    ) async {
      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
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
              allChapters: const [],
            ),
          ),
        ),
      );
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 500));
      });
    }

    testWidgets('opening a chapter from history saves its list',
        (tester) async {
      final (store, fake) = await readyStore(throwOnDetail: false);
      await clearSavedLists();
      final chapter = _chapter(_mercenaryChapterUrl, '115');
      await pumpReader(tester, store, _historyRowManga(), chapter);

      // The reader fetched the list (direct, from the derived URL)
      // and saved it — a later failed detail open will show it.
      expect(fake.lastDetailUrl, _mercenaryDetailUrl);
      expect(fake.searchCalls, 0);
      await waitForSavedList(tester, store, _mercenaryId);
      final saved = store.savedChapterList(_mercenaryId);
      expect(saved!.map((c) => c.number).toList(), ['114', '115']);
      await tester.pumpWidget(const SizedBox.shrink());
      store.dispose();
    }, timeout: const Timeout(Duration(minutes: 2)));
  });
}
