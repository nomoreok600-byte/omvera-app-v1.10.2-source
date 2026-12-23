// Anime watchlist + watch history, partitioned from manga/novels:
// its own preference keys, one entry per series.
//
// v1.9.3 parity: watch statuses (Watching / Plan to Watch /
// Completed / Dropped, mirroring the manga reading statuses),
// per-account storage (guest keeps the legacy keys; a signed-in
// account gets its own, with a one-time copy of the legacy data so
// nothing the user already saved disappears), and a seen-episode
// ledger for new-official-episode notifications.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../cloud_media_sync.dart';
import '../models.dart';
import 'anime_models.dart';

/// Watch statuses (v1.9.3). Canonical stored values mirror the
/// manga reading statuses where they overlap ('complete',
/// 'dropped') so the two systems read the same in storage.
const List<String> kWatchStatuses = [
  'watching',
  'plan',
  'complete',
  'dropped',
];

String normalizeWatchStatus(String? raw) {
  final s = (raw ?? '').trim().toLowerCase();
  switch (s) {
    case 'watching':
    case 'plan':
    case 'complete':
    case 'dropped':
      return s;
    case 'completed':
      return 'complete';
    case 'plan to watch':
    case 'plan-to-watch':
    case 'to watch':
    case 'want to watch':
      return 'plan';
    case 'reading': // manga spelling, if ever cross-written
      return 'watching';
    default:
      return 'watching';
  }
}

String watchStatusLabel(String status) {
  switch (normalizeWatchStatus(status)) {
    case 'plan':
      return 'Plan to Watch';
    case 'complete':
      return 'Completed';
    case 'dropped':
      return 'Dropped';
    case 'watching':
    default:
      return 'Watching';
  }
}

class AnimeHistoryEntry {
  final AnimeTitle title;
  final int? episodeNumber;
  final String youtubeId;
  final String audio;
  final int positionSec;
  final DateTime updatedAt;
  const AnimeHistoryEntry({
    required this.title,
    this.episodeNumber,
    this.youtubeId = '',
    this.audio = 'sub',
    this.positionSec = 0,
    required this.updatedAt,
  });
  Map<String, dynamic> toJson() => {
        'title': title.toJson(),
        'episodeNumber': episodeNumber,
        'youtubeId': youtubeId,
        'audio': audio,
        'positionSec': positionSec,
        'updatedAt': updatedAt.millisecondsSinceEpoch,
      };
  factory AnimeHistoryEntry.fromJson(Map<String, dynamic> j) =>
      AnimeHistoryEntry(
        title: AnimeTitle.fromJson(
            ((j['title'] as Map?) ?? const {}).cast<String, dynamic>()),
        episodeNumber: (j['episodeNumber'] as num?)?.toInt(),
        youtubeId: '${j['youtubeId'] ?? ''}',
        audio: '${j['audio'] ?? 'sub'}',
        positionSec: (j['positionSec'] as num?)?.toInt() ?? 0,
        updatedAt: DateTime.fromMillisecondsSinceEpoch(
            (j['updatedAt'] as num?)?.toInt() ?? 0),
      );
}

class AnimeLibrary extends ChangeNotifier {
  AnimeLibrary._();
  static final AnimeLibrary instance = AnimeLibrary._();

  static const _kWatchlist = 'xcomix_anime_watchlist';
  static const _kHistory = 'xcomix_anime_history';
  static const _kStatuses = 'xcomix_anime_statuses';
  static const _kSeenEpisodes = 'xcomix_anime_seen_episodes';
  static const _kMigratedPrefix = 'xcomix_anime_migrated_';
  static const _kPendingUpsertBm = 'xcomix_anime_pending_bm_up';
  static const _kPendingDeleteBm = 'xcomix_anime_pending_bm_del';
  static const _kPendingUpsertHist = 'xcomix_anime_pending_h_up';
  static const _kPendingDeleteHist = 'xcomix_anime_pending_h_del';

  /// Storage partition: 'guest' uses the legacy keys; any other
  /// account key suffixes every key so accounts never see each
  /// other's anime library (v1.9.3).
  String _account = 'guest';
  String get account => _account;
  String _key(String base) => _account == 'guest' ? base : '${base}_$_account';

