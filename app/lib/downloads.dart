// Downloads engine: offline chapters for XCOMIX v1.3.0.
//
// Storage layout (under the app documents directory):
//   downloads/
//     index.json                  // persisted index (completed + partial)
//     <manga-slug>/<chapter-dir>/page_001.jpg ... page_NNN.jpg
//
// <chapter-dir> is the SHA-256 hex of the chapter id: chapter ids are
// source chapter-page URLs, so they can never be used raw as a path
// segment. The mapping is deterministic, so no extra lookup is needed.
//
// Index format (JSON):
//   {
//     "version": 1,
//     "chapters": [ DownloadedChapter JSON, ... ],   // completed only
//     "partial":  [ _PartialDownload JSON, ... ]     // paused / failed
//   }
//
// Page bytes are fetched with ImageScraper.instance.fetchImage, which
// carries the same per-host Referer + browser UA the image scraper
// uses — no header logic is duplicated here.
//
// Concurrency comes from SharedPreferences key
// 'xcomix_download_quality': 'saver' = 1 concurrent chapter,
// anything else ('original', the default) = up to 3.
//
// Adult gate: a manga whose isAdult is true is refused with a
// StateError unless SharedPreferences 'xcomix_adult' == '1' — the
// same key AppStore uses for 18+ mode.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'catalog.dart';
import 'download_notifications.dart';
import 'download_settings.dart';
import 'fx.dart';
import 'image_scraper.dart';
import 'models.dart';

/// One completed download.
class DownloadedChapter {
  final String mangaId;
  final String mangaTitle;
  final String mangaSlug;
  final String coverUrl;
  final String chapterId;
  final String chapterNumber;
  final String chapterTitle;
  final int bytes;
  final DateTime downloadedAt;
  final int pageCount;

  /// Extra provenance (not part of the required field list): lets the
  /// reader rebuild the Manga for an offline open and fall back to the
  /// network if local files ever go missing, and keeps the adult gate
  /// correct after a restart.
  final bool isAdult;
  final String mangaSource;
  final String mangaSourceUrl;

  const DownloadedChapter({
    required this.mangaId,
    required this.mangaTitle,
    required this.mangaSlug,
    required this.coverUrl,
    required this.chapterId,
    required this.chapterNumber,
    required this.chapterTitle,
    required this.bytes,
    required this.downloadedAt,
    required this.pageCount,
    this.isAdult = false,
    this.mangaSource = '',
    this.mangaSourceUrl = '',
  });

  factory DownloadedChapter.fromJson(Map<String, dynamic> j) =>
      DownloadedChapter(
        mangaId: '${j['manga_id'] ?? ''}',
        mangaTitle: '${j['manga_title'] ?? 'Untitled'}',
        mangaSlug: '${j['manga_slug'] ?? ''}',
        coverUrl: '${j['cover_url'] ?? ''}',
        chapterId: '${j['chapter_id'] ?? ''}',
        chapterNumber: '${j['chapter_number'] ?? ''}',
        chapterTitle: '${j['chapter_title'] ?? ''}',
        bytes: int.tryParse('${j['bytes'] ?? 0}') ?? 0,
        downloadedAt: DateTime.tryParse('${j['downloaded_at'] ?? ''}') ??
            DateTime.fromMillisecondsSinceEpoch(0),
        pageCount: int.tryParse('${j['page_count'] ?? 0}') ?? 0,
        isAdult: j['is_adult'] == true,
        mangaSource: '${j['manga_source'] ?? ''}',
        mangaSourceUrl: '${j['manga_source_url'] ?? ''}',
      );

  Map<String, dynamic> toJson() => {
        'manga_id': mangaId,
        'manga_title': mangaTitle,
        'manga_slug': mangaSlug,
        'cover_url': coverUrl,
        'chapter_id': chapterId,
        'chapter_number': chapterNumber,
        'chapter_title': chapterTitle,
        'bytes': bytes,
        'downloaded_at': downloadedAt.toIso8601String(),
        'page_count': pageCount,
        'is_adult': isAdult,
        'manga_source': mangaSource,
        'manga_source_url': mangaSourceUrl,
      };
}

enum DownloadState { queued, downloading, paused, failed }

/// A chapter that is queued or actively downloading (extra, for the
/// Downloads screen's live progress rows).
class ActiveDownload {
  final String chapterId;
  final String mangaId;
  final String mangaTitle;
  final String mangaSlug;
  final String coverUrl;
  final String chapterNumber;
  final String chapterTitle;
  final double progress;
  final bool paused;
  final String? error;
  final DownloadState state;
  final int downloadedPages;
  final int totalPages;
  final int bytes;

  /// Measured download speed / ETA (v1.7.7); 0 / null when not yet
  /// measurable — never faked.
  final double speedBytesPerSec;
  final int? etaSeconds;

  /// Adult flag of the manga being downloaded, so the Downloads screen
  /// can filter by mode (v1.3.1 assembly, gap 4).
  final bool isAdult;

  const ActiveDownload({
    required this.chapterId,
    required this.mangaId,
    required this.mangaTitle,
    required this.mangaSlug,
    required this.coverUrl,
    required this.chapterNumber,
    required this.chapterTitle,
    required this.progress,
    required this.paused,
    this.error,
    this.isAdult = false,
    this.state = DownloadState.queued,
    this.downloadedPages = 0,
    this.totalPages = 0,
    this.bytes = 0,
    this.speedBytesPerSec = 0,
    this.etaSeconds,
  });
}

/// Persisted series information (v1.7.7): everything the detail page
/// needs to render fully offline for a downloaded series — metadata,
/// synopsis, genres and the full chapter list as last seen live.
/// Stored in the download index next to the chapter entries; the
/// cover image itself is saved as a file beside the chapters.
class DownloadedSeriesInfo {
  final Manga manga;
  final List<Genre> genres;
  final List<Chapter> chapters;
  final String author;
  final String synopsis;
  final double? ratingAvg;
  final int ratingCount;
  final List<String> altTitles;
  final List<String> artists;
  final String demographic;
  final String releaseYear;
  final DateTime savedAt;

  const DownloadedSeriesInfo({
    required this.manga,
    required this.genres,
    required this.chapters,
    required this.author,
    required this.synopsis,
    required this.ratingAvg,
    required this.ratingCount,
    required this.altTitles,
    required this.artists,
    required this.demographic,
    required this.releaseYear,
    required this.savedAt,
  });

  factory DownloadedSeriesInfo.fromDetail(MangaDetail d) =>
      DownloadedSeriesInfo(
        manga: d.manga,
        genres: d.genres,
        chapters: d.chapters,
        author: d.author,
        synopsis: d.synopsis,
        ratingAvg: d.ratingAvg,
        ratingCount: d.ratingCount,
        altTitles: d.altTitles,
        artists: d.artists,
        demographic: d.demographic,
        releaseYear: d.releaseYear,
        savedAt: DateTime.now(),
      );

  MangaDetail toDetail() => MangaDetail(
        manga: manga,
        genres: genres,
        chapters: chapters,
        author: author,
        synopsis: synopsis,
        ratingAvg: ratingAvg,
        ratingCount: ratingCount,
        altTitles: altTitles,
        artists: artists,
        demographic: demographic,
        releaseYear: releaseYear,
      );

  factory DownloadedSeriesInfo.fromJson(Map<String, dynamic> j) {
    final manga = Manga.fromJson(
        (j['manga'] as Map?)?.cast<String, dynamic>() ?? const {});
    return DownloadedSeriesInfo(
      manga: manga,
      genres: ((j['genres'] as List?) ?? [])
          .map((e) => Genre.fromJson((e as Map).cast<String, dynamic>()))
          .toList(),
      chapters: ((j['chapters'] as List?) ?? [])
          .map((e) {
            final c = (e as Map).cast<String, dynamic>();
            return Chapter(
              id: '${c['id'] ?? ''}',
              mangaId: manga.id,
              number: '${c['number'] ?? ''}',
              title: '${c['title'] ?? ''}',
              createdAt: c['created_at'] != null ? '${c['created_at']}' : null,
            );
          })
          .where((c) => c.id.isNotEmpty)
          .toList(),
      author: '${j['author'] ?? ''}',
      synopsis: '${j['synopsis'] ?? ''}',
      ratingAvg: j['rating_avg'] != null
          ? double.tryParse('${j['rating_avg']}')
          : null,
      ratingCount: int.tryParse('${j['rating_count'] ?? 0}') ?? 0,
      altTitles: ((j['alt_titles'] as List?) ?? []).map((e) => '$e').toList(),
      artists: ((j['artists'] as List?) ?? []).map((e) => '$e').toList(),
      demographic: '${j['demographic'] ?? ''}',
      releaseYear: '${j['release_year'] ?? ''}',
      savedAt: DateTime.tryParse('${j['saved_at'] ?? ''}') ??
          DateTime.fromMillisecondsSinceEpoch(0),
    );
  }

