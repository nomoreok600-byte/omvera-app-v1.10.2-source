/// v1.7.1 — saved chapter lists on the detail screen.
///
/// User report (2026-12-02, video): "30 Years Since the Prologue"
/// (Katana) showed the saved-copy banner + "0 chapters" even though
/// the user had read Chapter 1 a few hours earlier. Cause
/// (parent-verified): the Katana detail page is 67 KB and live, but
/// the user's connection drops to ~0.30 KB/s (67 KB needs ~3.5 min)
/// while the detail screen gives up after 60 s — and the saved copy
/// never carried a chapter list, so the screen had nothing to show.
///
/// What this build changes:
/// - A successful live detail load persists its chapter list
///   (AppStore.saveChapterList); a later failed load shows that list
///   instead of "0 chapters", honestly marked as the saved copy.
/// - The detail deadline is 90 s (raised from 60 s): it catches the
///   67 KB page down to ~0.75 KB/s, and a failed load is no longer
///   catastrophic now that the saved list exists.
///
/// What these tests lock in:
/// (a) saveChapterList round-trips chapters (id/number/title/date);
///     fresh saves replace the old list; an empty save never wipes a
///     good saved list; corrupt stored JSON returns null, never throws;
///     only the 50 most recently saved titles are kept.
/// (b) a live load succeeds -> the chapter list is saved.
/// (c) a failed load WITH a saved list shows the saved chapters
///     (count, rows, banner, staleness note, "Resume Ch. N") and
///     does NOT show the "isn't saved" text or a duplicate standalone
///     Resume button.
/// (d) tapping a saved chapter row opens the reader.
/// (e) a fresh live load replaces the saved list.
/// (f) a failed load with NO saved list keeps the old behaviour
///     exactly ("isn't saved" text + standalone Resume button).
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

/// The exact title from the user's screenshot / history row (same
/// title as test/detail_snapshot_fallback_test.dart).
const _longTitle =
    'Harem King\'s Journey in Another World: The Strongest Warrior Uncle '
    'Takes Wives from All Races';

/// The title the source itself uses (live detail page <title> / h1).
const _sourceTitle = 'Harem King';

const _buddyDetailUrl = 'https://manhwabuddy.com/manhwa/harem-king/';
const _buddyChapterUrl =
    'https://manhwabuddy.com/manhwa/harem-king/chapter-60/';
const _buddyChapter59Url =
    'https://manhwabuddy.com/manhwa/harem-king/chapter-59/';
const _mangaId = 'buddy--harem-king';

/// The Manga as a server history row builds it (library.dart): id/slug/
/// title/cover/isAdult/source, NO sourceUrl.
Manga _historyRowManga() => Manga(
      id: _mangaId,
      slug: 'harem-king',
      title: _longTitle,
      coverUrl: 'https://example.invalid/cover.jpg',
      status: '',
      type: '',
      isAdult: true,
      source: 'buddy',
    );

/// The Manga as the live detail / continue-reading snapshot stores it.
Manga _snapshotManga() => makeManga(
      source: 'buddy',
      sourceUrl: _buddyDetailUrl,
      title: _sourceTitle,
      coverUrl: 'https://example.invalid/cover.jpg',
      status: 'Completed',
      type: 'Manhwa',
      isAdult: true,
    );

Chapter _chapter(String id, String number, {String? createdAt}) => Chapter(
      id: id,
      mangaId: _mangaId,
      number: number,
      title: '',
      createdAt: createdAt,
    );

/// Canned live detail: chapters oldest -> newest, as the MangaDetail
/// contract promises.
MangaDetail _cannedDetail() {
  final manga = _snapshotManga();
  return MangaDetail(
    manga: manga,
    genres: const [],
    chapters: [
      _chapter(_buddyChapter59Url, '59', createdAt: '2026-11-01'),
      _chapter(_buddyChapterUrl, '60', createdAt: '2026-11-02'),
    ],
    author: 'Processor st',
    synopsis: 'A saved synopsis.',
    ratingCount: 0,
  );
}

/// A different canned detail (one chapter only) for the replace test.
MangaDetail _cannedDetailSingle() {
  final manga = _snapshotManga();
  return MangaDetail(
    manga: manga,
    genres: const [],
    chapters: [_chapter(_buddyChapter59Url, '59')],
    author: 'Processor st',
    synopsis: 'A saved synopsis.',
    ratingCount: 0,
  );
}

/// Fake Buddy source: detail() either throws the exact production
/// StateError or returns the canned detail.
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

