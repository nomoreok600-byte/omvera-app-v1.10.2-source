// v1.7.5 — notification + chapter-update system fixes.
//
// The user reported the new-chapter notification system as not
// working (2026-12-03 ~04:33). The audit found three breaks:
//
// N1 — Watched titles from the server library carry no sourceUrl
// (the library table has no source_url column — the server never
// stores one, so the app can never get one back). CatalogService
// .detail() therefore fell to title search for EVERY watched title:
// up to 8 fetches, and an exact-title match that never hits for
// alternative titles — so the background check silently failed
// every title and no notification was ever created. Fix:
// CatalogService.detailUrlForManga rebuilds the detail URL from
// source + slug (one direct fetch); title search stays the fallback.
// N2 — The toggle defaults ON and the work is scheduled at startup,
// but the Android 13+ runtime permission was never requested (the
// only ask was flipping the toggle in Settings), so the OS silently
// dropped every notification. Fix: one-time ask after the first
// frame (requestPermissionIfNeeded).
// N3 — runCheckNow returned only the notified count, so Settings
// told the user "No new chapters" when every title had failed to
// fetch. Fix: it returns the full check result and Settings reports
// honestly.
//
// Detection itself (new chapter -> notify; no new chapter ->
// silent; first run -> baseline, no flood) is covered by the v149
// new-chapter tests and is unchanged.
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/new_chapter_notifications.dart';
import 'package:xcomix/sources/common.dart';

/// Fake Manganato source (v174 pattern): detail() records the URL it
/// was called with (proving the fetch went direct) and search() FAILS
/// the test if called — the rebuild must keep the fetch off the
/// title-search path unless the direct fetch itself fails.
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

MangaDetail _cannedDetail() {
  final manga = makeManga(
    source: 'manganato',
    sourceUrl:
        'https://www.manganato.gg/manga/picking-up-a-grimoire-and-becoming-a-wizard',
    title: 'Picking up a Grimoire and Becoming a Wizard',
    coverUrl: 'https://example.invalid/cover.jpg',
  );
  return MangaDetail(
    manga: manga,
    genres: const [],
    chapters: [
      Chapter(
          id: 'https://www.manganato.gg/manga/x/chapter-114',
          mangaId: manga.id,
          number: '114',
          title: ''),
      Chapter(
          id: 'https://www.manganato.gg/manga/x/chapter-115',
          mangaId: manga.id,
          number: '115',
          title: ''),
    ],
    author: '',
    synopsis: '',
    ratingCount: 0,
  );
}