  Map<String, dynamic> toJson() => {
        'manga': manga.toJson(),
        'genres': genres
            .map((g) => {
                  'id': g.id,
                  'name': g.name,
                  'slug': g.slug,
                  'partition': g.partition,
                  'is_adult': g.isAdult,
                  'count': g.count,
                })
            .toList(),
        'chapters': chapters
            .map((c) => {
                  'id': c.id,
                  'number': c.number,
                  'title': c.title,
                  if (c.createdAt != null) 'created_at': c.createdAt,
                })
            .toList(),
        'author': author,
        'synopsis': synopsis,
        'rating_avg': ratingAvg,
        'rating_count': ratingCount,
        'alt_titles': altTitles,
        'artists': artists,
        'demographic': demographic,
        'release_year': releaseYear,
        'saved_at': savedAt.toIso8601String(),
      };
}

/// One row of the Library Downloads list (v1.7.7): a series that has
/// at least one downloaded OR in-flight chapter, aggregated from the
/// completed index + active downloads. Pure derivation — see
/// [DownloadManager.aggregateSeries].
class DownloadedSeriesSummary {
  final String mangaId;
  final String title;
  final String slug;
  final String coverUrl;
  final bool isAdult;
  final int downloadedCount;
  final int activeCount;
  final int totalBytes;
  final DateTime lastActivityAt;

  /// The in-flight chapters of this series (queued/downloading/
  /// paused/failed), most relevant first.
  final List<ActiveDownload> active;

  /// Downloaded chapters of this series, oldest first.
  final List<DownloadedChapter> chapters;

  const DownloadedSeriesSummary({
    required this.mangaId,
    required this.title,
    required this.slug,
    required this.coverUrl,
    required this.isAdult,
    required this.downloadedCount,
    required this.activeCount,
    required this.totalBytes,
    required this.lastActivityAt,
    required this.active,
    this.chapters = const [],
  });

  int get queuedCount =>
      active.where((a) => a.state == DownloadState.queued).length;
  int get downloadingCount =>
      active.where((a) => a.state == DownloadState.downloading).length;
  int get pausedCount =>
      active.where((a) => a.state == DownloadState.paused).length;
  int get failedCount =>
      active.where((a) => a.state == DownloadState.failed).length;

  bool get isDownloading =>
      active.any((a) => a.state == DownloadState.downloading);
  bool get hasFailed => active.any((a) => a.state == DownloadState.failed);
  bool get hasPaused => active.any((a) => a.state == DownloadState.paused);
  bool get hasQueued => active.any((a) => a.state == DownloadState.queued);

  /// The chapter to name in the status line: the one actually
  /// downloading, else the first queued/paused/failed.
  ActiveDownload? get headlineActive {
    for (final state in const [
      DownloadState.downloading,
      DownloadState.queued,
      DownloadState.paused,
      DownloadState.failed,
    ]) {
      for (final a in active) {
        if (a.state == state) return a;
      }
    }
    return active.isEmpty ? null : active.first;
  }
}

/// Incomplete download kept in the index so pause/resume survives a
/// restart. Resume re-fetches the page URL list and downloads only the
/// pages whose files are missing.
class _PartialDownload {
  final String mangaId;
  final String mangaTitle;
  final String mangaSlug;
  final String coverUrl;
  final String chapterId;
  final String chapterNumber;
  final String chapterTitle;
  final int downloadedPages;
  final int totalPages;
  final int bytes;

  final Map<String, dynamic> mangaJson;
  final bool isAdult;
  final String mangaSource;
  final String mangaSourceUrl;

  const _PartialDownload({
    required this.mangaId,
    required this.mangaTitle,
    required this.mangaSlug,
    required this.coverUrl,
    required this.chapterId,
    required this.chapterNumber,
    required this.chapterTitle,
    required this.downloadedPages,
    required this.totalPages,
    required this.bytes,
    required this.mangaJson,
    required this.isAdult,
    required this.mangaSource,
    required this.mangaSourceUrl,
  });

  factory _PartialDownload.fromJob(
    Manga manga,
    Chapter chapter, {
    required int downloadedPages,
    required int totalPages,
    required int bytes,
  }) =>
      _PartialDownload(
        mangaId: manga.id,
        mangaTitle: manga.title,
        mangaSlug: manga.slug,
        coverUrl: manga.coverUrl,
        chapterId: chapter.id,
        chapterNumber: chapter.number,
        chapterTitle: chapter.title,
        downloadedPages: downloadedPages,
        totalPages: totalPages,
        bytes: bytes,
        mangaJson: manga.toJson(),
        isAdult: manga.isAdult,
        mangaSource: manga.source,
        mangaSourceUrl: manga.sourceUrl,
      );

  factory _PartialDownload.fromJson(Map<String, dynamic> j) => _PartialDownload(
        mangaId: '${j['manga_id'] ?? ''}',
        mangaTitle: '${j['manga_title'] ?? 'Untitled'}',
        mangaSlug: '${j['manga_slug'] ?? ''}',
        coverUrl: '${j['cover_url'] ?? ''}',
        chapterId: '${j['chapter_id'] ?? ''}',
        chapterNumber: '${j['chapter_number'] ?? ''}',
        chapterTitle: '${j['chapter_title'] ?? ''}',
        downloadedPages: int.tryParse('${j['downloaded_pages'] ?? 0}') ?? 0,
        totalPages: int.tryParse('${j['total_pages'] ?? 0}') ?? 0,
        bytes: int.tryParse('${j['bytes'] ?? 0}') ?? 0,
        mangaJson: (j['manga'] as Map?)?.cast<String, dynamic>() ?? const {},
        isAdult: j['is_adult'] == true,
        mangaSource: '${j['manga_source'] ?? ''}',
        mangaSourceUrl: '${j['manga_source_url'] ?? ''}',
      );

  Map<String, dynamic> toJson() => {
        'manga_id': mangaId,
        'manga_title': mangaTitle,
        'manga_slug': mangaSlug,
        'cover_url': coverUrl,
        'chapter_id': chapterId,
        'chapter_number': chapterNumber,
        'chapter_title': chapterTitle,
        'downloaded_pages': downloadedPages,
        'total_pages': totalPages,
        'bytes': bytes,
        'manga': mangaJson,
        'is_adult': isAdult,
        'manga_source': mangaSource,
        'manga_source_url': mangaSourceUrl,
      };
}

class _Job {
  final Manga manga;
  final Chapter chapter;
  final Completer<void> completer = Completer<void>();

  /// Live counters for the Downloads screen (v1.7.7). totalPages is
  /// recorded as soon as the page list resolves, so a failure mid-
  /// chapter keeps an honest progress denominator (previously a
  /// first-attempt failure lost the total and showed 0%).
  int donePages = 0;
  int totalPages = 0;
  int bytes = 0;
  DateTime? startedAt;
  int bytesAtStart = 0;

  _Job(this.manga, this.chapter);
}

