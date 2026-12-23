// v1.7.7: read-state dimming data, mark read/unread, selection,
// downloads aggregation, offline series info, queue persistence,
// integrity, auto-download + storage decisions.
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/download_settings.dart';
import 'package:xcomix/downloads.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/read_state.dart';
import 'package:xcomix/store.dart';

Chapter ch(String id, String number) =>
    Chapter(id: id, mangaId: 'm1', number: number, title: 'Chapter $number');

Manga manga({bool adult = false}) => Manga(
      id: 'm1',
      slug: 'series-one',
      title: 'Series One',
      coverUrl: 'https://example.com/cover.jpg',
      status: 'Ongoing',
      type: 'Manhwa',
      isAdult: adult,
      source: 'internal',
      sourceUrl: 'https://example.com/series-one',
    );

DownloadedChapter dc(String chapterId, String number,
        {bool adult = false, int bytes = 1000, DateTime? at}) =>
    DownloadedChapter(
      chapterId: chapterId,
      mangaId: 'm1',
      mangaSlug: 'series-one',
      mangaTitle: 'Series One',
      coverUrl: '',
      chapterNumber: number,
      chapterTitle: 'Chapter $number',
      pageCount: 10,
      bytes: bytes,
      downloadedAt: at ?? DateTime(2026, 12, 1),
      isAdult: adult,
    );

ActiveDownload ad(String chapterId, String number, DownloadState state,
        {bool adult = false, double progress = 0.5}) =>
    ActiveDownload(
      chapterId: chapterId,
      mangaId: 'm1',
      mangaTitle: 'Series One',
      mangaSlug: 'series-one',
      coverUrl: '',
      chapterNumber: number,
      chapterTitle: 'Chapter $number',
      progress: progress,
      paused: state == DownloadState.paused,
      isAdult: adult,
      state: state,
      downloadedPages: 5,
      totalPages: 10,
      bytes: 500,
    );