/// Wakelock is a no-op in tests (no platform channel on the VM): the
/// reader enables it on open, and an unmocked toggle throws a
/// PlatformException that leaks into the next test.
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
    // Seed ONCE: adult mode on + the continue-reading entry the reader
    // records — full Manga JSON incl. source_url, last-read chapter 60.
    SharedPreferences.setMockInitialValues({
      'xcomix_adult': '1',
      'xcomix_continue_reading': jsonEncode({
        _mangaId: {
          'manga': _snapshotManga().toJson(),
          'chapter_id': _buddyChapterUrl,
          'at': DateTime.now().toIso8601String(),
        },
      }),
    });
    tmpDocs = await Directory.systemTemp.createTemp('xcomix-v171-test-');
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
  });

  /// A store whose catalog is the fake Buddy source. [canned] is the
  /// detail a successful live load returns (null with [throwOnDetail]).
  Future<AppStore> readyStore({
    required bool throwOnDetail,
    MangaDetail? canned,
  }) async {
    final fake = CatalogService(
      // Both lists carry the same fake: _sourceFor picks the first
      // key match (safe list first), so the safe fake must answer the
      // same way as the adult one or the test would measure the
      // harness, not the app.
      safeSources: [
        _FakeBuddySource(
            throwOnDetail: throwOnDetail,
            canned: throwOnDetail ? null : (canned ?? _cannedDetail())),
      ],
      adultSources: [
        _FakeBuddySource(
            throwOnDetail: throwOnDetail,
            canned: throwOnDetail ? null : (canned ?? _cannedDetail())),
      ],
    );
    final store = _SnapshotStore(fake);
    await store.init();
    return store;
  }

  Future<void> pumpDetail(WidgetTester tester, AppStore store) async {
    // The provider sits ABOVE MaterialApp: the detail screen pushes
    // the reader onto the Navigator, and a pushed route is a sibling
    // of home — a provider inside home would not cover it
    // (ProviderNotFoundException in the reader).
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

  /// Clears any saved chapter list (mock prefs persist across tests
  /// in this file, so tests that need "no saved list" must clear it).
  Future<void> clearSavedLists() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('xcomix_saved_chapter_lists');
  }

  group('store: saveChapterList / savedChapterList (v1.7.1)', () {
    test('round-trips chapters incl. dates', () async {
      final store = AppStore();
      await store.init();
      addTearDown(store.dispose);
      await clearSavedLists();
      await store.saveChapterList(_mangaId, [
        _chapter(_buddyChapter59Url, '59', createdAt: '2026-11-01'),
        _chapter(_buddyChapterUrl, '60', createdAt: '2026-11-02'),
      ]);
      final saved = store.savedChapterList(_mangaId);
      expect(saved, isNotNull);
      expect(saved!.map((c) => c.number).toList(), ['59', '60']);
      expect(saved.map((c) => c.id).toList(),
          [_buddyChapter59Url, _buddyChapterUrl]);
      expect(saved.map((c) => c.mangaId).toList(), [_mangaId, _mangaId]);
      expect(saved.map((c) => c.createdAt).toList(),
          ['2026-11-01', '2026-11-02']);
    });

    test('returns null when nothing saved', () async {
      final store = AppStore();
      await store.init();
      addTearDown(store.dispose);
      await clearSavedLists();
      expect(store.savedChapterList(_mangaId), isNull);
      expect(store.savedChapterList(''), isNull);
    });

    test('fresh save replaces the saved list', () async {
      final store = AppStore();
      await store.init();
      addTearDown(store.dispose);
      await clearSavedLists();
      await store.saveChapterList(_mangaId, [_chapter('u1', '58')]);
      expect(store.savedChapterList(_mangaId)!.map((c) => c.number).toList(),
          ['58']);
      await store.saveChapterList(_mangaId, [
        _chapter(_buddyChapter59Url, '59'),
        _chapter(_buddyChapterUrl, '60'),
      ]);
      expect(store.savedChapterList(_mangaId)!.map((c) => c.number).toList(),
          ['59', '60']);
    });

    test('saving an empty list does not wipe the saved list', () async {
      final store = AppStore();
      await store.init();
      addTearDown(store.dispose);
      await clearSavedLists();
      await store.saveChapterList(_mangaId, [_chapter('u1', '58')]);
      await store.saveChapterList(_mangaId, []);
      expect(store.savedChapterList(_mangaId)!.map((c) => c.number).toList(),
          ['58']);
    });

    test('corrupt stored JSON returns null, never throws', () async {
      final store = AppStore();
      await store.init();
      addTearDown(store.dispose);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('xcomix_saved_chapter_lists', 'not-json{');
      expect(store.savedChapterList(_mangaId), isNull);
      await prefs.setString('xcomix_saved_chapter_lists', '[]');
      expect(store.savedChapterList(_mangaId), isNull);
      await clearSavedLists();
    });

    test('keeps only the 50 most recently saved titles', () async {
      final store = AppStore();
      await store.init();
      addTearDown(store.dispose);
      await clearSavedLists();
      for (var i = 0; i < 51; i++) {
        await store.saveChapterList('buddy--title-$i', [_chapter('u$i', '1')]);
      }
      expect(store.savedChapterList('buddy--title-0'), isNull,
          reason: 'the oldest title is dropped past the cap');
      expect(store.savedChapterList('buddy--title-1'), isNotNull);
      expect(store.savedChapterList('buddy--title-50'), isNotNull);
      await clearSavedLists();
    });
  });

  group('detail screen: saved chapters on failed load (v1.7.1)', () {
    testWidgets('live load succeeds -> chapter list is saved',
        (tester) async {
      final store = await readyStore(throwOnDetail: false);
      await clearSavedLists();
      await pumpDetail(tester, store);

      expect(find.text('2 chapters'), findsOneWidget);
      final saved = store.savedChapterList(_mangaId);
      expect(saved, isNotNull);
      expect(saved!.map((c) => c.number).toList(), ['59', '60']);
      // Explicit dispose at the end of the body (not addTearDown):
      // the store's view-events flush timer must be cancelled before
      // the framework's teardown invariant check, or the test fails
      // with "A Timer is still pending".
      store.dispose();
    });

    testWidgets('failed load with a saved list shows the saved chapters',
        (tester) async {
      final store = await readyStore(throwOnDetail: true);
      await clearSavedLists();
      await store.saveChapterList(_mangaId, [
        _chapter(_buddyChapter59Url, '59', createdAt: '2026-11-01'),
        _chapter(_buddyChapterUrl, '60', createdAt: '2026-11-02'),
      ]);
      await pumpDetail(tester, store);

      // The saved copy is shown (banner + Retry), with the saved
      // chapters instead of "0 chapters".
      expect(
          find.text('Showing your saved copy — the live page couldn\'t be '
              'reached.'),
          findsOneWidget);
      expect(find.text('2 chapters'), findsOneWidget);
      // The list is honestly marked as the saved copy.
      expect(
          find.text('Saved chapter list — it may be out of date. Tap '
              'Retry to refresh it live.'),
          findsOneWidget);
      // The "isn't saved" state must NOT appear.
      expect(
          find.text('The chapter list isn\'t saved on this device — tap '
              'Retry to load it live.'),
          findsNothing);
      // The last-read chapter is in the saved list, so the Start /
      // Resume button covers it — no duplicate standalone Resume.
      expect(find.text('Resume Ch. 60'), findsOneWidget);
      expect(find.text('Resume reading'), findsNothing);
      // Chapter rows live in a lazily-built SliverList below the fold
      // of the test viewport: scroll them into view first (same as
      // test/v149_chapter_list_test.dart), then assert + tap.
      await tester.scrollUntilVisible(find.text('Chapter 60'), 500);
      await tester.pump();
      expect(find.text('60'), findsWidgets);
      expect(find.text('Chapter 60'), findsOneWidget);
      store.dispose();
    });

    testWidgets('tapping a saved chapter row opens the reader',
        (tester) async {
      final store = await readyStore(throwOnDetail: true);
      await clearSavedLists();
      await store.saveChapterList(_mangaId, [
        _chapter(_buddyChapter59Url, '59'),
        _chapter(_buddyChapterUrl, '60'),
      ]);
      await pumpDetail(tester, store);

      await tester.scrollUntilVisible(find.text('Chapter 60'), 500);
      await tester.pump();
      await tester.tap(find.text('Chapter 60'));
      await tester.pump(const Duration(seconds: 2));
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(seconds: 1));
      });
      await tester.pump(const Duration(seconds: 2));
      expect(find.byType(ReaderScreen), findsOneWidget);
      store.dispose();
    });

    testWidgets('fresh live load replaces the saved list',
        (tester) async {
      final store = await readyStore(
          throwOnDetail: false, canned: _cannedDetailSingle());
      await clearSavedLists();
      // A stale saved list (one chapter the live list no longer has).
      await store.saveChapterList(_mangaId, [_chapter('u-stale', '58')]);
      await pumpDetail(tester, store);

      expect(find.text('1 chapters'), findsOneWidget);
      final saved = store.savedChapterList(_mangaId);
      expect(saved!.map((c) => c.number).toList(), ['59']);
      store.dispose();
    });

    testWidgets('failed load with no saved list keeps the old behaviour',
        (tester) async {
      final store = await readyStore(throwOnDetail: true);
      await clearSavedLists();
      await pumpDetail(tester, store);

      expect(
          find.text('Showing your saved copy — the live page couldn\'t be '
              'reached.'),
          findsOneWidget);
      expect(find.text('0 chapters'), findsOneWidget);
      expect(
          find.text('The chapter list isn\'t saved on this device — tap '
              'Retry to load it live.'),
          findsOneWidget);
      expect(
          find.text('Saved chapter list — it may be out of date. Tap '
              'Retry to refresh it live.'),
          findsNothing);
      // No chapters in the list, so the standalone Resume button is
      // the only way back into the last-read chapter.
      expect(find.text('Resume reading'), findsOneWidget);
      store.dispose();
    });
  });
}