/// Image-header integrity check (v1.7.7): a page counts as present
/// only when its bytes start with a known image signature. Catches
/// truncated writes and HTML error pages saved as .jpg — the two
/// ways a "downloaded" chapter used to contain broken pages.
bool isDecodableImageHeader(List<int> b) {
  if (b.length < 12) return false;
  // JPEG
  if (b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF) return true;
  // PNG
  if (b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47) {
    return true;
  }
  // GIF
  if (b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46) return true;
  // WebP: RIFF....WEBP
  if (b[0] == 0x52 &&
      b[1] == 0x49 &&
      b[2] == 0x46 &&
      b[3] == 0x46 &&
      b[8] == 0x57 &&
      b[9] == 0x45 &&
      b[10] == 0x42 &&
      b[11] == 0x50) {
    return true;
  }
  // AVIF/HEIF: ....ftyp
  if (b[4] == 0x66 && b[5] == 0x74 && b[6] == 0x79 && b[7] == 0x70) {
    return true;
  }
  // BMP
  if (b[0] == 0x42 && b[1] == 0x4D) return true;
  return false;
}

/// Completeness check (v1.8.2): header AND trailer. A page truncated
/// by an app kill mid-write has a valid header but no end marker —
/// header-only validation marked such chapters downloaded forever.
bool isCompleteImageBytes(List<int> b) {
  if (!isDecodableImageHeader(b)) return false;
  final n = b.length;
  // JPEG: ends FF D9 (allow a few trailing pad bytes).
  if (b[0] == 0xFF && b[1] == 0xD8) {
    for (var i = n - 2; i >= 0 && i >= n - 8; i--) {
      if (b[i] == 0xFF && b[i + 1] == 0xD9) return true;
    }
    return false;
  }
  // PNG: IEND chunk at the end.
  if (b[0] == 0x89 && b[1] == 0x50) {
    return n >= 12 &&
        b[n - 8] == 0x49 && b[n - 7] == 0x45 &&
        b[n - 6] == 0x4E && b[n - 5] == 0x44;
  }
  // GIF: trailer 0x3B.
  if (b[0] == 0x47 && b[1] == 0x49) return b[n - 1] == 0x3B;
  // WebP: RIFF size field == length - 8.
  if (b[0] == 0x52 && b[1] == 0x49) {
    final riffSize = b[4] | (b[5] << 8) | (b[6] << 16) | (b[7] << 24);
    return riffSize == n - 8;
  }
  return true; // AVIF/BMP/other: header check is all we have.
}

class _SeriesAgg {
  String title = '';
  String slug = '';
  String coverUrl = '';
  bool isAdult = false;
  int downloadedCount = 0;
  int totalBytes = 0;
  DateTime lastActivityAt = DateTime.fromMillisecondsSinceEpoch(0);
  final List<ActiveDownload> active = [];
  final List<DownloadedChapter> chapters = [];
}

class DownloadManager extends ChangeNotifier {
  static final DownloadManager instance = DownloadManager._();
  DownloadManager._();

  static const _kQuality = 'xcomix_download_quality';
  static const _kAdult = 'xcomix_adult';

  final CatalogService _catalog = CatalogService();

  Future<void>? _initFuture;
  Directory? _root;
  File? _indexFile;

  final Map<String, DownloadedChapter> _chapters = {};
  final Map<String, _PartialDownload> _partial = {};
  final Map<String, DownloadedSeriesInfo> _seriesInfo = {};

  /// Chapter ids whose files were validated at init / on completion.
  /// isDownloaded() reads this instead of stat-ing every page file on
  /// every chapter-row rebuild (v1.7.7: a 1,000-chapter list called
  /// existsSync+lengthSync per page per row).
  final Set<String> _validated = {};
  Future<void> _saveChain = Future.value();
  final Map<String, double> _progress = {};
  final Set<String> _downloading = {};
  final Set<String> _paused = {};
  final Set<String> _cancelled = {};
  final Map<String, String> _errors = {};
  final List<_Job> _queue = [];
  final Map<String, _Job> _jobs = {};
  int _maxConcurrent = 3;

  /// Wi-Fi-only gate (v1.7.7): true while the queue is held because
  /// Wi-Fi-only is on and the device is not on Wi-Fi. Rechecked on a
  /// timer while held, so joining Wi-Fi resumes automatically.
  bool _wifiBlocked = false;
  bool get wifiBlocked => _wifiBlocked;
  Timer? _wifiTimer;
  bool _allPaused = false;
  bool get allPaused => _allPaused;

  /// Load the persisted index; call lazily on first use. Safe to call
  /// repeatedly — later calls return the same future.
  /// True once the index has loaded (init finished). Callers on a
  /// deadline path check this instead of awaiting init, so a stalled
  /// index read can never block them.
  bool get isReady => _root != null;

  Future<void> init() {
    final f = _initFuture;
    if (f != null) return f;
    final future = _init();
    _initFuture = future;
    return future;
  }

  Future<void> _init() async {
    final docs = await getApplicationDocumentsDirectory();
    _root = Directory('${docs.path}/downloads');
    if (!await _root!.exists()) await _root!.create(recursive: true);
    _indexFile = File('${_root!.path}/index.json');
    try {
      final prefs = await SharedPreferences.getInstance();
      _maxConcurrent = prefs.getString(_kQuality) == 'saver' ? 1 : 3;
    } catch (e) { debugPrint('ignored error: $e'); }
    if (await _indexFile!.exists()) {
      try {
        final raw = jsonDecode(await _indexFile!.readAsString())
            as Map<String, dynamic>;
        for (final e in (raw['chapters'] as List? ?? [])) {
          try {
            final c = DownloadedChapter.fromJson(e as Map<String, dynamic>);
            if (c.chapterId.isNotEmpty) _chapters[c.chapterId] = c;
          } catch (e) { debugPrint('ignored error: $e'); }
        }
        final seriesRaw = raw['series'];
        if (seriesRaw is Map) {
          for (final e in seriesRaw.entries) {
            try {
              final info = DownloadedSeriesInfo.fromJson(
                  (e.value as Map).cast<String, dynamic>());
              if (info.manga.id.isNotEmpty) _seriesInfo[info.manga.id] = info;
            } catch (e) { debugPrint('ignored error: $e'); }
          }
        }
        for (final e in (raw['queue'] as List? ?? [])) {
          try {
            final decoded =
                decodeQueueEntry((e as Map).cast<String, dynamic>());
            if (decoded != null) {
              _restoredQueue.add(_Job(decoded.manga, decoded.chapter));
            }
          } catch (e) { debugPrint('ignored error: $e'); }
        }
        for (final e in (raw['partial'] as List? ?? [])) {
          try {
            final p = _PartialDownload.fromJson(e as Map<String, dynamic>);
            if (p.chapterId.isNotEmpty) {
              _partial[p.chapterId] = p;
              _paused.add(p.chapterId);
              _progress[p.chapterId] = p.totalPages > 0
                  ? (p.downloadedPages / p.totalPages).clamp(0.0, 1.0)
                  : 0.0;
            }
          } catch (e) { debugPrint('ignored error: $e'); }
        }
      } catch (e) { debugPrint('ignored error: $e'); }
    }
    // Prune completed entries whose files are gone (e.g. storage was
    // cleared outside the app) so isDownloaded never lies.
    var changed = false;
    for (final id in _chapters.keys.toList()) {
      final c = _chapters[id]!;
      if (c.pageCount <= 0 || localPagePaths(id).length < c.pageCount) {
        _chapters.remove(id);
        changed = true;
      } else {
        _validated.add(id);
      }
    }
    if (changed) await _saveIndex();
    DownloadNotifications.onAction = (action) {
      if (action == 'pause') {
        unawaited(pauseAll());
      } else if (action == 'cancel') {
        unawaited(cancelAll());
      }
    };
    // Survival (v1.7.7): restore the persisted queue — chapters that
    // were queued/downloading when the app was killed resume here
    // (existing page files are skipped, so a half-downloaded chapter
    // continues where it stopped). Paused partials stay paused.
    if (_restoredQueue.isNotEmpty) {
      for (final job in _restoredQueue) {
        if (isDownloaded(job.chapter.id) ||
            _jobs.containsKey(job.chapter.id) ||
            _paused.contains(job.chapter.id)) {
          continue;
        }
        _jobs[job.chapter.id] = job;
        _queue.add(job);
        _progress.putIfAbsent(job.chapter.id, () => 0.0);
      }
      _restoredQueue = [];
      _pump();
    }
    notifyListeners();
  }

  List<_Job> _restoredQueue = [];

