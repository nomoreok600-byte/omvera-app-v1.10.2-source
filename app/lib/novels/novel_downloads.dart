// Novel text downloads (v1.9.0): offline chapters as paragraph
// JSON on disk. Deliberately separate from the manga image
// DownloadManager — text payloads, queue and validation differ.
// Index: <appDocs>/novel_downloads/index.json
// Chapter: <appDocs>/novel_downloads/<sha256(chapterId)>.json
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../models.dart';

class NovelDownloadedChapter {
  final String chapterId;
  final String mangaId;
  final String number;
  final String title;
  final int bytes;
  final DateTime at;
  const NovelDownloadedChapter({
    required this.chapterId,
    required this.mangaId,
    required this.number,
    required this.title,
    required this.bytes,
    required this.at,
  });
}

class NovelDownloadSeries {
  final Manga manga;
  final List<NovelDownloadedChapter> chapters;
  const NovelDownloadSeries({required this.manga, required this.chapters});
  int get bytes => chapters.fold(0, (s, c) => s + c.bytes);
}

class NovelDownloads extends ChangeNotifier {
  NovelDownloads._();
  static final NovelDownloads instance = NovelDownloads._();

  Directory? _dir;
  bool _ready = false;
  final Map<String, NovelDownloadedChapter> _chapters = {};
  final Map<String, Manga> _series = {};
  final Set<String> _active = {};
  int _queueTotal = 0;
  int _queueDone = 0;

  bool get ready => _ready;

  /// Test-only: drop cached dir/index so a fresh temp docs dir works.
  @visibleForTesting
  void resetForTest() {
    _dir = null;
    _ready = false;
    _chapters.clear();
    _series.clear();
    _active.clear();
    _queueTotal = 0;
    _queueDone = 0;
  }
  int get activeCount => _active.length;
  double? get queueProgress =>
      _queueTotal == 0 ? null : _queueDone / _queueTotal;
  int get totalBytes => _chapters.values.fold(0, (s, c) => s + c.bytes);
  int get chapterCount => _chapters.length;

  bool isDownloaded(String chapterId) => _chapters.containsKey(chapterId);
  bool isActive(String chapterId) => _active.contains(chapterId);

  Future<Directory> _root() async {
    if (_dir != null) return _dir!;
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory('${docs.path}/novel_downloads');
    await dir.create(recursive: true);
    _dir = dir;
    return dir;
  }

  String _fileName(String chapterId) =>
      '${sha256.convert(utf8.encode(chapterId))}.json';

  Future<void> init() async {
    if (_ready) return;
    try {
      final dir = await _root();
      final index = File('${dir.path}/index.json');
      if (await index.exists()) {
        final raw = jsonDecode(await index.readAsString());
        if (raw is Map) {
          for (final e in (raw['series'] as Map? ?? {}).entries) {
            try {
              _series['${e.key}'] =
                  Manga.fromJson((e.value as Map).cast<String, dynamic>());
            } catch (e) { debugPrint('ignored error: $e'); }
          }
          for (final e in (raw['chapters'] as Map? ?? {}).entries) {
            final v = (e.value as Map).cast<String, dynamic>();
            final file = File('${dir.path}/${_fileName('${e.key}')}');
            if (!await file.exists()) continue;
            _chapters['${e.key}'] = NovelDownloadedChapter(
              chapterId: '${e.key}',
              mangaId: '${v['mangaId'] ?? ''}',
              number: '${v['number'] ?? ''}',
              title: '${v['title'] ?? ''}',
              bytes: int.tryParse('${v['bytes'] ?? 0}') ?? 0,
              at: DateTime.tryParse('${v['at'] ?? ''}') ?? DateTime.now(),
            );
          }
        }
      }
    } catch (e) { debugPrint('ignored error: $e'); }
    _ready = true;
    notifyListeners();
  }

  Future<void> _saveIndex() async {
    try {
      final dir = await _root();
      await File('${dir.path}/index.json').writeAsString(jsonEncode({
        'series': {
          for (final e in _series.entries) e.key: e.value.toJson(),
        },
        'chapters': {
          for (final c in _chapters.values)
            c.chapterId: {
              'mangaId': c.mangaId,
              'number': c.number,
              'title': c.title,
              'bytes': c.bytes,
              'at': c.at.toIso8601String(),
            },
        },
      }));
    } catch (e) { debugPrint('ignored error: $e'); }
  }