  bool _loaded = false;
  final Map<String, AnimeTitle> _watchlist = {};
  final Map<String, String> _statuses = {};
  final Map<String, AnimeHistoryEntry> _history = {};
  final Set<String> _seenEpisodes = {};

  // Offline-safe pending cloud sync queues (per account).
  final Set<String> _pendingUpsertBm = {};
  final Set<String> _pendingDeleteBm = {};
  final Set<String> _pendingUpsertHist = {};
  final Set<String> _pendingDeleteHist = {};
  final Map<String, DateTime> _lastHistPushAt = {};
  final Map<String, int?> _lastHistPushEp = {};

  // Cloud sync hooks attached by AppStore once initialized.
  bool Function()? _isCloudActive;
  Future<void> Function(AnimeTitle title, String status)? _cloudUpsertBookmark;
  Future<void> Function(String animeId)? _cloudRemoveBookmark;
  Future<void> Function(AnimeHistoryEntry entry)? _cloudPushHistory;
  Future<void> Function(String animeId)? _cloudRemoveHistory;
  bool get _canSyncCloud =>
      _account != 'guest' && (_isCloudActive?.call() ?? false);

  void attachCloudSync({
    required bool Function() isActive,
    required Future<void> Function(AnimeTitle title, String status)
        upsertBookmark,
    required Future<void> Function(String animeId) removeBookmark,
    required Future<void> Function(AnimeHistoryEntry entry) pushHistory,
    required Future<void> Function(String animeId) removeHistory,
  }) {
    _isCloudActive = isActive;
    _cloudUpsertBookmark = upsertBookmark;
    _cloudRemoveBookmark = removeBookmark;
    _cloudPushHistory = pushHistory;
    _cloudRemoveHistory = removeHistory;
  }

  List<AnimeTitle> get watchlist => _watchlist.values.toList();

  /// Watchlist entries with their effective status (default
  /// 'watching' for titles saved before statuses existed).
  List<({AnimeTitle title, String status})> get entries => [
        for (final t in _watchlist.values)
          (title: t, status: statusFor(t.id)),
      ];

  List<({AnimeTitle title, String status})> entriesForStatus(
          String status) =>
      status == 'all'
          ? entries
          : entries.where((e) => e.status == status).toList();

  int countForStatus(String status) =>
      status == 'all' ? _watchlist.length : entriesForStatus(status).length;

  List<AnimeHistoryEntry> get history {
    final list = _history.values.toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return list;
  }

  int get watchlistCount => _watchlist.length;
  int get historyCount => _history.length;
  bool isWatchlisted(String id) => _watchlist.containsKey(id);
  String statusFor(String id) => normalizeWatchStatus(_statuses[id]);
  bool hasStatus(String id) => _statuses.containsKey(id);
  AnimeHistoryEntry? historyFor(String id) => _history[id];