  /// Queue persistence shape (v1.7.7), pure for round-trip tests.
  static Map<String, dynamic> encodeQueueEntry(Manga manga, Chapter chapter) =>
      {
        'manga': manga.toJson(),
        'chapter': {
          'id': chapter.id,
          'number': chapter.number,
          'title': chapter.title,
        },
      };

  static ({Manga manga, Chapter chapter})? decodeQueueEntry(
      Map<String, dynamic> j) {
    try {
      final manga = Manga.fromJson((j['manga'] as Map).cast<String, dynamic>());
      final c = (j['chapter'] as Map).cast<String, dynamic>();
      final chapter = Chapter(
        id: '${c['id'] ?? ''}',
        mangaId: manga.id,
        number: '${c['number'] ?? ''}',
        title: '${c['title'] ?? ''}',
      );
      if (manga.id.isEmpty || chapter.id.isEmpty) return null;
      return (manga: manga, chapter: chapter);
    } catch (_) {
      return null;
    }
  }

  // ---------- Getters ----------

  /// chapterId -> 0..1 while downloading (paused chapters keep their
  /// last progress).
  bool isDownloaded(String chapterId) {
    final c = _chapters[chapterId];
    if (c == null || c.pageCount <= 0) return false;
    if (_validated.contains(chapterId)) return true;
    // Not validated this session (e.g. index loaded before files were
    // checked): verify once against disk, then remember.
    final ok = localPagePaths(chapterId).length >= c.pageCount;
    if (ok) _validated.add(chapterId);
    return ok;
  }

  ActiveDownload? activeFor(String chapterId) {
    for (final a in activeDownloads) {
      if (a.chapterId == chapterId) return a;
    }
    return null;
  }

  /// True when the chapter is queued, downloading, paused or failed
  /// (i.e. it has an active/partial entry and must not be re-queued).
  bool isActive(String chapterId) =>
      _jobs.containsKey(chapterId) || _partial.containsKey(chapterId);

  bool isDownloading(String chapterId) => _downloading.contains(chapterId);

  /// Progress 0..1, or null when the chapter is not downloading/paused.
  double? progressOf(String chapterId) => _progress[chapterId];

  /// Last per-chapter failure message, or null when the chapter did
  /// not fail. A failed chapter keeps its partial files so resume can
  /// pick up where it stopped.
  String? errorOf(String chapterId) => _errors[chapterId];

  bool isPaused(String chapterId) => _paused.contains(chapterId);

  /// Queued + actively downloading chapters with live progress, for
  /// the Downloads screen. Paused partials are included too.
  List<ActiveDownload> get activeDownloads {
    final out = <ActiveDownload>[];
    final seen = <String>{};
    for (final job in _jobs.values) {
      seen.add(job.chapter.id);
      final partial = _partial[job.chapter.id];
      out.add(ActiveDownload(
        chapterId: job.chapter.id,
        mangaId: job.manga.id,
        mangaTitle: job.manga.title,
        mangaSlug: job.manga.slug,
        coverUrl: job.manga.coverUrl,
        chapterNumber: job.chapter.number,
        chapterTitle: job.chapter.title,
        progress: _progress[job.chapter.id] ?? 0.0,
        paused: _paused.contains(job.chapter.id),
        error: _errors[job.chapter.id],
        isAdult: job.manga.isAdult,
        state: _errors.containsKey(job.chapter.id)
            ? DownloadState.failed
            : _paused.contains(job.chapter.id)
                ? DownloadState.paused
                : _downloading.contains(job.chapter.id)
                    ? DownloadState.downloading
                    : DownloadState.queued,
        downloadedPages: job.donePages > 0
            ? job.donePages
            : (partial?.downloadedPages ?? 0),
        totalPages: job.totalPages > 0
            ? job.totalPages
            : (partial?.totalPages ?? 0),
        bytes: job.bytes > 0 ? job.bytes : (partial?.bytes ?? 0),
        speedBytesPerSec: _speedOf(job),
        etaSeconds: _etaOf(job),
      ));
    }
    for (final p in _partial.values) {
      if (seen.contains(p.chapterId)) continue;
      out.add(ActiveDownload(
        chapterId: p.chapterId,
        mangaId: p.mangaId,
        mangaTitle: p.mangaTitle,
        mangaSlug: p.mangaSlug,
        coverUrl: p.coverUrl,
        chapterNumber: p.chapterNumber,
        chapterTitle: p.chapterTitle,
        progress: _progress[p.chapterId] ?? 0.0,
        paused: true,
        error: _errors[p.chapterId],
        isAdult: p.isAdult,
        state: _errors.containsKey(p.chapterId)
            ? DownloadState.failed
            : DownloadState.paused,
        downloadedPages: p.downloadedPages,
        totalPages: p.totalPages,
        bytes: p.bytes,
      ));
    }
    return out;
  }

  List<DownloadedChapter> get downloadedChapters {
    final list = _chapters.values.toList()
      ..sort((a, b) => b.downloadedAt.compareTo(a.downloadedAt));
    return List<DownloadedChapter>.unmodifiable(list);
  }

  int get totalBytes =>
      _chapters.values.fold<int>(0, (sum, c) => sum + c.bytes);

  /// Absolute file paths in page order; empty if not downloaded.
  List<String> localPagePaths(String chapterId) {
    final c = _chapters[chapterId];
    final root = _root;
    if (c == null || root == null) return [];
    return _pagePathsFor(root, c.mangaSlug, chapterId, c.pageCount);
  }

  // ---------- Paths ----------

  static String _safeSlug(String slug) {
    final clean = slug.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    if (clean.isEmpty || clean == '.' || clean == '..') return 'unknown';
    return clean;
  }

  /// Chapter ids are source page URLs: hash them to a safe dir name.
  static String _chapterDirName(String chapterId) =>
      sha256.convert(utf8.encode(chapterId)).toString();

  static String _pageFileName(int pageNumber) =>
      'page_${pageNumber.toString().padLeft(3, '0')}.jpg';

  Directory _chapterDir(String mangaSlug, String chapterId) {
    final root = _root!;
    return Directory(
        '${root.path}/${_safeSlug(mangaSlug)}/${_chapterDirName(chapterId)}');
  }

  List<String> _pagePathsFor(
      Directory root, String mangaSlug, String chapterId, int pageCount) {
    final dir = Directory(
        '${root.path}/${_safeSlug(mangaSlug)}/${_chapterDirName(chapterId)}');
    final out = <String>[];
    for (var i = 1; i <= pageCount; i++) {
      final f = File('${dir.path}/${_pageFileName(i)}');
      if (f.existsSync() && f.lengthSync() > 0) out.add(f.path);
    }
    return out;
  }

  /// Persist the index. Writes are serialized (concurrent chapter
  /// completions used to race on the same file) and atomic (temp
  /// file + rename), so a crash mid-write can never truncate the
  /// index and orphan every download.
  Future<void> _saveIndex() {
    final file = _indexFile;
    if (file == null) return Future.value();
    _saveChain = _saveChain.then((_) async {
      try {
        final data = {
          'version': 2,
          'chapters': _chapters.values.map((c) => c.toJson()).toList(),
          'partial': _partial.values.map((p) => p.toJson()).toList(),
          'series': _seriesInfo.map((k, v) => MapEntry(k, v.toJson())),
          'queue': [
            for (final job in [..._queue, ..._downloadingJobs()])
              encodeQueueEntry(job.manga, job.chapter),
          ],
        };
        final tmp = File('${file.path}.tmp');
        await tmp.writeAsString(jsonEncode(data), flush: true);
        await tmp.rename(file.path);
      } catch (_) {
        // Index writes are best effort; the files on disk are the truth
        // and isDownloaded() re-validates against them on next init.
      }
    });
    return _saveChain;
  }

  List<_Job> _downloadingJobs() =>
      _jobs.values.where((j) => _downloading.contains(j.chapter.id)).toList();

  // ---------- Series info (offline detail) ----------

  DownloadedSeriesInfo? seriesInfoFor(String mangaId) => _seriesInfo[mangaId];

