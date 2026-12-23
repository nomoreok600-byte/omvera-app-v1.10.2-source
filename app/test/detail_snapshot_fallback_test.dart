/// v1.5.0, item 5 — a just-read title fails to load.
///
/// Regression tests for the 2026-11-11 report: tapping a history row for
/// "Harem King's Journey in Another World: The Strongest Warrior Uncle
/// Takes Wives from All Races" showed "Could not load this title. /
/// Bad state: Title not found: ..." with only a Retry button, one minute
/// after the user had read it.
///
/// Root cause (verified live 2026-11-11):
/// - The history row carries NO sourceUrl (HistoryEntry has no source_url
///   field; the server never receives one), so CatalogService.detail()
///   falls into _detailByTitle (catalog.dart:468).
/// - adultDetailUrlFor() (catalog.dart:538) only rebuilds detail URLs for
///   nhentai-to / hentaifox / hentaidb — NOT for Buddy — so no direct
///   fetch happens.
/// - The title search cannot match either: the source's own page calls
///   the title "Harem King" (the long title appears nowhere on the
///   detail page, its alt titles, or its search results), so the exact
///   normalized-title match fails; and the source's search for the full
///   long title returns HTTP 500 (reproduced twice from this VM).
///   _detailByTitle then throws StateError('Title not found: ...').
/// - The raw StateError text leaked to the user because userFacingError()
///   had no filter for Dart exception boilerplate ("Bad state: ...").
/// - The app DID hold the live detail URL locally: the continue-reading
///   snapshot stores the full Manga JSON (source_url included) — but
///   nothing consulted it.
///
/// What these tests lock in:
/// (a) a title present in the local snapshot opens its detail even when
///     the live detail fetch throws the real StateError (through the
///     REAL CatalogService + a fake Buddy source whose search returns no
///     exact match, exactly like the live source);
/// (a2) when the snapshot carries a sourceUrl, the live fetch goes direct
///     and the full detail loads (no title search, no saved-copy banner);
/// (b) with no snapshot at all, the error shown contains no raw exception
///     text — no "Bad state", no "Title not found", no class names — only
///     the friendly message + Retry;
/// (c) the store preserves sourceUrl/slug on history (continue-reading)
///     and library (guest bookmark) entries, and enriches a source-less
///     history-style Manga from the snapshot.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/downloads.dart';
import 'package:xcomix/fx.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/detail.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/store.dart';

/// The exact title from the user's screenshot / history row.
const _longTitle =
    'Harem King\'s Journey in Another World: The Strongest Warrior Uncle '
    'Takes Wives from All Races';

/// The title the source itself uses (live detail page <title> / h1).
const _sourceTitle = 'Harem King';

const _buddyDetailUrl = 'https://manhwabuddy.com/manhwa/harem-king/';
const _buddyChapterUrl =
    'https://manhwabuddy.com/manhwa/harem-king/chapter-60/';

/// The Manga as a server history row builds it (library.dart): id/slug/
/// title/cover/isAdult/source, NO sourceUrl — the construction that
/// forces the catalog's title-search fallback.
Manga _historyRowManga() => Manga(
      id: 'buddy--harem-king',
      slug: 'harem-king',
      title: _longTitle,
      coverUrl: 'https://example.invalid/cover.jpg',
      status: '',
      type: '',
      isAdult: true,
      source: 'buddy',
    );

/// The Manga as the live detail / continue-reading snapshot stores it:
/// same id/slug, the source's own short title, full sourceUrl.
Manga _snapshotManga() => makeManga(
      source: 'buddy',
      sourceUrl: _buddyDetailUrl,
      title: _sourceTitle,
      coverUrl: 'https://example.invalid/cover.jpg',
      status: 'Completed',
      type: 'Manhwa',
      isAdult: true,
    );

MangaDetail _cannedDetail() {
  final manga = _snapshotManga();
  return MangaDetail(
    manga: manga,
    genres: const [],
    chapters: [
      Chapter(
          id: _buddyChapterUrl, mangaId: manga.id, number: '60', title: ''),
      Chapter(
          id: 'https://manhwabuddy.com/manhwa/harem-king/chapter-59/',
          mangaId: manga.id,
          number: '59',
          title: ''),
    ],
    author: 'Processor st',
    synopsis: 'A saved synopsis.',
    ratingCount: 0,
  );
}

/// Fake Buddy source reproducing the LIVE behaviour for this title:
/// search returns no exact normalized-title match for the long title
/// (live: the short "Harem King" listing title never equals the long
/// stored title, and the full-title search HTTP-500s — either way the
/// search yields nothing usable), and detail() either throws the exact
/// production StateError or returns the canned detail.
class _FakeBuddySource implements SourceClient {
  final bool throwOnDetail;
  final MangaDetail? canned;
  _FakeBuddySource({required this.throwOnDetail, this.canned});