/// A Manga exactly as the server library returns it: id (= manga_key),
/// slug, title — NO source, NO sourceUrl.
Manga _libraryRowManga({
  required String id,
  required String slug,
  required String title,
  bool adult = false,
}) =>
    Manga(
      id: id,
      slug: slug,
      title: title,
      coverUrl: '',
      status: '',
      type: '',
      isAdult: adult,
      source: '',
      sourceUrl: '',
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    // runCheckNow initialises the notifications plugin, whose
    // platform instance is a late static with nothing registered on
    // the test host — register the Android implementation (v152
    // pattern) so initialize() runs the real plugin path instead of
    // throwing LateInitializationError. The channel mock answers
    // every call with null.
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('dexterous.com/flutter/local_notifications'),
      (call) async {
        // initialize() casts its channel answer to bool.
        if (call.method == 'initialize') return true;
        return null;
      },
    );
  });

  group('N1 — detailUrlForManga', () {
    test('katana: rebuilds from the id alone (slug with numeric id)',
        () {
      expect(
        CatalogService.detailUrlForManga(_libraryRowManga(
          id: 'katana--academys-genius-swordmaster.27048',
          slug: '',
          title: 'Academy Genius Swordmaster',
        )),
        'https://mangakatana.com/manga/academys-genius-swordmaster.27048',
      );
    });

    test('katana: rebuilds from the slug when the id has no suffix', () {
      expect(
        CatalogService.detailUrlForManga(_libraryRowManga(
          id: 'katana--one-piece',
          slug: 'one-piece.49',
          title: 'One Piece',
        )),
        'https://mangakatana.com/manga/one-piece.49',
      );
    });

    test('manganato: rebuilds /manga/<slug>', () {
      expect(
        CatalogService.detailUrlForManga(_libraryRowManga(
          id: 'manganato--a-returner-s-magic-should-be-special',
          slug: 'a-returner-s-magic-should-be-special',
          title: 'A Returner',
        )),
        'https://www.manganato.gg/manga/a-returner-s-magic-should-be-special',
      );
    });

    test('manhuahot / mangatown: rebuild with trailing slash', () {
      expect(
        CatalogService.detailUrlForManga(_libraryRowManga(
          id: 'manhuahot--some-title',
          slug: 'some-title',
          title: 'Some Title',
        )),
        'https://manhuahot.com/manga/some-title/',
      );
      expect(
        CatalogService.detailUrlForManga(_libraryRowManga(
          id: 'mangatown--absolute_sword_sense',
          slug: 'absolute_sword_sense',
          title: 'Absolute Sword Sense',
        )),
        'https://www.mangatown.com/manga/absolute_sword_sense/',
      );
    });

    test('adult sources delegate to the gallery rebuild', () {
      expect(
        CatalogService.detailUrlForManga(_libraryRowManga(
          id: 'nhentai-to--g-692654',
          slug: 'g-692654',
          title: 'Gallery',
          adult: true,
        )),
        'https://nhentai.to/g/692654/',
      );
      expect(
        CatalogService.detailUrlForManga(_libraryRowManga(
          id: 'hentaifox--g-176230',
          slug: 'g-176230',
          title: 'Gallery',
          adult: true,
        )),
        'https://hentaifox.com/gallery/176230/',
      );
    });

    test('returns null for unknown sources and unusable ids', () {
      expect(
        CatalogService.detailUrlForManga(_libraryRowManga(
          id: 'unknown--something',
          slug: 'something',
          title: 'Something',
        )),
        isNull,
      );
      expect(
        CatalogService.detailUrlForManga(_libraryRowManga(
          id: '12345',
          slug: '',
          title: 'No Key',
        )),
        isNull,
      );
      expect(
        CatalogService.detailUrlForManga(_libraryRowManga(
          id: '',
          slug: '',
          title: 'Empty',
        )),
        isNull,
      );
    });
  });

  group('N1 — library-row detail goes direct, never by search', () {
    test('alternative-title row resolves by rebuilt URL', () async {
      // The Grimoire case (v1.7.4): the stored title is an
      // ALTERNATIVE title, so title search could never match it —
      // the old path threw "Title not found" for every check.
      final fake = _FakeManganatoSource(
          throwOnDetail: false, canned: _cannedDetail());
      final catalog = CatalogService(
        safeSources: [fake],
        adultSources: [],
      );
      final detail = await catalog.detail(_libraryRowManga(
        id: 'manganato--picking-up-a-grimoire-and-becoming-a-wizard',
        slug: 'picking-up-a-grimoire-and-becoming-a-wizard',
        title: 'Pick up a Grimoire, Become a Mage',
      ));
      expect(
        fake.lastDetailUrl,
        'https://www.manganato.gg/manga/picking-up-a-grimoire-and-becoming-a-wizard',
      );
      expect(fake.searchCalls, 0,
          reason: 'the direct fetch must not fall back to search');
      expect(detail.chapters.map((c) => c.number), ['114', '115']);
    });

    test('a failed direct fetch still falls back to search', () async {
      final fake =
          _FakeManganatoSource(throwOnDetail: true, canned: null);
      final catalog = CatalogService(
        safeSources: [fake],
        adultSources: [],
      );
      // All sources failing makes search() throw
      // CatalogUnavailableException (not the fake's StateError — the
      // guarded search swallows per-source errors).
      await expectLater(
        catalog.detail(_libraryRowManga(
          id: 'manganato--some-title',
          slug: 'some-title',
          title: 'Some Title',
        )),
        throwsA(isA<CatalogUnavailableException>()),
      );
      expect(fake.searchCalls, 2,
          reason:
              'search is the fallback (initial call + the one immediate retry), and only the fallback');
    });
  });

  group('N2 — requestPermissionIfNeeded', () {
    test('asks once when enabled and never asked', () async {
      SharedPreferences.setMockInitialValues(
          {NewChapterNotifications.kEnabled: true});
      var calls = 0;
      final service = NewChapterNotifications(
        permissionRequester: () async {
          calls++;
          return true;
        },
      );
      await service.requestPermissionIfNeeded();
      expect(calls, 1);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(NewChapterNotifications.kPermissionAsked),
          isTrue);
      // Second launch: never asks again.
      await service.requestPermissionIfNeeded();
      expect(calls, 1);
    });

    test('never asks when the toggle is off', () async {
      SharedPreferences.setMockInitialValues(
          {NewChapterNotifications.kEnabled: false});
      var calls = 0;
      final service = NewChapterNotifications(
        permissionRequester: () async {
          calls++;
          return true;
        },
      );
      await service.requestPermissionIfNeeded();
      expect(calls, 0);
    });

    test('never asks when already asked', () async {
      SharedPreferences.setMockInitialValues({
        NewChapterNotifications.kEnabled: true,
        NewChapterNotifications.kPermissionAsked: true,
      });
      var calls = 0;
      final service = NewChapterNotifications(
        permissionRequester: () async {
          calls++;
          return true;
        },
      );
      await service.requestPermissionIfNeeded();
      expect(calls, 0);
    });

    test('a denial is recorded: asked once, never again', () async {
      SharedPreferences.setMockInitialValues(
          {NewChapterNotifications.kEnabled: true});
      var calls = 0;
      final service = NewChapterNotifications(
        permissionRequester: () async {
          calls++;
          return false;
        },
      );
      await service.requestPermissionIfNeeded();
      expect(calls, 1);
      await service.requestPermissionIfNeeded();
      expect(calls, 1);
    });
  });

  group('N3 — runCheckNow returns the full result', () {
    test('no watched titles: checked 0, notified 0, failed 0', () async {
      SharedPreferences.setMockInitialValues({});
      final notified = <String>[];
      final service = NewChapterNotifications(
        notifier: _RecordingNotifier(notified),
      );
      final result = await service.runCheckNow([]);
      expect(result.checked, 0);
      expect(result.failed, 0);
      expect(result.notified, isEmpty);
      expect(result.baselined, 0);
      expect(notified, isEmpty);
    });
  });
}

class _RecordingNotifier implements ChapterNotifier {
  _RecordingNotifier(this.seen);

  final List<String> seen;

  @override
  Future<void> showNewChapter(Manga manga, Chapter chapter) async {
    seen.add('${manga.id}:${chapter.number}');
  }
}