  Future<List<String>?> paragraphsFor(String chapterId) async {
    await init();
    if (!_chapters.containsKey(chapterId)) return null;
    try {
      final dir = await _root();
      final raw =
          jsonDecode(await File('${dir.path}/${_fileName(chapterId)}')
              .readAsString());
      if (raw is List) return raw.map((e) => '$e').toList();
    } catch (e) { debugPrint('ignored error: $e'); }
    return null;
  }

  /// Queue [chapters] for offline reading. [fetch] resolves clean
  /// paragraphs (catalog.chapterText). Sequential, silent per-chapter
  /// failures counted in the return value.
  Future<({int done, int failed})> downloadChapters(
    Manga manga,
    List<Chapter> chapters, {
    required Future<List<String>> Function(Chapter chapter) fetch,
  }) async {
    await init();
    final todo = chapters
        .where((c) => !_chapters.containsKey(c.id) && !_active.contains(c.id))
        .toList();
    if (todo.isEmpty) return (done: 0, failed: 0);
    _series[manga.id] = manga;
    _queueTotal += todo.length;
    var done = 0;
    var failed = 0;
    for (final chapter in todo) {
      _active.add(chapter.id);
      notifyListeners();
      try {
        final paras = await fetch(chapter);
        if (paras.isEmpty) throw StateError('empty chapter');
        final dir = await _root();
        final encoded = jsonEncode(paras);
        await File('${dir.path}/${_fileName(chapter.id)}')
            .writeAsString(encoded);
        _chapters[chapter.id] = NovelDownloadedChapter(
          chapterId: chapter.id,
          mangaId: manga.id,
          number: chapter.number,
          title: chapter.title,
          bytes: utf8.encode(encoded).length,
          at: DateTime.now(),
        );
        done++;
        await _saveIndex();
      } catch (_) {
        failed++;
      } finally {
        _active.remove(chapter.id);
        _queueDone++;
        notifyListeners();
      }
    }
    if (_active.isEmpty) {
      _queueTotal = 0;
      _queueDone = 0;
    }
    notifyListeners();
    return (done: done, failed: failed);
  }

  List<NovelDownloadSeries> seriesSummaries() {
    final byManga = <String, List<NovelDownloadedChapter>>{};
    for (final c in _chapters.values) {
      byManga.putIfAbsent(c.mangaId, () => []).add(c);
    }
    final out = <NovelDownloadSeries>[];
    for (final e in byManga.entries) {
      final manga = _series[e.key];
      if (manga == null) continue;
      final chapters = [...e.value]
        ..sort((a, b) => (double.tryParse(a.number) ?? 0)
            .compareTo(double.tryParse(b.number) ?? 0));
      out.add(NovelDownloadSeries(manga: manga, chapters: chapters));
    }
    out.sort((a, b) => a.manga.title.compareTo(b.manga.title));
    return out;
  }

  /// Offline detail: downloaded chapters only, for reading without
  /// a connection when the live detail cannot load.
  MangaDetail? offlineDetailFor(String mangaId) {
    final manga = _series[mangaId];
    if (manga == null) return null;
    final chapters = _chapters.values
        .where((c) => c.mangaId == mangaId)
        .map((c) => Chapter(
            id: c.chapterId,
            mangaId: mangaId,
            number: c.number,
            title: c.title))
        .toList()
      ..sort((a, b) => (double.tryParse(a.number) ?? 0)
          .compareTo(double.tryParse(b.number) ?? 0));
    if (chapters.isEmpty) return null;
    return MangaDetail(
      manga: manga,
      genres: [
        for (final g in manga.genres)
          Genre(
              id: '${manga.source}--$g',
              name: g,
              slug: g,
              partition: 'safe',
              isAdult: false),
      ],
      chapters: chapters,
      author: '',
      synopsis: '',
      ratingCount: 0,
    );
  }

  Future<void> deleteChapter(String chapterId) async {
    await init();
    _chapters.remove(chapterId);
    try {
      final dir = await _root();
      final f = File('${dir.path}/${_fileName(chapterId)}');
      if (await f.exists()) await f.delete();
    } catch (e) { debugPrint('ignored error: $e'); }
    await _saveIndex();
    notifyListeners();
  }

  Future<void> deleteSeries(String mangaId) async {
    await init();
    final ids = _chapters.values
        .where((c) => c.mangaId == mangaId)
        .map((c) => c.chapterId)
        .toList();
    for (final id in ids) {
      await deleteChapter(id);
    }
    _series.remove(mangaId);
    await _saveIndex();
    notifyListeners();
  }
}