  /// Switch the storage partition to [accountKey] ('guest' or the
  /// signed-in user id). First switch to an account copies the
  /// legacy guest data across once, so titles saved before
  /// per-account storage existed are not lost.
  Future<void> bindAccount(String accountKey) async {
    final next = accountKey.isEmpty ? 'guest' : accountKey;
    if (next == _account && _loaded) return;
    _account = next;
    _loaded = false;
    _watchlist.clear();
    _statuses.clear();
    _history.clear();
    _seenEpisodes.clear();
    _pendingUpsertBm.clear();
    _pendingDeleteBm.clear();
    _pendingUpsertHist.clear();
    _pendingDeleteHist.clear();
    _lastHistPushAt.clear();
    _lastHistPushEp.clear();
    if (next != 'guest') {
      try {
        final prefs = await SharedPreferences.getInstance();
        const migratedKey = '${_kMigratedPrefix}once';
        if (!(prefs.getBool(migratedKey) ?? false)) {
          for (final base in [_kWatchlist, _kHistory, _kStatuses]) {
            final legacy = prefs.getString(base);
            if (legacy != null && prefs.getString(_key(base)) == null) {
              await prefs.setString(_key(base), legacy);
            }
          }
          await prefs.setBool(migratedKey, true);
        }
      } catch (e) { debugPrint('ignored error: $e'); }
    }
    await ensureLoaded();
  }

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final wl = prefs.getString(_key(_kWatchlist));
      if (wl != null) {
        for (final t in decodeTitles(wl)) {
          _watchlist[t.id] = t;
        }
      }
      final rawStatuses = prefs.getString(_key(_kStatuses));
      if (rawStatuses != null) {
        final decoded = jsonDecode(rawStatuses);
        if (decoded is Map) {
          decoded.forEach((k, v) {
            _statuses['$k'] = normalizeWatchStatus('$v');
          });
        }
      }
      final hist = prefs.getString(_key(_kHistory));
      if (hist != null) {
        final list = jsonDecode(hist) as List;
        for (final e in list.whereType<Map>()) {
          final entry = AnimeHistoryEntry.fromJson(e.cast<String, dynamic>());
          if (entry.title.id.isNotEmpty) _history[entry.title.id] = entry;
        }
      }
      final seen = prefs.getString(_key(_kSeenEpisodes));
      if (seen != null) {
        final decoded = jsonDecode(seen);
        if (decoded is List) {
          _seenEpisodes.addAll(decoded.map((e) => '$e'));
        }
      }
      _pendingUpsertBm
        ..clear()
        ..addAll(prefs.getStringList(_key(_kPendingUpsertBm)) ?? const []);
      _pendingDeleteBm
        ..clear()
        ..addAll(prefs.getStringList(_key(_kPendingDeleteBm)) ?? const []);
      _pendingUpsertHist
        ..clear()
        ..addAll(prefs.getStringList(_key(_kPendingUpsertHist)) ?? const []);
      _pendingDeleteHist
        ..clear()
        ..addAll(prefs.getStringList(_key(_kPendingDeleteHist)) ?? const []);
    } catch (_) {
      // Corrupt cache must never crash the library.
    }
    notifyListeners();
  }

  Future<void> _save() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_key(_kWatchlist), encodeTitles(watchlist));
      await prefs.setString(_key(_kStatuses), jsonEncode(_statuses));
      await prefs.setString(
          _key(_kHistory), jsonEncode(history.map((e) => e.toJson()).toList()));
      // Bound the seen ledger: notification dedup only needs recent ids.
      final seen = _seenEpisodes.toList();
      await prefs.setString(
          _key(_kSeenEpisodes),
          jsonEncode(
              seen.length > 400 ? seen.sublist(seen.length - 400) : seen));
      await prefs.setStringList(
          _key(_kPendingUpsertBm), _pendingUpsertBm.toList());
      await prefs.setStringList(
          _key(_kPendingDeleteBm), _pendingDeleteBm.toList());
      await prefs.setStringList(
          _key(_kPendingUpsertHist), _pendingUpsertHist.toList());
      await prefs.setStringList(
          _key(_kPendingDeleteHist), _pendingDeleteHist.toList());
    } catch (e) { debugPrint('ignored error: $e'); }
  }

  AnimeTitle _mergeTitle(AnimeTitle local, AnimeTitle remote) {
    // Keep richer local metadata (description/banner/cast/episodes) when
    // merging a compact cloud snapshot.
    if (local.id.isEmpty) return remote;
    return AnimeTitle(
      id: local.id,
      title: local.title.isNotEmpty && local.title != 'Untitled'
          ? local.title
          : remote.title,
      romaji: local.romaji.isNotEmpty ? local.romaji : remote.romaji,
      coverUrl: local.coverUrl.isNotEmpty ? local.coverUrl : remote.coverUrl,
      bannerUrl: local.bannerUrl.isNotEmpty ? local.bannerUrl : remote.bannerUrl,
      description:
          local.description.isNotEmpty ? local.description : remote.description,
      genres: local.genres.isNotEmpty ? local.genres : remote.genres,
      score: local.score ?? remote.score,
      episodes: local.episodes ?? remote.episodes,
      durationMin: local.durationMin ?? remote.durationMin,
      format: local.format.isNotEmpty ? local.format : remote.format,
      season: local.season.isNotEmpty ? local.season : remote.season,
      seasonYear: local.seasonYear ?? remote.seasonYear,
      status: local.status.isNotEmpty ? local.status : remote.status,
      studio: local.studio.isNotEmpty ? local.studio : remote.studio,
      trailerYoutubeId: local.trailerYoutubeId.isNotEmpty
          ? local.trailerYoutubeId
          : remote.trailerYoutubeId,
      streamingEpisodes: local.streamingEpisodes.isNotEmpty
          ? local.streamingEpisodes
          : remote.streamingEpisodes,
      characters:
          local.characters.isNotEmpty ? local.characters : remote.characters,
      cast: local.cast.isNotEmpty ? local.cast : remote.cast,
      related: local.related.isNotEmpty ? local.related : remote.related,
      latestEpisode: local.latestEpisode ?? remote.latestEpisode,
      latestAiredAt: local.latestAiredAt ?? remote.latestAiredAt,
      sourceId: local.sourceId.isNotEmpty ? local.sourceId : remote.sourceId,
      sourceUrl: local.sourceUrl.isNotEmpty ? local.sourceUrl : remote.sourceUrl,
      isAdult: false,
    );
  }

  Future<void> _flushPendingCloudOps() async {
    if (!_canSyncCloud) return;
    bool changed = false;

    for (final id in _pendingDeleteBm.toList()) {
      final fn = _cloudRemoveBookmark;
      if (fn == null) break;
      try {
        await fn(id);
        _pendingDeleteBm.remove(id);
        changed = true;
      } catch (e) { debugPrint('ignored error: $e'); }
    }
    for (final id in _pendingUpsertBm.toList()) {
      final fn = _cloudUpsertBookmark;
      final title = _watchlist[id];
      if (fn == null) break;
      if (title == null) {
        _pendingUpsertBm.remove(id);
        changed = true;
        continue;
      }
      try {
        await fn(title, statusFor(id));
        _pendingUpsertBm.remove(id);
        changed = true;
      } catch (e) { debugPrint('ignored error: $e'); }
    }
    for (final id in _pendingDeleteHist.toList()) {
      final fn = _cloudRemoveHistory;
      if (fn == null) break;
      try {
        await fn(id);
        _pendingDeleteHist.remove(id);
        changed = true;
      } catch (e) { debugPrint('ignored error: $e'); }
    }
    for (final id in _pendingUpsertHist.toList()) {
      final fn = _cloudPushHistory;
      final entry = _history[id];
      if (fn == null) break;
      if (entry == null) {
        _pendingUpsertHist.remove(id);
        changed = true;
        continue;
      }
      try {
        await fn(entry);
        _pendingUpsertHist.remove(id);
        _lastHistPushAt[id] = DateTime.now();
        _lastHistPushEp[id] = entry.episodeNumber;
        changed = true;
      } catch (e) { debugPrint('ignored error: $e'); }
    }
    if (changed) await _save();
  }

  /// Merge a fresh cloud snapshot from AppStore.refreshServerLibrary() into
  /// the signed-in account's anime library, flushing any offline edits first.
  Future<void> applyCloudSnapshot(
    List<LibraryEntry> cloudLibrary,
    List<HistoryEntry> cloudHistory,
  ) async {
    await ensureLoaded();
    if (!_canSyncCloud) return;
    await _flushPendingCloudOps();

    bool changed = false;
    final remoteBmIds = <String>{};
    for (final raw in cloudLibrary) {
      final decoded = decodeAnimeCloudLibraryEntry(raw);
      if (decoded == null) continue;
      final id = decoded.title.id;
      remoteBmIds.add(id);
      if (_pendingDeleteBm.contains(id)) continue;
      final existing = _watchlist[id];
      if (existing == null) {
        _watchlist[id] = decoded.title;
        _statuses[id] = normalizeWatchStatus(decoded.status);
        changed = true;
      } else {
        final merged = _mergeTitle(existing, decoded.title);
        _watchlist[id] = merged;
        if (!_pendingUpsertBm.contains(id) &&
            statusFor(id) != normalizeWatchStatus(decoded.status)) {
          _statuses[id] = normalizeWatchStatus(decoded.status);
          changed = true;
        }
      }
    }

    // Queue any local-only bookmarks (saved before sign-in or while offline)
    // so they upload automatically and stay synced across devices.
    for (final local in _watchlist.values.toList()) {
      if (!remoteBmIds.contains(local.id) &&
          !_pendingDeleteBm.contains(local.id)) {
        _pendingUpsertBm.add(local.id);
      }
    }

    final remoteHistIds = <String>{};
    for (final raw in cloudHistory) {
      final decoded = decodeAnimeCloudHistoryEntry(raw);
      if (decoded == null) continue;
      final id = decoded.title.id;
      remoteHistIds.add(id);
      if (_pendingDeleteHist.contains(id)) continue;
      final existing = _history[id];
      final useRemote = existing == null ||
          decoded.updatedAt.isAfter(existing.updatedAt) ||
          (decoded.updatedAt.isAtSameMomentAs(existing.updatedAt) &&
              decoded.positionSec > existing.positionSec);
      if (decoded.youtubeId.isNotEmpty &&
          _seenEpisodes.add(decoded.youtubeId)) {
        changed = true;
      }
      if (useRemote && !_pendingUpsertHist.contains(id)) {
        _history[id] = AnimeHistoryEntry(
          title: existing != null
              ? _mergeTitle(existing.title, decoded.title)
              : decoded.title,
          episodeNumber: decoded.episodeNumber ?? existing?.episodeNumber,
          youtubeId: decoded.youtubeId.isNotEmpty
              ? decoded.youtubeId
              : (existing?.youtubeId ?? ''),
          audio: decoded.audio.isNotEmpty
              ? decoded.audio
              : (existing?.audio ?? 'sub'),
          positionSec: decoded.positionSec,
          updatedAt: decoded.updatedAt,
        );
        changed = true;
      }
    }

    // Queue any local-only history items for initial upload.
    for (final entry in _history.values.toList()) {
      if (!remoteHistIds.contains(entry.title.id) &&
          !_pendingDeleteHist.contains(entry.title.id)) {
        _pendingUpsertHist.add(entry.title.id);
      }
    }

    if (changed) {
      notifyListeners();
      await _save();
    }
    if (_pendingUpsertBm.isNotEmpty || _pendingUpsertHist.isNotEmpty) {
      unawaited(_flushPendingCloudOps());
    }
  }

  Future<void> _pushBookmarkUpsert(AnimeTitle title, String status) async {
    if (!_canSyncCloud || _cloudUpsertBookmark == null) return;
    try {
      await _cloudUpsertBookmark!(title, status);
      if (_pendingUpsertBm.remove(title.id)) await _save();
    } catch (_) {
      // Keep queued in _pendingUpsertBm for next sync.
    }
  }

  Future<void> _pushBookmarkRemove(String id) async {
    if (!_canSyncCloud || _cloudRemoveBookmark == null) return;
    try {
      await _cloudRemoveBookmark!(id);
      if (_pendingDeleteBm.remove(id)) await _save();
    } catch (_) {
      // Keep queued in _pendingDeleteBm for next sync.
    }
  }

  Future<void> _pushHistoryUpsert(AnimeHistoryEntry entry) async {
    if (!_canSyncCloud || _cloudPushHistory == null) return;
    try {
      await _cloudPushHistory!(entry);
      _lastHistPushAt[entry.title.id] = DateTime.now();
      _lastHistPushEp[entry.title.id] = entry.episodeNumber;
      if (_pendingUpsertHist.remove(entry.title.id)) await _save();
    } catch (_) {
      // Keep queued in _pendingUpsertHist for next sync.
    }
  }

  Future<void> _pushHistoryRemove(String id) async {
    if (!_canSyncCloud || _cloudRemoveHistory == null) return;
    try {
      await _cloudRemoveHistory!(id);
      if (_pendingDeleteHist.remove(id)) await _save();
    } catch (_) {
      // Keep queued in _pendingDeleteHist for next sync.
    }
  }

  Future<bool> toggleWatchlist(AnimeTitle title) async {
    await ensureLoaded();
    if (_watchlist.containsKey(title.id)) {
      _watchlist.remove(title.id);
      _statuses.remove(title.id);
      if (_canSyncCloud) {
        _pendingUpsertBm.remove(title.id);
        _pendingDeleteBm.add(title.id);
      }
      notifyListeners();
      await _save();
      unawaited(_pushBookmarkRemove(title.id));
      return false;
    }
    _watchlist[title.id] = title;
    final st = _statuses.putIfAbsent(title.id, () => 'watching');
    if (_canSyncCloud) {
      _pendingDeleteBm.remove(title.id);
      _pendingUpsertBm.add(title.id);
    }
    notifyListeners();
    await _save();
    unawaited(_pushBookmarkUpsert(title, st));
    return true;
  }

  /// Set the watch status; adds the title to the watchlist when it
  /// is not there yet (picking a status IS bookmarking, like manga).
  Future<void> setStatus(AnimeTitle title, String status) async {
    await ensureLoaded();
    final st = normalizeWatchStatus(status);
    _watchlist[title.id] = title;
    _statuses[title.id] = st;
    if (_canSyncCloud) {
      _pendingDeleteBm.remove(title.id);
      _pendingUpsertBm.add(title.id);
    }
    notifyListeners();
    await _save();
    unawaited(_pushBookmarkUpsert(title, st));
  }

  Future<void> removeBookmark(String id) async {
    await ensureLoaded();
    _watchlist.remove(id);
    _statuses.remove(id);
    if (_canSyncCloud) {
      _pendingUpsertBm.remove(id);
      _pendingDeleteBm.add(id);
    }
    notifyListeners();
    await _save();
    unawaited(_pushBookmarkRemove(id));
  }

  Future<void> recordWatch(
    AnimeTitle title, {
    int? episodeNumber,
    String youtubeId = '',
    String audio = '',
    int positionSec = 0,
  }) async {
    await ensureLoaded();
    final prev = _history[title.id];
    final entry = AnimeHistoryEntry(
      title: title,
      episodeNumber: episodeNumber ?? prev?.episodeNumber,
      youtubeId: youtubeId.isNotEmpty ? youtubeId : (prev?.youtubeId ?? ''),
      audio: audio.isNotEmpty ? audio : (prev?.audio ?? 'sub'),
      positionSec: positionSec,
      updatedAt: DateTime.now(),
    );
    _history[title.id] = entry;
    if (youtubeId.isNotEmpty) _seenEpisodes.add(youtubeId);
    final epChanged = _lastHistPushEp[title.id] != entry.episodeNumber;
    final lastPush = _lastHistPushAt[title.id];
    final shouldPush = _canSyncCloud &&
        (prev == null ||
            epChanged ||
            lastPush == null ||
            DateTime.now().difference(lastPush) >= const Duration(seconds: 30));
    if (shouldPush) {
      _pendingDeleteHist.remove(title.id);
      _pendingUpsertHist.add(title.id);
    } else if (_canSyncCloud && !_pendingDeleteHist.contains(title.id)) {
      _pendingUpsertHist.add(title.id);
    }
    notifyListeners();
    await _save();
    if (shouldPush) {
      unawaited(_pushHistoryUpsert(entry));
    }
  }

  Future<void> removeHistory(String id) async {
    await ensureLoaded();
    _history.remove(id);
    _lastHistPushAt.remove(id);
    _lastHistPushEp.remove(id);
    if (_canSyncCloud) {
      _pendingUpsertHist.remove(id);
      _pendingDeleteHist.add(id);
    }
    notifyListeners();
    await _save();
    unawaited(_pushHistoryRemove(id));
  }

  Future<void> clearHistory() async {
    await ensureLoaded();
    final ids = _history.keys.toList();
    _history.clear();
    _lastHistPushAt.clear();
    _lastHistPushEp.clear();
    if (_canSyncCloud) {
      _pendingUpsertHist.clear();
      _pendingDeleteHist.addAll(ids);
    }
    notifyListeners();
    await _save();
    if (_canSyncCloud && ids.isNotEmpty) {
      unawaited(_flushPendingCloudOps());
    }
  }

  // ---- Watch stats (v1.9.4 library Stats tile) ----

  /// Video/episode keys the user has actually opened (player watched
  /// check). Works for both YouTube IDs and XCOMIX stream watchedKeys.
  bool hasWatchedVideo(String videoOrWatchKey) =>
      videoOrWatchKey.isNotEmpty && _seenEpisodes.contains(videoOrWatchKey);

  /// Distinct logical stats for the library Stats tile — the old
  /// Watching tile duplicated the Watching status chip (user
  /// feedback), so the tile now opens this breakdown instead.
  ({
    int bookmarks,
    int watching,
    int plan,
    int completed,
    int dropped,
    int historySeries,
    int episodesWatched,
  }) get stats {
    var episodes = 0;
    for (final e in _history.values) {
      if (e.episodeNumber != null && e.episodeNumber! > 0) {
        episodes += e.episodeNumber!;
      }
    }
    return (
      bookmarks: watchlistCount,
      watching: countForStatus('watching'),
      plan: countForStatus('plan'),
      completed: countForStatus('complete'),
      dropped: countForStatus('dropped'),
      historySeries: historyCount,
      episodesWatched: episodes,
    );
  }

  // ---- New-episode notification ledger (v1.9.3) ----

  bool hasSeenEpisode(String youtubeId) => _seenEpisodes.contains(youtubeId);
  bool get seenLedgerEmpty => _seenEpisodes.isEmpty;

  /// Mark official episode videos as known without notifying
  /// (first-run baseline, so enabling never floods).
  Future<void> markEpisodesSeen(Iterable<String> youtubeIds) async {
    await ensureLoaded();
    final before = _seenEpisodes.length;
    _seenEpisodes.addAll(youtubeIds.where((id) => id.isNotEmpty));
    if (_seenEpisodes.length != before) await _save();
  }

  @visibleForTesting
  void resetForTest() {
    _loaded = false;
    _account = 'guest';
    _watchlist.clear();
    _statuses.clear();
    _history.clear();
    _seenEpisodes.clear();
    _pendingUpsertBm.clear();
    _pendingDeleteBm.clear();
    _pendingUpsertHist.clear();
    _pendingDeleteHist.clear();
    _lastHistPushAt.clear();
    _lastHistPushEp.clear();
    _isCloudActive = null;
    _cloudUpsertBookmark = null;
    _cloudRemoveBookmark = null;
    _cloudPushHistory = null;
    _cloudRemoveHistory = null;
  }
}