  @override
  String get key => 'buddy';
  @override
  String get origin => 'https://manhwabuddy.com';
  @override
  bool get isAdult => true;
  @override
  String get defaultType => 'Manhwa';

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
  Future<MangaDetail> detail(String detailUrl) async {
    if (throwOnDetail) throw StateError('Title not found: $_longTitle');
    return canned!;
  }

  @override
  Future<List<String>> chapterPages(String chapterUrl, String mangaUrl) async =>
      [];
}

class _SnapshotStore extends AppStore {
  final CatalogService _fake;
  _SnapshotStore(this._fake);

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

void main() {
  late Directory tmpDocs;

  setUpAll(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null,
    );
    // Seed ONCE: adult mode on + the continue-reading entry the reader
    // records — full Manga JSON incl. source_url, last-read chapter 60.
    // (SharedPreferences mock values persist across the tests in this
    // file, so the no-snapshot test clears the key via the prefs
    // instance instead of re-seeding.)
    SharedPreferences.setMockInitialValues({
      'xcomix_adult': '1',
      'xcomix_continue_reading': jsonEncode({
        'buddy--harem-king': {
          'manga': _snapshotManga().toJson(),
          'chapter_id': _buddyChapterUrl,
          'at': DateTime.now().toIso8601String(),
        },
      }),
    });
    tmpDocs = await Directory.systemTemp.createTemp('xcomix-snapshot-test-');
    PathProviderPlatform.instance = _FakePathProvider(tmpDocs.path);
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
  });

  /// A store whose catalog is the fake Buddy source. When [withSnapshot]
  /// is false the seeded continue-reading entry is cleared, so the
  /// device holds nothing for this title.
  Future<AppStore> readyStore({
    required bool throwOnDetail,
    required bool withSnapshot,
  }) async {
    final fake = CatalogService(
      // Both lists carry the same fake: _sourceFor picks the first
      // key match (safe list first), so the safe fake must answer the
      // same way as the adult one or the test would measure the
      // harness, not the app.
      safeSources: [
        _FakeBuddySource(
            throwOnDetail: throwOnDetail,
            canned: throwOnDetail ? null : _cannedDetail()),
      ],
      adultSources: [
        _FakeBuddySource(
            throwOnDetail: throwOnDetail,
            canned: throwOnDetail ? null : _cannedDetail()),
      ],
    );
    final store = _SnapshotStore(fake);
    await store.init();
    if (!withSnapshot) {
      // The device must hold nothing for this title: clear both the
      // continue-reading entry and any guest bookmark (an earlier test
      // in this file bookmarks the same title).
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('xcomix_continue_reading', '{}');
      await prefs.setStringList('xcomix_guest_bookmarks', []);
    }
    return store;
  }

  Future<void> pumpDetail(WidgetTester tester, AppStore store) async {
    await tester.pumpWidget(
      MaterialApp(
        home: ChangeNotifierProvider<AppStore>.value(
          value: store,
          child: DetailScreen(manga: _historyRowManga()),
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

  group('userFacingError strips raw exception text (item 5d)', () {
    test('StateError / Bad state / Title not found are suppressed', () {
      expect(userFacingError(StateError('Title not found: $_longTitle')),
          isNull);
      expect(
          userFacingError('Bad state: Title not found: $_longTitle'), isNull);
      expect(userFacingError('Bad state: No element'), isNull);
      expect(userFacingError('ArgumentError: Unknown source for x'), isNull);
      expect(
          userFacingError('TimeoutException after 0:01:00: Future not '
              'completed'),
          isNull);
      expect(userFacingError('HttpException: HTTP 500 for https://x'), isNull);
    });

    test('clean human messages still pass through', () {
      expect(userFacingError('Invalid credentials'), 'Invalid credentials');
      expect(userFacingError('Network error'), 'Network error');
      expect(userFacingError('Something went wrong'), 'Something went wrong');
      expect(userFacingError("This title couldn't be loaded right now."),
          "This title couldn't be loaded right now.");
    });
  });

  group('store preserves sourceUrl/slug (item 5c)', () {
    test('recordContinue round-trips sourceUrl and slug', () async {
      final store = AppStore();
      await store.init();
      addTearDown(store.dispose);
      final manga = _snapshotManga();
      await store.recordContinue(manga, _buddyChapterUrl);
      final entries = store.continueReading();
      expect(entries, hasLength(1));
      expect(entries.first.manga.sourceUrl, _buddyDetailUrl);
      expect(entries.first.manga.slug, 'harem-king');
      expect(entries.first.manga.id, 'buddy--harem-king');
      expect(entries.first.chapterId, _buddyChapterUrl);
    });

    test('guest bookmark round-trips sourceUrl and slug', () async {
      final store = AppStore();
      await store.init();
      addTearDown(store.dispose);
      await store.toggleGuestBookmark(_snapshotManga());
      final mangas = store.guestBookmarkMangas();
      expect(mangas, hasLength(1));
      expect(mangas.first.sourceUrl, _buddyDetailUrl);
      expect(mangas.first.slug, 'harem-king');
    });

    test('mangaWithLocalSource enriches a source-less history Manga',
        () async {
      final store = await readyStore(
          throwOnDetail: true, withSnapshot: true);
      addTearDown(store.dispose);
      final enriched = store.mangaWithLocalSource(_historyRowManga());
      expect(enriched.sourceUrl, _buddyDetailUrl);
      expect(enriched.source, 'buddy');
      expect(enriched.slug, 'harem-king');
      // The stored (history) title is kept — only the link is filled in.
      expect(enriched.title, _longTitle);
    });

    test('localDetailSnapshot returns the saved copy + chapter', () async {
      final store = await readyStore(
          throwOnDetail: true, withSnapshot: true);
      addTearDown(store.dispose);
      final snap = store.localDetailSnapshot(_historyRowManga());
      expect(snap, isNotNull);
      expect(snap!.manga.sourceUrl, _buddyDetailUrl);
      expect(snap.chapterId, _buddyChapterUrl);
    });

    test('localDetailSnapshot is null with nothing stored', () async {
      final store = await readyStore(
          throwOnDetail: true, withSnapshot: true);
      addTearDown(store.dispose);
      // A different title the device has never seen: no snapshot.
      final unknown = Manga(
        id: 'buddy--never-seen-title',
        slug: 'never-seen-title',
        title: 'Never Seen Title',
        coverUrl: '',
        status: '',
        type: '',
        isAdult: true,
        source: 'buddy',
      );
      expect(store.localDetailSnapshot(unknown), isNull);
    });
  });

  group('detail screen (item 5a/5b)', () {
    testWidgets('snapshot title opens from saved copy when live fetch throws',
        (tester) async {
      final store = await readyStore(
          throwOnDetail: true, withSnapshot: true);
      await pumpDetail(tester, store);

      // The detail OPENS from local data instead of failing entirely.
      expect(find.text(_sourceTitle), findsWidgets);
      expect(
          find.text('Showing your saved copy — the live page couldn\'t be '
              'reached.'),
          findsOneWidget);
      // The saved chapter list is unknown — the screen says so, and
      // offers Retry + Resume instead of a bare error.
      expect(
          find.text('The chapter list isn\'t saved on this device — tap '
              'Retry to load it live.'),
          findsOneWidget);
      expect(find.text('Retry'), findsWidgets);
      expect(find.text('Resume reading'), findsOneWidget);
      // No raw exception text anywhere on screen.
      expect(find.textContaining('Bad state'), findsNothing);
      expect(find.textContaining('Title not found'), findsNothing);
      expect(find.textContaining('StateError'), findsNothing);
      expect(find.text('Could not load this title.'), findsNothing);
      store.dispose();
    });

    testWidgets('snapshot sourceUrl makes the live fetch go direct',
        (tester) async {
      final store = await readyStore(
          throwOnDetail: false, withSnapshot: true);
      await pumpDetail(tester, store);

      // Live detail loaded (chapters present, no saved-copy banner):
      // the enrichment meant the catalog never needed the title search.
      expect(find.text('Chapters'), findsOneWidget);
      expect(find.text('2 chapters'), findsOneWidget);
      expect(
          find.text('Showing your saved copy — the live page couldn\'t be '
              'reached.'),
          findsNothing);
      expect(find.textContaining('Bad state'), findsNothing);
      expect(find.textContaining('Title not found'), findsNothing);
      store.dispose();
    });

    testWidgets('no snapshot: friendly error, no raw exception text',
        (tester) async {
      final store = await readyStore(
          throwOnDetail: true, withSnapshot: false);
      await pumpDetail(tester, store);

      expect(find.text('Could not load this title.'), findsOneWidget);
      expect(find.text("This title couldn't be loaded right now."),
          findsOneWidget);
      expect(find.text('Retry'), findsWidgets);
      expect(find.textContaining('Bad state'), findsNothing);
      expect(find.textContaining('Title not found'), findsNothing);
      expect(find.textContaining('StateError'), findsNothing);
      expect(find.textContaining(_longTitle), findsNothing);
      store.dispose();
    });
  });
}