  /// Persist [detail] as the offline series info for its manga and
  /// save the cover image beside the chapters, so the series page
  /// renders fully offline. Called when chapters are downloaded and
  /// refreshed on every live detail load of a downloaded series.
  /// Best-effort: a cover fetch failure never blocks downloads.
  Future<void> saveSeriesInfo(MangaDetail detail) async {
    await init();
    _seriesInfo[detail.manga.id] = DownloadedSeriesInfo.fromDetail(detail);
    await _saveIndex();
    notifyListeners();
    final cover = detail.manga.coverUrl;
    if (cover.isEmpty) return;
    try {
      final file = _coverFile(detail.manga.slug);
      if (await file.exists() && await file.length() > 0) return;
      final bytes = await ImageScraper.instance.fetchImage(cover);
      if (bytes.isEmpty) return;
      await file.parent.create(recursive: true);
      await file.writeAsBytes(bytes, flush: true);
      notifyListeners();
    } catch (_) {
      // Offline cover is a nicety; the remote cover + fallback tile
      // still render when there is a connection.
    }
  }

  File _coverFile(String mangaSlug) =>
      File('${_root!.path}/${_safeSlug(mangaSlug)}/cover.img');

  /// Local cover file path for a series, or null when no cover was
  /// saved (legacy downloads) — callers fall back to the remote URL.
  String? localCoverPath(String mangaId) {
    final root = _root;
    if (root == null) return null;
    final slug = _seriesInfo[mangaId]?.manga.slug ??
        _chapters.values
            .where((c) => c.mangaId == mangaId)
            .map((c) => c.mangaSlug)
            .firstOrNull ??
        _partial.values
            .where((p) => p.mangaId == mangaId)
            .map((p) => p.mangaSlug)
            .firstOrNull;
    if (slug == null || slug.isEmpty) return null;
    final f = _coverFile(slug);
    return f.existsSync() && f.lengthSync() > 0 ? f.path : null;
  }

  /// The offline detail for a downloaded series: persisted series
  /// info when present; for legacy downloads (pre-v1.7.7, no info
  /// saved) a synthesized detail from the downloaded chapters, so
  /// tapping the series always opens a real series page. Null when
  /// the series has no downloads at all.
  MangaDetail? offlineDetailFor(String mangaId) {
    final info = _seriesInfo[mangaId];
    if (info != null) return info.toDetail();
    final chapters =
        _chapters.values.where((c) => c.mangaId == mangaId).toList()
          ..sort((a, b) {
            final an = double.tryParse(a.chapterNumber) ?? 0;
            final bn = double.tryParse(b.chapterNumber) ?? 0;
            return an.compareTo(bn);
          });
    final active = _partial.values.where((p) => p.mangaId == mangaId).toList();
    if (chapters.isEmpty && active.isEmpty) return null;
    final first = chapters.isNotEmpty ? chapters.first : null;
    final manga = Manga(
      id: mangaId,
      slug: first?.mangaSlug ?? active.first.mangaSlug,
      title: first?.mangaTitle ?? active.first.mangaTitle,
      coverUrl: first?.coverUrl ?? active.first.coverUrl,
      status: '',
      type: '',
      isAdult: first?.isAdult ?? active.first.isAdult,
      source: first?.mangaSource ?? active.first.mangaSource,
      sourceUrl: first?.mangaSourceUrl ?? active.first.mangaSourceUrl,
    );
    return MangaDetail(
      manga: manga,
      genres: const [],
      chapters: [
        for (final c in chapters)
          Chapter(
            id: c.chapterId,
            mangaId: mangaId,
            number: c.chapterNumber,
            title: c.chapterTitle,
          ),
      ],
      author: '',
      synopsis: '',
      ratingCount: 0,
    );
  }

  /// Pure aggregation behind the Library Downloads list: one summary
  /// per series with a downloaded or in-flight chapter, newest
  /// activity first. Static + side-effect free for unit tests.
  static List<DownloadedSeriesSummary> aggregateSeries({
    required List<DownloadedChapter> chapters,
    required List<ActiveDownload> active,
  }) {
    final byId = <String, _SeriesAgg>{};
    _SeriesAgg agg(String id) => byId.putIfAbsent(id, _SeriesAgg.new);
    for (final c in chapters) {
      final a = agg(c.mangaId);
      a.title = c.mangaTitle;
      a.slug = c.mangaSlug;
      a.coverUrl = c.coverUrl;
      a.isAdult = c.isAdult;
      a.downloadedCount++;
      a.chapters.add(c);
      a.totalBytes += c.bytes;
      if (c.downloadedAt.isAfter(a.lastActivityAt)) {
        a.lastActivityAt = c.downloadedAt;
      }
    }
    for (final d in active) {
      final a = agg(d.mangaId);
      if (a.title.isEmpty) {
        a.title = d.mangaTitle;
        a.slug = d.mangaSlug;
        a.coverUrl = d.coverUrl;
        a.isAdult = d.isAdult;
      }
      a.active.add(d);
      a.totalBytes += d.bytes;
    }
    final out = [
      for (final e in byId.entries)
        DownloadedSeriesSummary(
          mangaId: e.key,
          title: e.value.title,
          slug: e.value.slug,
          coverUrl: e.value.coverUrl,
          isAdult: e.value.isAdult,
          downloadedCount: e.value.downloadedCount,
          activeCount: e.value.active.length,
          totalBytes: e.value.totalBytes,
          lastActivityAt: e.value.lastActivityAt,
          active: e.value.active,
          chapters: e.value.chapters
            ..sort((x, y) {
              final xn = double.tryParse(x.chapterNumber) ?? 0;
              final yn = double.tryParse(y.chapterNumber) ?? 0;
              return xn != yn
                  ? xn.compareTo(yn)
                  : x.downloadedAt.compareTo(y.downloadedAt);
            }),
        ),
    ]..sort((a, b) => b.lastActivityAt.compareTo(a.lastActivityAt));
    return out;
  }

  /// Series summaries for one mode (strict two-mode partition).
  List<DownloadedSeriesSummary> seriesSummaries({required bool adult}) =>
      aggregateSeries(
        chapters: downloadedChapters.where((c) => c.isAdult == adult).toList(),
        active: activeDownloads.where((a) => a.isAdult == adult).toList(),
      );

  Future<void> _deleteChapterFiles(String chapterId) async {
    final root = _root;
    if (root == null) return;
    // Known slug first (completed or partial entry).
    final slug =
        _chapters[chapterId]?.mangaSlug ?? _partial[chapterId]?.mangaSlug;
    if (slug != null) {
      try {
        final dir = _chapterDir(slug, chapterId);
        if (await dir.exists()) await dir.delete(recursive: true);
      } catch (e) { debugPrint('ignored error: $e'); }
      return;
    }
    // Unknown slug (index lost): scan every series dir for the hash.
    try {
      final wanted = _chapterDirName(chapterId);
      await for (final series in root.list()) {
        if (series is! Directory) continue;
        final dir = Directory('${series.path}/$wanted');
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      }
    } catch (e) { debugPrint('ignored error: $e'); }
  }

  // ---------- Adult gate + quality ----------