/// Pure new-episode detection for watchlist titles (v1.9.3):
/// given the latest official videos and the seen ledger, returns
/// (title, episode) pairs that are genuinely new. A title only
/// notifies for episodes numbered above anything already seen for
/// it, or — when numbers are unknown — unseen video ids after the
/// baseline exists. First run (empty ledger) returns nothing and
/// the caller baselines instead: never a flood.
List<({AnimeTitle title, AnimeEpisode episode})> detectNewAnimeEpisodes({
  required List<AnimeTitle> watchlist,
  required List<MuseVideo> latestVideos,
  required Set<String> seenYoutubeIds,
  Map<String, int?> historyEpisodeByTitle = const {},
}) {
  if (seenYoutubeIds.isEmpty) return const [];
  final out = <({AnimeTitle title, AnimeEpisode episode})>[];
  for (final title in watchlist) {
    // Highlights/trailers are not new episodes (v1.9.4).
    final matches =
        matchMuseEpisodes(title, latestVideos).where((e) => e.isEpisode);
    for (final ep in matches) {
      if (seenYoutubeIds.contains(ep.youtubeId)) continue;
      final known = historyEpisodeByTitle[title.id];
      if (ep.number != null && known != null && ep.number! <= known) {
        continue;
      }
      out.add((title: title, episode: ep));
      break; // one notification per title per run
    }
  }
  return out;
}
