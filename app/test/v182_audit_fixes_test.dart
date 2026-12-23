// v1.8.2 audit fixes: translation removal is covered by analyze +
// goldens; these tests pin the reader/downloads/read-state defects
// found in the full-app audit.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/downloads.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/new_chapter_checker.dart';
import 'package:xcomix/new_chapter_notifications.dart';
import 'package:xcomix/read_state.dart';
import 'package:xcomix/reader_page_loader.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/store.dart';

Chapter ch(String id, String number) =>
    Chapter(id: id, mangaId: 'm1', number: number, title: '');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null,
    );
  });
  group('ReaderPageLoader.reset (fallback)', () {
    test('fallback pages at previously-loaded indices load again',
        () async {
      final urls = ['a1', 'a2'];
      final fetched = <String>[];
      final loader = ReaderPageLoader(
        urls: urls,
        isLocal: (_) => false,
        fetch: (url) async {
          fetched.add(url);
          return Uint8List.fromList([1, 2, 3]);
        },
        backoffs: const [Duration.zero],
      );
      await loader.start();
      expect(loader.loadedCount, 2);
      // Silent fallback: list replaced in place, loader reset.
      urls[0] = 'b1';
      urls[1] = 'b2';
      loader.reset();
      loader.markUrlsComplete();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(fetched, containsAll(['b1', 'b2']));
      expect(loader.loadedCount, 2);
      loader.stop();
    });
  });

  group('isCompleteImageBytes', () {
    test('truncated JPEG (header only) is incomplete', () {
      final truncated = [0xFF, 0xD8, 0xFF, 0xE0, ...List.filled(100, 0)];
      expect(isDecodableImageHeader(truncated), isTrue);
      expect(isCompleteImageBytes(truncated), isFalse);
      final complete = [...truncated, 0xFF, 0xD9];
      expect(isCompleteImageBytes(complete), isTrue);
    });
    test('HTML error page is not an image', () {
      final html = '<html><body>error</body></html>'.codeUnits;
      expect(isCompleteImageBytes(html), isFalse);
    });
  });

  group('normalizeChapterNumber', () {
    test('trailing zeros collapse', () {
      expect(normalizeChapterNumber('30.50'), '30.5');
      expect(normalizeChapterNumber('30.0'), '30');
      expect(normalizeChapterNumber('007'), '7');
    });
  });

  group('resolveReadChapterIds duplicate numbers', () {
    test('one history row does not dim duplicate-number chapters', () {
      final chapters = [ch('a/chapter-1', '1'), ch('b/chapter-1', '1')];
      final read = resolveReadChapterIds(
        chapters: chapters,
        marks: const ReadMarks(),
        historyChapterIds: {'x/chapter-1'},
      );
      expect(read, isEmpty);
    });
    test('unique number still matches by number', () {
      final chapters = [ch('a/chapter-1', '1'), ch('a/chapter-2', '2')];
      final read = resolveReadChapterIds(
        chapters: chapters,
        marks: const ReadMarks(),
        historyChapterIds: {'x/chapter-2'},
      );
      expect(read, {'a/chapter-2'});
    });
    test('id mark wins over number mark', () {
      const marks = ReadMarks(
        readIds: {'a/chapter-1'},
        unreadNumbers: {'1'},
      );
      expect(marks.explicitFor(ch('a/chapter-1', '1')), isTrue);
      expect(marks.explicitFor(ch('b/chapter-1', '1')), isFalse);
    });
  });

  group('store positions + page lists', () {
    late AppStore store;
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      store = AppStore();
      await store.init();
    });

    test('position is mode-tagged', () async {
      await store.savePosition('ch1', 120, mode: 'webtoon');
      expect(store.getPosition('ch1', mode: 'webtoon'), 120);
      expect(store.getPosition('ch1', mode: 'paged'), isNull);
      await store.savePosition('ch1', 5, mode: 'paged');
      expect(store.getPosition('ch1', mode: 'paged'), 5);
      expect(store.getPosition('ch1', mode: 'webtoon'), isNull);
    });

    test('savePageList replace drops stale pages', () async {
      await store.savePageList('ch1', ['u1', 'u2', 'u3', 'u4']);
      await store.savePageList('ch1', ['v1', 'v2'], replace: true);
      expect(store.savedPageList('ch1'), ['v1', 'v2']);
      // Merge mode still fills holes without dropping.
      await store.savePageList('ch1', ['', '', 'v3']);
      expect(store.savedPageList('ch1'), ['v1', 'v2', 'v3']);
    });
  });

  group('rest-of-app audit fixes', () {
    test('adult flag: 1 counts, missing flag derives from source', () {
      expect(adultFlagFromJson(1, 'katana--x'), isTrue);
      expect(adultFlagFromJson(null, 'buddy--x'), isTrue);
      expect(adultFlagFromJson(null, 'katana--x'), isFalse);
      expect(adultFlagFromJson(false, 'buddy--x'), isFalse);
      final m = Manga.fromJson({'id': 'nhentai-to--123', 'title': 'T'});
      expect(m.isAdult, isTrue);
    });

    test('guest bookmark toggle removes by id despite field drift',
        () async {
      SharedPreferences.setMockInitialValues({});
      final store = AppStore();
      await store.init();
      final a = Manga(
          id: 'katana--x',
          slug: 'x',
          title: 'X',
          coverUrl: 'c1',
          status: '',
          type: '',
          isAdult: false,
          views: 10);
      final b = Manga(
          id: 'katana--x',
          slug: 'x',
          title: 'X',
          coverUrl: 'c2',
          status: '',
          type: '',
          isAdult: false,
          views: 999);
      await store.toggleGuestBookmark(a);
      expect(store.isGuestBookmarked('katana--x'), isTrue);
      await store.toggleGuestBookmark(b);
      expect(store.isGuestBookmarked('katana--x'), isFalse);
      expect(store.guestBookmarks, isEmpty);
    });

    test('checker: throwing notifier does not abort the run', () async {
      final saved = <String, String>{};
      final store = _FakeLastKnown(saved);
      Manga m(String id) => Manga(
          id: id,
          slug: id,
          title: id,
          coverUrl: '',
          status: '',
          type: '',
          isAdult: false);
      saved['a'] = '1';
      saved['b'] = '1';
      final result = await NewChapterChecker().check(
        titles: [m('a'), m('b')],
        fetchChapters: (manga) async =>
            [Chapter(id: '${manga.id}-2', mangaId: manga.id, number: '2', title: '')],
        lastKnown: store,
        onNewChapter: (manga, chapter) async {
          if (manga.id == 'a') throw StateError('plugin dead');
        },
      );
      expect(result.checked, 2);
      expect(result.notified.length, 1);
      expect(saved['a'], '2'); // baseline saved despite throw
      expect(saved['b'], '2');
    });

    test('rotateForRun cycles past the 20-title cap', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final titles = [
        for (var i = 0; i < 25; i++)
          Manga(
              id: 'm$i',
              slug: 'm$i',
              title: 'M$i',
              coverUrl: '',
              status: '',
              type: '',
              isAdult: false),
      ];
      final first =
          await NewChapterNotifications.rotateForRun(prefs, titles);
      expect(first.first.id, 'm0');
      final second =
          await NewChapterNotifications.rotateForRun(prefs, titles);
      expect(second.first.id, 'm20');
    });
  });
}

class _FakeLastKnown implements LastKnownChapterStore {
  _FakeLastKnown(this.saved);
  final Map<String, String> saved;
  @override
  String? lastKnownNumber(String mangaId) => saved[mangaId];
  @override
  String? lastKnownId(String mangaId) =>
      saved[mangaId] == null ? null : '$mangaId-${saved[mangaId]}';
  @override
  Future<void> saveLastKnown(Manga manga, Chapter chapter) async {
    saved[manga.id] = chapter.number;
  }
}