  Future<void> _checkAdultGate(Manga manga) async {
    if (!manga.isAdult) return;
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getString(_kAdult) != '1') {
      throw StateError('Adult downloads require 18+ mode.');
    }
  }

  Future<void> _refreshQuality() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _maxConcurrent = prefs.getString(_kQuality) == 'saver' ? 1 : 3;
    } catch (e) { debugPrint('ignored error: $e'); }
  }

  // ---------- Download flow ----------

  Future<void> downloadChapter(Manga manga, Chapter chapter) async {
    await init();
    await _checkAdultGate(manga);
    // v1.8.2: explicitly queueing a download after Pause-all must
    // not leave it stuck queued until Resume-all.
    _allPaused = false;
    if (isDownloaded(chapter.id)) return;
    final existing = _jobs[chapter.id];
    if (existing != null) return existing.completer.future;
    await _refreshQuality();
    final job = _Job(manga, chapter);
    _jobs[chapter.id] = job;
    _queue.add(job);
    _paused.remove(chapter.id);
    _errors.remove(chapter.id);
    final partial = _partial[chapter.id];
    _progress[chapter.id] = partial != null && partial.totalPages > 0
        ? (partial.downloadedPages / partial.totalPages).clamp(0.0, 1.0)
        : 0.0;
    notifyListeners();
    unawaited(_saveIndex());
    _pump();
    return job.completer.future;
  }

  /// Queue [chapters] for download (v1.7.7 selection download).
  /// Every chapter is enqueued up front so the queue, the Downloads
  /// list and the concurrency limit all see the whole batch at once
  /// (previously downloadSeries awaited one chapter at a time, which
  /// defeated the 3-chapter concurrency and hid queued chapters).
  /// Already-downloaded / already-active chapters are skipped, never
  /// re-queued. When [detail] is given the series info + cover are
  /// persisted first, so the series page works offline. Completes
  /// when every queued chapter has finished/paused/failed; failures
  /// are recorded per chapter in errorOf().
  Future<void> downloadChapters(Manga manga, List<Chapter> chapters,
      {MangaDetail? detail}) async {
    await init();
    await _checkAdultGate(manga);
    if (detail != null) await saveSeriesInfo(detail);
    final futures = <Future<void>>[];
    for (final chapter in chapters) {
      if (isDownloaded(chapter.id) || isActive(chapter.id)) continue;
      futures.add(downloadChapter(manga, chapter));
    }
    await Future.wait(futures);
  }

  /// Cancel every queued/downloading chapter of a series (completed
  /// downloads are kept). Used by the Downloads list series actions.
  Future<void> cancelSeriesDownloads(String mangaId) async {
    await init();
    final ids = activeDownloads
        .where((a) => a.mangaId == mangaId)
        .map((a) => a.chapterId)
        .toList();
    for (final id in ids) {
      await cancelChapter(id);
    }
  }

  Future<void> pauseSeriesDownloads(String mangaId) async {
    await init();
    for (final a
        in activeDownloads.where((a) => a.mangaId == mangaId).toList()) {
      await pauseChapter(a.chapterId);
    }
  }

  Future<void> resumeSeriesDownloads(String mangaId) async {
    await init();
    for (final a
        in activeDownloads.where((a) => a.mangaId == mangaId).toList()) {
      unawaited(resumeChapter(a.chapterId));
    }
  }

  double _speedOf(_Job job) {
    final start = job.startedAt;
    if (start == null) return 0;
    final elapsed = DateTime.now().difference(start).inMilliseconds / 1000;
    if (elapsed < 2) return 0;
    final delta = job.bytes - job.bytesAtStart;
    return delta > 0 ? delta / elapsed : 0;
  }

  int? _etaOf(_Job job) {
    final speed = _speedOf(job);
    if (speed <= 0 || job.totalPages <= 0 || job.donePages <= 0) return null;
    final remainingPages = job.totalPages - job.donePages;
    if (remainingPages <= 0) return 0;
    final avgPageBytes = job.bytes / job.donePages;
    return (remainingPages * avgPageBytes / speed).round();
  }

  /// Overall queue progress 0..1 across active chapters, or null
  /// when nothing is active. Pages are the unit (known totals only).
  double? get overallProgress => overallProgressFor(null);

  /// Overall progress scoped to one mode (v1.8.2): the Downloads
  /// screen is mode-filtered, its progress must be too.
  double? overallProgressFor(bool? adult) {
    var done = 0;
    var total = 0;
    for (final a in activeDownloads) {
      if (adult != null && a.isAdult != adult) continue;
      if (a.totalPages > 0) {
        done += a.downloadedPages;
        total += a.totalPages;
      }
    }
    return total > 0 ? (done / total).clamp(0.0, 1.0) : null;
  }

  // ---------- Queue control (v1.7.7) ----------

  Future<void> pauseAll({bool? adult}) async {
    await init();
    if (adult == null) _allPaused = true;
    for (final a in activeDownloads
        .where((a) => adult == null || a.isAdult == adult)
        .toList()) {
      await pauseChapter(a.chapterId);
    }
    notifyListeners();
  }

  Future<void> resumeAll({bool? adult}) async {
    await init();
    _allPaused = false;
    for (final a in activeDownloads
        .where((a) => adult == null || a.isAdult == adult)
        .toList()) {
      if (a.state == DownloadState.paused || a.state == DownloadState.failed) {
        unawaited(resumeChapter(a.chapterId));
      }
    }
    _pump();
    notifyListeners();
  }

  /// Cancel every queued/downloading/paused chapter (completed
  /// downloads are kept).
  Future<void> cancelAll({bool? adult}) async {
    await init();
    for (final a in activeDownloads
        .where((a) => adult == null || a.isAdult == adult)
        .toList()) {
      await cancelChapter(a.chapterId);
    }
    _allPaused = false;
    notifyListeners();
  }

  /// "Download next": move a queued chapter to the front of the
  /// queue. No-op when it is already downloading.
  void downloadNext(String chapterId) {
    final idx = _queue.indexWhere((j) => j.chapter.id == chapterId);
    if (idx <= 0) return;
    final job = _queue.removeAt(idx);
    _queue.insert(0, job);
    unawaited(_saveIndex());
    notifyListeners();
  }

  /// "Download next" for a whole series: its queued chapters move to
  /// the front, keeping their relative order.
  void downloadSeriesNext(String mangaId) {
    final mine = _queue.where((j) => j.manga.id == mangaId).toList();
    if (mine.isEmpty) return;
    _queue.removeWhere((j) => j.manga.id == mangaId);
    _queue.insertAll(0, mine);
    unawaited(_saveIndex());
    notifyListeners();
  }

  void _pump() {
    if (_allPaused) return;
    // Wi-Fi-only gate: check before starting new work. The check is
    // async; jobs stay queued (visible as queued) while held.
    unawaited(_pumpChecked());
  }

  Future<void> _pumpChecked() async {
    if (_queue.isEmpty) {
      if (_wifiBlocked) {
        _wifiBlocked = false;
        notifyListeners();
      }
      return;
    }
    final wifiOnly = await DownloadSettings.wifiOnly();
    if (wifiOnly) {
      final onWifi = await DownloadSettings.isOnWifi();
      if (!DownloadSettings.wifiAllows(wifiOnly: true, onWifi: onWifi)) {
        if (!_wifiBlocked) {
          _wifiBlocked = true;
          notifyListeners();
        }
        _wifiTimer?.cancel();
        _wifiTimer = Timer(const Duration(seconds: 20), _pump);
        return;
      }
    }
    if (_wifiBlocked) {
      _wifiBlocked = false;
      notifyListeners();
    }
    // Adult gate at pump time (v1.8.2): queued/restored adult jobs
    // must not download while the app is in Safe mode — the gate
    // previously ran only at enqueue.
    var adultAllowed = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      adultAllowed = prefs.getString(_kAdult) == '1';
    } catch (e) { debugPrint('ignored error: $e'); }
    while (_downloading.length < _maxConcurrent && _queue.isNotEmpty) {
      if (_allPaused) return;
      final idx = _queue.indexWhere((j) => adultAllowed || !j.manga.isAdult);
      if (idx < 0) return; // only held adult jobs remain
      final job = _queue.removeAt(idx);
      _downloading.add(job.chapter.id);
      _progress.putIfAbsent(job.chapter.id, () => 0.0);
      job.startedAt = DateTime.now();
      job.bytesAtStart = job.bytes;
      notifyListeners();
      unawaited(_saveIndex());
      unawaited(_runJob(job).whenComplete(() {
        _downloading.remove(job.chapter.id);
        _jobs.remove(job.chapter.id);
        unawaited(_saveIndex());
        _updateNotification();
        notifyListeners();
        _pump();
      }));
    }
    _updateNotification();
  }

  void _updateNotification() {
    final active = activeDownloads;
    if (active.isEmpty) {
      unawaited(DownloadNotifications.cancel());
      return;
    }
    final downloading =
        active.where((a) => a.state == DownloadState.downloading).toList();
    if (downloading.isEmpty) return;
    final first = downloading.first;
    final overall = overallProgress;
    final pct = ((overall ?? first.progress) * 100).round();
    unawaited(DownloadNotifications.showProgress(
      title: 'Downloading ${first.mangaTitle}',
      body:
          'Chapter ${first.chapterNumber} · $pct% · ${active.length} in queue',
      percent: pct,
    ));
  }

  /// Downloads one chapter page by page. Existing non-empty page files
  /// are skipped, so a paused / failed / resumed download continues
  /// from the next missing page. Completes the job future normally in
  /// every outcome (pause, cancel, failure); failures are recorded in
  /// [_errors] and the partial entry is kept for resume.
  Future<void> _runJob(_Job job) async {
    final manga = job.manga;
    final chapter = job.chapter;
    final dir = _chapterDir(manga.slug, chapter.id);
    try {
      await dir.create(recursive: true);
      final pages = await _catalog.pages(manga, chapter);
      final total = pages.pages.length;
      if (total == 0) throw StateError('No pages found for this chapter.');
      job.totalPages = total;
      // v1.8.2: unresolved hole pages ('' URLs) can never download —
      // fail fast with a clear message instead of downloading every
      // page before the hole and failing there, every retry.
      if (pages.pages.any((p) => p.sourceUrl.isEmpty)) {
        throw StateError(
            'Some pages of this chapter are missing and cannot be downloaded yet.');
      }
      notifyListeners();
      var done = 0;
      var bytes = 0;
      for (var i = 0; i < total; i++) {
        if (_cancelled.contains(chapter.id)) {
          await _finishCancelled(job);
          return;
        }
        if (_paused.contains(chapter.id)) {
          await _finishPaused(job, done, total, bytes);
          return;
        }
        final file = File('${dir.path}/${_pageFileName(i + 1)}');
        if (await file.exists()) {
          final len = await file.length();
          if (len > 0 && await _fileHeaderOk(file)) {
            done++;
            bytes += len;
            job.bytesAtStart += len; // not fresh download (speed/ETA)
            job.donePages = done;
            job.bytes = bytes;
            _progress[chapter.id] = done / total;
            notifyListeners();
            continue;
          }
        }
        final url = pages.pages[i].sourceUrl;
        // Same per-host Referer + browser UA as the image scraper.
        // Failed/corrupt pages auto-retry with backoff (v1.7.7): a
        // single dropped page on a slow connection must not fail
        // the whole chapter.
        final data = await _fetchPageWithRetry(url, chapter.id);
        // Atomic write (v1.8.2): temp + rename — an app kill
        // mid-write must not leave a truncated page behind.
        final tmp = File('${file.path}.tmp');
        await tmp.writeAsBytes(data, flush: true);
        await tmp.rename(file.path);
        done++;
        bytes += data.length;
        job.donePages = done;
        job.bytes = bytes;
        _progress[chapter.id] = done / total;
        notifyListeners();
        if (_cancelled.contains(chapter.id)) {
          await _finishCancelled(job);
          return;
        }
        if (_paused.contains(chapter.id)) {
          await _finishPaused(job, done, total, bytes);
          return;
        }
      }
      // Integrity gate: every page present + valid header, or the
      // chapter is NOT marked downloaded (partial kept for resume).
      for (var i = 1; i <= total; i++) {
        final f = File('${dir.path}/${_pageFileName(i)}');
        if (!await f.exists() ||
            await f.length() == 0 ||
            !await _fileHeaderOk(f)) {
          throw StateError('Some pages could not be downloaded.');
        }
      }
      final entry = DownloadedChapter(
        mangaId: manga.id,
        mangaTitle: manga.title,
        mangaSlug: manga.slug,
        coverUrl: manga.coverUrl,
        chapterId: chapter.id,
        chapterNumber: chapter.number,
        chapterTitle: chapter.title,
        bytes: bytes,
        downloadedAt: DateTime.now(),
        pageCount: total,
        isAdult: manga.isAdult,
        mangaSource: manga.source,
        mangaSourceUrl: manga.sourceUrl,
      );
      _chapters[chapter.id] = entry;
      _validated.add(chapter.id);
      _partial.remove(chapter.id);
      _progress.remove(chapter.id);
      _errors.remove(chapter.id);
      await _saveIndex();
      notifyListeners();
    } catch (e) {
      if (_cancelled.contains(chapter.id)) {
        await _finishCancelled(job);
        return;
      }
      if (_paused.contains(chapter.id)) {
        // Paused while the catalog fetch was in flight: keep whatever
        // partial progress was already recorded.
        final p = _partial[chapter.id];
        await _finishPaused(
            job, p?.downloadedPages ?? 0, p?.totalPages ?? 0, p?.bytes ?? 0);
        return;
      }
      // Never store the raw error: catalog errors embed the source URL
      // (v1.3.2 absolute rule — no source names anywhere). The downloads
      // screen shows this string on the failed row.
      _errors[chapter.id] =
          userFacingError(e) ?? 'Download failed. Please try again.';
      // Keep partial files + progress so resume can continue.
      final dirNow = _chapterDir(manga.slug, chapter.id);
      var done = 0;
      var bytes = 0;
      var total = 0;
      try {
        if (await dirNow.exists()) {
          await for (final e in dirNow.list()) {
            // v1.8.2: count only complete page files — any-file
            // counting inflated progress past the total.
            if (e is File &&
                e.path.split('/').last.startsWith('page_') &&
                e.path.endsWith('.jpg') &&
                await _fileHeaderOk(e)) {
              done++;
              bytes += await e.length();
            }
          }
        }
      } catch (e) { debugPrint('ignored error: $e'); }
      if (job.totalPages > 0 && done > job.totalPages) {
        done = job.totalPages;
      }
      final p = _partial[chapter.id];
      total = job.totalPages > 0 ? job.totalPages : (p?.totalPages ?? 0);
      if (done > 0 || total > 0) {
        _partial[chapter.id] = _PartialDownload.fromJob(
          manga,
          chapter,
          downloadedPages: done,
          totalPages: total,
          bytes: bytes,
        );
        _progress[chapter.id] =
            total > 0 ? (done / total).clamp(0.0, 1.0) : 0.0;
        _paused.add(chapter.id);
        await _saveIndex();
      } else {
        _progress.remove(chapter.id);
      }
      notifyListeners();
    } finally {
      _cancelled.remove(chapter.id);
      if (!job.completer.isCompleted) job.completer.complete();
    }
  }

  /// Page file present AND complete (v1.8.2): reads head + tail so
  /// a truncated page is re-fetched on resume instead of counting
  /// as downloaded.
  Future<bool> _fileHeaderOk(File file) async {
    try {
      final len = await file.length();
      if (len < 12) return false;
      final raf = await file.open();
      try {
        final head = await raf.read(16);
        if (!isDecodableImageHeader(head)) return false;
        // JPEG/PNG/GIF/WebP need their trailer; read the tail and
        // run the full completeness check on head+tail joined by a
        // marker length — simpler: read whole file only when small,
        // else synthesize a probe buffer.
        if (len <= 1024 * 1024) {
          await raf.setPosition(0);
          return isCompleteImageBytes(await raf.read(len));
        }
        await raf.setPosition(len - 16);
        final tail = await raf.read(16);
        final probe = <int>[...head, ...List.filled(64, 0), ...tail];
        // WebP RIFF size won't match the probe length; accept WebP
        // on header alone at this size (atomic writes protect it).
        if (head[0] == 0x52 && head[1] == 0x49) return true;
        return isCompleteImageBytes(probe);
      } finally {
        await raf.close();
      }
    } catch (_) {
      return false;
    }
  }

  /// Fetch one page with up to 3 attempts (2s/5s/10s backoff),
  /// validating the image header each time. Pause/cancel between
  /// attempts abort via the caller's checks after return; a cancel
  /// during backoff throws so cleanup runs at once.
  Future<List<int>> _fetchPageWithRetry(String url, String chapterId) async {
    const backoffs = [2, 5, 10];
    Object? lastError;
    for (var attempt = 0; attempt <= backoffs.length; attempt++) {
      try {
        final data = await ImageScraper.instance.fetchImage(url);
        if (isCompleteImageBytes(data)) return data;
        lastError = StateError('Downloaded page was not a valid image.');
        // v1.8.2: evict the bad bytes or every retry re-reads the
        // same cached garbage and fails identically forever.
        await ImageScraper.instance.evict(url);
      } catch (e) {
        lastError = e;
      }
      if (attempt == backoffs.length) break;
      if (_cancelled.contains(chapterId)) {
        throw StateError('Download cancelled.');
      }
      await Future<void>.delayed(Duration(seconds: backoffs[attempt]));
      if (_cancelled.contains(chapterId)) {
        throw StateError('Download cancelled.');
      }
    }
    throw lastError ?? StateError('Download failed. Please try again.');
  }

  Future<void> _finishPaused(_Job job, int done, int total, int bytes) async {
    final chapter = job.chapter;
    _partial[chapter.id] = _PartialDownload.fromJob(
      job.manga,
      chapter,
      downloadedPages: done,
      totalPages: total,
      bytes: bytes,
    );
    _progress[chapter.id] = total > 0 ? (done / total).clamp(0.0, 1.0) : 0.0;
    await _saveIndex();
    notifyListeners();
  }

  Future<void> _finishCancelled(_Job job) async {
    final chapter = job.chapter;
    await _deleteChapterFiles(chapter.id);
    _chapters.remove(chapter.id);
    _partial.remove(chapter.id);
    _progress.remove(chapter.id);
    _errors.remove(chapter.id);
    _paused.remove(chapter.id);
    await _saveIndex();
    notifyListeners();
  }

  // ---------- Pause / resume / cancel / delete ----------

  /// Pause: stop after the current page. Partial files + progress are
  /// kept, so resume continues from the next page.
  Future<void> pauseChapter(String chapterId) async {
    await init();
    _paused.add(chapterId);
    final job = _jobs[chapterId];
    if (job != null && _queue.remove(job)) {
      // Queued but not started yet: drop it from the queue; the
      // active job path is not involved, so complete it here.
      _jobs.remove(chapterId);
      if (!_partial.containsKey(chapterId)) {
        _partial[chapterId] = _PartialDownload.fromJob(
          job.manga,
          job.chapter,
          downloadedPages: 0,
          totalPages: 0,
          bytes: 0,
        );
      }
      await _saveIndex();
      if (!job.completer.isCompleted) job.completer.complete();
    }
    notifyListeners();
  }

  Future<void> resumeChapter(String chapterId) async {
    await init();
    final partial = _partial[chapterId];
    if (partial == null) return;
    // Adult gate (v1.8.2): resume in Safe mode must not start an
    // adult download; it stays paused until 18+ mode.
    if (partial.isAdult) {
      try {
        final prefs = await SharedPreferences.getInstance();
        if (prefs.getString(_kAdult) != '1') return;
      } catch (e) { debugPrint('ignored error: $e'); }
    }
    _allPaused = false;
    if (_downloading.contains(chapterId) || _jobs.containsKey(chapterId)) {
      return;
    }
    _paused.remove(chapterId);
    _errors.remove(chapterId);
    Manga manga;
    try {
      manga = Manga.fromJson(partial.mangaJson);
    } catch (_) {
      manga = Manga(
        id: partial.mangaId,
        slug: partial.mangaSlug,
        title: partial.mangaTitle,
        coverUrl: partial.coverUrl,
        status: '',
        type: '',
        isAdult: partial.isAdult,
        source: partial.mangaSource,
        sourceUrl: partial.mangaSourceUrl,
      );
    }
    final chapter = Chapter(
      id: partial.chapterId,
      mangaId: partial.mangaId,
      number: partial.chapterNumber,
      title: partial.chapterTitle,
    );
    final job = _Job(manga, chapter);
    _jobs[chapterId] = job;
    _queue.add(job);
    notifyListeners();
    unawaited(_saveIndex());
    _pump();
    return job.completer.future;
  }

  /// Cancel: stop + delete partial files + remove from the index.
  Future<void> cancelChapter(String chapterId) async {
    await init();
    final job = _jobs[chapterId];
    if (job != null && _queue.remove(job)) {
      _jobs.remove(chapterId);
      await _deleteChapterFiles(chapterId);
      _partial.remove(chapterId);
      _progress.remove(chapterId);
      _errors.remove(chapterId);
      _paused.remove(chapterId);
      await _saveIndex();
      if (!job.completer.isCompleted) job.completer.complete();
      notifyListeners();
      return;
    }
    if (_downloading.contains(chapterId)) {
      _cancelled.add(chapterId);
      // The running job cleans up and completes its own future.
      if (job != null) {
        try {
          await job.completer.future;
        } catch (e) { debugPrint('ignored error: $e'); }
      }
    } else {
      await _deleteChapterFiles(chapterId);
      _partial.remove(chapterId);
      _progress.remove(chapterId);
      _errors.remove(chapterId);
      _paused.remove(chapterId);
      _cancelled.remove(chapterId);
      await _saveIndex();
    }
    notifyListeners();
  }

  Future<void> deleteChapter(String chapterId) async {
    await init();
    if (_downloading.contains(chapterId) || _jobs.containsKey(chapterId)) {
      await cancelChapter(chapterId);
    }
    await _deleteChapterFiles(chapterId);
    final mangaId =
        _chapters[chapterId]?.mangaId ?? _partial[chapterId]?.mangaId;
    _chapters.remove(chapterId);
    _validated.remove(chapterId);
    _partial.remove(chapterId);
    _progress.remove(chapterId);
    _errors.remove(chapterId);
    _paused.remove(chapterId);
    if (mangaId != null) await _pruneSeriesInfo(mangaId);
    await _saveIndex();
    notifyListeners();
  }

  /// Drop persisted series info + cover once a series has no
  /// downloaded or in-flight chapters left, so deleted series do
  /// not leak storage or resurrect in the Downloads list.
  Future<void> _pruneSeriesInfo(String mangaId) async {
    final remaining = _chapters.values.any((c) => c.mangaId == mangaId) ||
        _partial.values.any((p) => p.mangaId == mangaId) ||
        _jobs.values.any((j) => j.manga.id == mangaId);
    if (remaining) return;
    final info = _seriesInfo.remove(mangaId);
    final slug = info?.manga.slug;
    if (slug != null && _root != null) {
      try {
        final cover = _coverFile(slug);
        if (await cover.exists()) await cover.delete();
        final dir = Directory('${_root!.path}/${_safeSlug(slug)}');
        if (await dir.exists() && (await dir.list().isEmpty)) {
          await dir.delete();
        }
      } catch (e) { debugPrint('ignored error: $e'); }
    }
  }

  Future<void> deleteSeries(String mangaId) async {
    await init();
    final ids = _chapters.values
        .where((c) => c.mangaId == mangaId)
        .map((c) => c.chapterId)
        .toList();
    final partialIds = _partial.values
        .where((p) => p.mangaId == mangaId)
        .map((p) => p.chapterId)
        .toList();
    final activeIds = _jobs.values
        .where((j) => j.manga.id == mangaId)
        .map((j) => j.chapter.id)
        .toList();
    for (final id in {...ids, ...partialIds, ...activeIds}) {
      await deleteChapter(id);
    }
    await _pruneSeriesInfo(mangaId);
    await _saveIndex();
    notifyListeners();
  }

  Future<void> deleteAll() async {
    await init();
    final active = _jobs.values.toList();
    for (final job in active) {
      _cancelled.add(job.chapter.id);
    }
    // Queued (not yet started) jobs are dropped; complete their
    // futures so nobody awaits forever.
    final queued = _queue.toList();
    _queue.clear();
    for (final job in queued) {
      _jobs.remove(job.chapter.id);
      if (!job.completer.isCompleted) job.completer.complete();
    }
    for (final job in active) {
      try {
        await job.completer.future;
      } catch (e) { debugPrint('ignored error: $e'); }
    }
    final root = _root;
    if (root != null && await root.exists()) {
      try {
        await for (final e in root.list()) {
          try {
            await e.delete(recursive: true);
          } catch (e) { debugPrint('ignored error: $e'); }
        }
        await root.create(recursive: true);
      } catch (e) { debugPrint('ignored error: $e'); }
    }
    _allPaused = false;
    _wifiBlocked = false;
    _chapters.clear();
    _validated.clear();
    _seriesInfo.clear();
    _partial.clear();
    _progress.clear();
    _errors.clear();
    _paused.clear();
    _cancelled.clear();
    await _saveIndex();
    notifyListeners();
  }
}