void main() {
  group('read-state resolution (dimming data)', () {
    final chapters = [ch('c1', '1'), ch('c2', '2'), ch('c3', '3')];

    test('history + last-read mark chapters read', () {
      final read = resolveReadChapterIds(
        chapters: chapters,
        marks: const ReadMarks(),
        historyChapterIds: {'c1'},
        lastReadChapterId: 'c2',
      );
      expect(read, {'c1', 'c2'});
    });

    test('explicit unread overrides history', () {
      final marks = const ReadMarks().mark(chapters[0], false);
      final read = resolveReadChapterIds(
        chapters: chapters,
        marks: marks,
        historyChapterIds: {'c1', 'c2'},
      );
      expect(read, {'c2'});
    });

    test('explicit read marks without history', () {
      final marks = const ReadMarks().mark(chapters[2], true);
      final read = resolveReadChapterIds(
        chapters: chapters,
        marks: marks,
        historyChapterIds: const {},
      );
      expect(read, {'c3'});
    });

    test('marks survive chapter-id change via number', () {
      final marks = const ReadMarks().mark(ch('old-id', '2'), true);
      final read = resolveReadChapterIds(
        chapters: chapters,
        marks: marks,
        historyChapterIds: const {},
      );
      expect(read, {'c2'});
    });

    test('marks JSON round-trip', () {
      final marks = const ReadMarks()
          .mark(ch('c1', '1'), true)
          .mark(ch('c2', '2'), false);
      final restored = ReadMarks.fromJson(
          jsonDecode(jsonEncode(marks.toJson())) as Map<String, dynamic>);
      expect(restored.explicitFor(ch('c1', '1')), isTrue);
      expect(restored.explicitFor(ch('c2', '2')), isFalse);
      expect(restored.explicitFor(ch('c3', '3')), isNull);
    });
  });

  group('mark read/unread persistence (store)', () {
    setUp(() {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues({});
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
        (call) async => null,
      );
    });

    test('marks persist and resolve; unread does not delete history', () async {
      final store = AppStore();
      await store.init();
      final m = manga();
      final chapters = [ch('c1', '1'), ch('c2', '2')];
      await store.setChapterRead(m, chapters[0], true, syncHistory: false);
      expect(store.readChapterIdsFor(m, chapters), {'c1'});
      await store.setChapterRead(m, chapters[0], false, syncHistory: false);
      expect(store.readChapterIdsFor(m, chapters), isEmpty);
      // Bulk mark all + clear.
      await store.setChaptersRead(m, chapters, true);
      expect(store.readChapterIdsFor(m, chapters), {'c1', 'c2'});
      await store.setChaptersRead(m, chapters, false);
      expect(store.readChapterIdsFor(m, chapters), isEmpty);
      // Persisted in prefs under the v1 key.
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('xcomix_read_chapter_marks_v1'), isNotNull);
    });
  });

  group('chapter selection', () {
    test('all / none / partial / retain / order', () {
      final chapters = [ch('c1', '1'), ch('c2', '2'), ch('c3', '3')];
      var sel = const ChapterSelection();
      sel = sel.selectAll([chapters[2], chapters[0]]);
      expect(sel.count, 2);
      expect(sel.inOrder(chapters).map((c) => c.id), ['c1', 'c3']);
      sel = sel.toggle('c1');
      expect(sel.contains('c1'), isFalse);
      sel = sel.toggle('c2');
      sel = sel.retainSelectable({'c2'});
      expect(sel.selected, {'c2'});
      sel = sel.clear();
      expect(sel.isEmpty, isTrue);
    });
  });

  group('downloads aggregation', () {
    test('counts, bytes incl partials, headline priority', () {
      final summaries = DownloadManager.aggregateSeries(
        chapters: [dc('c1', '1'), dc('c2', '2', bytes: 2000)],
        active: [
          ad('c3', '3', DownloadState.queued),
          ad('c4', '4', DownloadState.downloading),
        ],
      );
      expect(summaries, hasLength(1));
      final s = summaries.single;
      expect(s.downloadedCount, 2);
      expect(s.queuedCount, 1);
      expect(s.downloadingCount, 1);
      expect(s.totalBytes, 1000 + 2000 + 500 + 500);
      expect(s.headlineActive?.chapterId, 'c4');
    });

    test('series with only active chapters still listed', () {
      final summaries = DownloadManager.aggregateSeries(
        chapters: const [],
        active: [ad('c1', '1', DownloadState.failed)],
      );
      expect(summaries.single.downloadedCount, 0);
      expect(summaries.single.failedCount, 1);
    });

    test('mode partition data: adult flag carried', () {
      final summaries = DownloadManager.aggregateSeries(
        chapters: [dc('c1', '1', adult: true)],
        active: const [],
      );
      expect(summaries.single.isAdult, isTrue);
    });
  });

  group('offline series info', () {
    test('JSON round-trip keeps metadata + chapter list', () {
      final detail = MangaDetail(
        manga: manga(),
        genres: [
          Genre(
              id: 'g1',
              name: 'Action',
              slug: 'action',
              partition: 'safe',
              isAdult: false)
        ],
        chapters: [ch('c1', '1'), ch('c2', '2')],
        author: 'Author A',
        synopsis: 'A story.',
        ratingCount: 42,
      );
      final info = DownloadedSeriesInfo.fromDetail(detail);
      final restored = DownloadedSeriesInfo.fromJson(
          jsonDecode(jsonEncode(info.toJson())) as Map<String, dynamic>);
      final back = restored.toDetail();
      expect(back.manga.title, 'Series One');
      expect(back.author, 'Author A');
      expect(back.synopsis, 'A story.');
      expect(back.genres.single.name, 'Action');
      expect(back.chapters.map((c) => c.id), ['c1', 'c2']);
    });
  });

  group('queue persistence round-trip', () {
    test('encode/decode queue entry', () {
      final entry = DownloadManager.encodeQueueEntry(manga(), ch('c9', '9'));
      final decoded = DownloadManager.decodeQueueEntry(
          jsonDecode(jsonEncode(entry)) as Map<String, dynamic>);
      expect(decoded, isNotNull);
      expect(decoded!.manga.id, 'm1');
      expect(decoded.chapter.id, 'c9');
      expect(decoded.chapter.number, '9');
      expect(DownloadManager.decodeQueueEntry({'bad': true}), isNull);
    });
  });

  group('integrity header check', () {
    test('accepts real image signatures, rejects junk', () {
      expect(
          isDecodableImageHeader(
              [0xFF, 0xD8, 0xFF, 0xE0, 0, 0, 0, 0, 0, 0, 0, 0]),
          isTrue);
      expect(
          isDecodableImageHeader(
              [0x89, 0x50, 0x4E, 0x47, 0, 0, 0, 0, 0, 0, 0, 0]),
          isTrue);
      expect(isDecodableImageHeader('<!DOCTYPE html>'.codeUnits), isFalse);
      expect(isDecodableImageHeader([1, 2, 3]), isFalse);
      expect(isDecodableImageHeader(List.filled(20, 0)), isFalse);
    });
  });

  group('auto-download + wifi + storage decisions', () {
    test('opt-in required, mode partition, wifi rule', () {
      expect(
          DownloadSettings.shouldAutoDownload(
              global: false,
              perSeries: false,
              seriesIsAdult: false,
              adultMode: false,
              wifiOnly: false,
              onWifi: true),
          isFalse);
      expect(
          DownloadSettings.shouldAutoDownload(
              global: false,
              perSeries: true,
              seriesIsAdult: false,
              adultMode: false,
              wifiOnly: false,
              onWifi: false),
          isTrue);
      expect(
          DownloadSettings.shouldAutoDownload(
              global: true,
              perSeries: false,
              seriesIsAdult: true,
              adultMode: false,
              wifiOnly: false,
              onWifi: true),
          isFalse);
      expect(
          DownloadSettings.shouldAutoDownload(
              global: true,
              perSeries: false,
              seriesIsAdult: false,
              adultMode: false,
              wifiOnly: true,
              onWifi: false),
          isFalse);
      expect(
          DownloadSettings.shouldAutoDownload(
              global: true,
              perSeries: false,
              seriesIsAdult: false,
              adultMode: false,
              wifiOnly: true,
              onWifi: true),
          isTrue);
    });

    test('storage warning threshold', () {
      expect(
          DownloadSettings.storageWarning(totalBytes: 10, limitMb: 0), isFalse);
      expect(
          DownloadSettings.storageWarning(
              totalBytes: 600 * 1024 * 1024, limitMb: 500),
          isTrue);
      expect(
          DownloadSettings.storageWarning(
              totalBytes: 100 * 1024 * 1024, limitMb: 500),
          isFalse);
    });
  });
}
