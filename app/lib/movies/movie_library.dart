// Movies & TV Watchlist + Continue Watching + Watched Episode Ledger
// (per-account local storage).
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../cloud_media_sync.dart';
import '../models.dart';
import 'movie_models.dart';

const List<String> kMovieWatchStatuses = [
  'watching',
  'plan',
  'complete',
  'dropped',
];

String normalizeMovieWatchStatus(String? raw) {
  switch ((raw ?? '').trim().toLowerCase()) {
    case 'plan':
    case 'plan to watch':
    case 'plan-to-watch':
    case 'to watch':
      return 'plan';
    case 'complete':
    case 'completed':
      return 'complete';
    case 'dropped':
      return 'dropped';
    default:
      return 'watching';
  }
}

String movieStatusLabel(String s) => switch (normalizeMovieWatchStatus(s)) {
      'plan' => 'Plan to Watch',
      'complete' => 'Completed',
      'dropped' => 'Dropped',
      _ => 'Watching',
    };

class MovieHistoryEntry {
  final MovieItem item;
  final int season;
  final int episode;
  final String serverName;
  final int positionSec;
  final int durationSec;
  final DateTime updatedAt;

  const MovieHistoryEntry({
    required this.item,
    this.season = 1,
    this.episode = 1,
    this.serverName = '',
    this.positionSec = 0,
    this.durationSec = 0,
    required this.updatedAt,
  });

  String get epBadge =>
      'S${season.toString().padLeft(2, '0')}E${episode.toString().padLeft(2, '0')}';

  Map<String, dynamic> toJson() => {
        'item': item.toJson(),
        'season': season,
        'episode': episode,
        'serverName': serverName,
        'positionSec': positionSec,
        'durationSec': durationSec,
        'updatedAt': updatedAt.millisecondsSinceEpoch,
      };

  factory MovieHistoryEntry.fromJson(Map<String, dynamic> j) =>
      MovieHistoryEntry(
        item: MovieItem.fromJson(
            ((j['item'] as Map?) ?? const {}).cast<String, dynamic>()),
        season: (j['season'] as num?)?.toInt() ?? 1,
        episode: (j['episode'] as num?)?.toInt() ?? 1,
        serverName: '${j['serverName'] ?? ''}',
        positionSec: (j['positionSec'] as num?)?.toInt() ?? 0,
        durationSec: (j['durationSec'] as num?)?.toInt() ?? 0,
        updatedAt: DateTime.fromMillisecondsSinceEpoch(
            (j['updatedAt'] as num?)?.toInt() ?? 0),
      );
}

class MovieLibrary extends ChangeNotifier {
  MovieLibrary._();
  static final MovieLibrary instance = MovieLibrary._();

  static const _kWatchlist = 'xcomix_movies_watchlist_v1';
  static const _kStatuses = 'xcomix_movies_statuses_v1';
  static const _kHistory = 'xcomix_movies_history_v1';
  static const _kSeenEps = 'xcomix_movies_seen_eps_v1';
  static const _kMigratedPrefix = 'xcomix_movies_migrated_';
  static const _kPendingUpsertBm = 'xcomix_movies_pending_bm_up';
  static const _kPendingDeleteBm = 'xcomix_movies_pending_bm_del';
  static const _kPendingUpsertHist = 'xcomix_movies_pending_h_up';
  static const _kPendingDeleteHist = 'xcomix_movies_pending_h_del';

  String _account = 'guest';
  String get account => _account;
  String _key(String base) => _account == 'guest' ? base : '${base}_$_account';

  bool _loaded = false;
  final Map<String, MovieItem> _watchlist = {};
  final Map<String, String> _statuses = {};
  final Map<String, MovieHistoryEntry> _history = {};
  final Set<String> _seenEpisodes = {};

  // Offline-safe pending cloud sync queues (per account).
  final Set<String> _pendingUpsertBm = {};
  final Set<String> _pendingDeleteBm = {};
  final Set<String> _pendingUpsertHist = {};
  final Set<String> _pendingDeleteHist = {};
  final Map<String, DateTime> _lastHistPushAt = {};
  final Map<String, String> _lastHistPushEp = {};

  // Cloud sync hooks attached by AppStore once initialized.
  bool Function()? _isCloudActive;
  Future<void> Function(MovieItem item, String status)? _cloudUpsertBookmark;
  Future<void> Function(String movieId)? _cloudRemoveBookmark;
  Future<void> Function(MovieHistoryEntry entry)? _cloudPushHistory;
  Future<void> Function(String movieId)? _cloudRemoveHistory;
  bool get _canSyncCloud =>
      _account != 'guest' && (_isCloudActive?.call() ?? false);

  void attachCloudSync({
    required bool Function() isActive,
    required Future<void> Function(MovieItem item, String status) upsertBookmark,
    required Future<void> Function(String movieId) removeBookmark,
    required Future<void> Function(MovieHistoryEntry entry) pushHistory,
    required Future<void> Function(String movieId) removeHistory,
  }) {
    _isCloudActive = isActive;
    _cloudUpsertBookmark = upsertBookmark;
    _cloudRemoveBookmark = removeBookmark;
    _cloudPushHistory = pushHistory;
    _cloudRemoveHistory = removeHistory;
  }

  List<MovieItem> get watchlist => _watchlist.values.toList();
  int get watchlistCount => _watchlist.length;
  int get historyCount => _history.length;
  int get totalWatchedEpisodes => _seenEpisodes.length;
  bool isWatchlisted(String id) => _watchlist.containsKey(id);
  String statusFor(String id) => normalizeMovieWatchStatus(_statuses[id]);
  bool hasStatus(String id) => _statuses.containsKey(id);
  MovieHistoryEntry? historyFor(String id) => _history[id];

  List<({MovieItem item, String status})> get entries => [
        for (final item in _watchlist.values)
          (item: item, status: statusFor(item.id)),
      ];

  List<({MovieItem item, String status})> entriesForStatus(String status) =>
      status == 'all'
          ? entries
          : entries.where((e) => e.status == status).toList();

  ({
    int bookmarks,
    int watching,
    int plan,
    int completed,
    int dropped,
    int historySeries,
    int episodesWatched,
  }) get stats => (
        bookmarks: watchlistCount,
        watching: countForStatus('watching'),
        plan: countForStatus('plan'),
        completed: countForStatus('complete'),
        dropped: countForStatus('dropped'),
        historySeries: historyCount,
        episodesWatched: totalWatchedEpisodes,
      );

  String _epKey(String id, int season, int episode) => '$id:$season:$episode';

  bool isEpisodeWatched(String id, int season, int episode) =>
      _seenEpisodes.contains(_epKey(id, season, episode));

  int watchedCountFor(String id) {
    final prefix = '$id:';
    var n = 0;
    for (final k in _seenEpisodes) {
      if (k.startsWith(prefix)) n++;
    }
    return n;
  }

  List<MovieHistoryEntry> get history {
    final list = _history.values.toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return list;
  }

  List<MovieItem> itemsForStatus(String status) => status == 'all'
      ? watchlist
      : _watchlist.values.where((e) => statusFor(e.id) == status).toList();

  int countForStatus(String status) =>
      status == 'all' ? _watchlist.length : itemsForStatus(status).length;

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
    // One-time copy of pre-login guest data so signing in never hides titles
    // saved before per-account storage / cloud sync existed.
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
          final legacySeen = prefs.getStringList(_kSeenEps);
          if (legacySeen != null && prefs.getStringList(_key(_kSeenEps)) == null) {
            await prefs.setStringList(_key(_kSeenEps), legacySeen);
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
      if (wl != null && wl.isNotEmpty) {
        for (final item in decodeMovieItems(wl)) {
          _watchlist[item.id] = item;
        }
      }
      final st = prefs.getString(_key(_kStatuses));
      if (st != null && st.isNotEmpty) {
        final decoded = jsonDecode(st);
        if (decoded is Map) {
          decoded.forEach(
              (k, v) => _statuses['$k'] = normalizeMovieWatchStatus('$v'));
        }
      }
      final h = prefs.getString(_key(_kHistory));
      if (h != null && h.isNotEmpty) {
        final decoded = jsonDecode(h);
        if (decoded is List) {
          for (final raw in decoded.whereType<Map>()) {
            final entry =
                MovieHistoryEntry.fromJson(raw.cast<String, dynamic>());
            if (entry.item.id.isNotEmpty) _history[entry.item.id] = entry;
          }
        }
      }
      final seen = prefs.getStringList(_key(_kSeenEps));
      if (seen != null) {
        _seenEpisodes.addAll(seen);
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
    } catch (e) { debugPrint('ignored error: $e'); }
    notifyListeners();
  }

  Future<void> _save() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_key(_kWatchlist), encodeMovieItems(watchlist));
      await prefs.setString(_key(_kStatuses), jsonEncode(_statuses));
      await prefs.setString(
        _key(_kHistory),
        jsonEncode(history.map((e) => e.toJson()).toList()),
      );
      await prefs.setStringList(_key(_kSeenEps), _seenEpisodes.toList());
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

  MovieItem _mergeItem(MovieItem local, MovieItem remote) {
    // Keep richer local metadata (banner/plot/cast/episodes) when merging a
    // compact cloud record.
    if (local.id.isEmpty) return remote;
    return local.copyWith(
      bannerUrl: local.bannerUrl.isNotEmpty ? local.bannerUrl : remote.bannerUrl,
      year: local.year.isNotEmpty ? local.year : remote.year,
      rating: local.rating.isNotEmpty ? local.rating : remote.rating,
      tmdbId: local.tmdbId.isNotEmpty ? local.tmdbId : remote.tmdbId,
      status: local.status.isNotEmpty ? local.status : remote.status,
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
      final item = _watchlist[id];
      if (fn == null) break;
      if (item == null) {
        _pendingUpsertBm.remove(id);
        changed = true;
        continue;
      }
      try {
        await fn(item, statusFor(id));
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
        _lastHistPushEp[id] = '${entry.season}:${entry.episode}';
        changed = true;
      } catch (e) { debugPrint('ignored error: $e'); }
    }
    if (changed) await _save();
  }

  /// Merge a fresh cloud snapshot from AppStore.refreshServerLibrary() into
  /// the signed-in account's movie & TV library, flushing offline edits first.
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
      final decoded = decodeMovieCloudLibraryEntry(raw);
      if (decoded == null) continue;
      final id = decoded.item.id;
      remoteBmIds.add(id);
      if (_pendingDeleteBm.contains(id)) continue;
      final existing = _watchlist[id];
      if (existing == null) {
        _watchlist[id] = decoded.item;
        _statuses[id] = normalizeMovieWatchStatus(decoded.status);
        changed = true;
      } else {
        _watchlist[id] = _mergeItem(existing, decoded.item);
        if (!_pendingUpsertBm.contains(id) &&
            statusFor(id) != normalizeMovieWatchStatus(decoded.status)) {
          _statuses[id] = normalizeMovieWatchStatus(decoded.status);
          changed = true;
        }
      }
    }

    for (final local in _watchlist.values.toList()) {
      if (!remoteBmIds.contains(local.id) &&
          !_pendingDeleteBm.contains(local.id)) {
        _pendingUpsertBm.add(local.id);
      }
    }

    final remoteHistIds = <String>{};
    for (final raw in cloudHistory) {
      final decoded = decodeMovieCloudHistoryEntry(raw);
      if (decoded == null) continue;
      final id = decoded.item.id;
      remoteHistIds.add(id);
      if (_pendingDeleteHist.contains(id)) continue;
      final existing = _history[id];
      final useRemote = existing == null ||
          decoded.updatedAt.isAfter(existing.updatedAt) ||
          (decoded.updatedAt.isAtSameMomentAs(existing.updatedAt) &&
              decoded.positionSec > existing.positionSec);
      if (_seenEpisodes.add(_epKey(id, decoded.season, decoded.episode))) {
        changed = true;
      }
      if (useRemote && !_pendingUpsertHist.contains(id)) {
        _history[id] = MovieHistoryEntry(
          item: existing != null
              ? _mergeItem(existing.item, decoded.item)
              : decoded.item,
          season: decoded.season,
          episode: decoded.episode,
          serverName: decoded.serverName.isNotEmpty
              ? decoded.serverName
              : (existing?.serverName ?? ''),
          positionSec: decoded.positionSec,
          durationSec: decoded.durationSec > 0
              ? decoded.durationSec
              : (existing?.durationSec ?? 0),
          updatedAt: decoded.updatedAt,
        );
        changed = true;
      }
    }

    for (final entry in _history.values.toList()) {
      if (!remoteHistIds.contains(entry.item.id) &&
          !_pendingDeleteHist.contains(entry.item.id)) {
        _pendingUpsertHist.add(entry.item.id);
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

  Future<void> _pushBookmarkUpsert(MovieItem item, String status) async {
    if (!_canSyncCloud || _cloudUpsertBookmark == null) return;
    try {
      await _cloudUpsertBookmark!(item, status);
      if (_pendingUpsertBm.remove(item.id)) await _save();
    } catch (e) { debugPrint('ignored error: $e'); }
  }

  Future<void> _pushBookmarkRemove(String id) async {
    if (!_canSyncCloud || _cloudRemoveBookmark == null) return;
    try {
      await _cloudRemoveBookmark!(id);
      if (_pendingDeleteBm.remove(id)) await _save();
    } catch (e) { debugPrint('ignored error: $e'); }
  }

  Future<void> _pushHistoryUpsert(MovieHistoryEntry entry) async {
    if (!_canSyncCloud || _cloudPushHistory == null) return;
    try {
      await _cloudPushHistory!(entry);
      _lastHistPushAt[entry.item.id] = DateTime.now();
      _lastHistPushEp[entry.item.id] = '${entry.season}:${entry.episode}';
      if (_pendingUpsertHist.remove(entry.item.id)) await _save();
    } catch (e) { debugPrint('ignored error: $e'); }
  }

  Future<void> _pushHistoryRemove(String id) async {
    if (!_canSyncCloud || _cloudRemoveHistory == null) return;
    try {
      await _cloudRemoveHistory!(id);
      if (_pendingDeleteHist.remove(id)) await _save();
    } catch (e) { debugPrint('ignored error: $e'); }
  }

  Future<bool> toggleWatchlist(MovieItem item) async {
    await ensureLoaded();
    if (_watchlist.containsKey(item.id)) {
      _watchlist.remove(item.id);
      _statuses.remove(item.id);
      if (_canSyncCloud) {
        _pendingUpsertBm.remove(item.id);
        _pendingDeleteBm.add(item.id);
      }
      notifyListeners();
      await _save();
      unawaited(_pushBookmarkRemove(item.id));
      return false;
    }
    _watchlist[item.id] = item;
    final st = _statuses.putIfAbsent(item.id, () => 'watching');
    if (_canSyncCloud) {
      _pendingDeleteBm.remove(item.id);
      _pendingUpsertBm.add(item.id);
    }
    notifyListeners();
    await _save();
    unawaited(_pushBookmarkUpsert(item, st));
    return true;
  }

  Future<void> setStatus(MovieItem item, String status) async {
    await ensureLoaded();
    final st = normalizeMovieWatchStatus(status);
    _watchlist[item.id] = item;
    _statuses[item.id] = st;
    if (_canSyncCloud) {
      _pendingDeleteBm.remove(item.id);
      _pendingUpsertBm.add(item.id);
    }
    notifyListeners();
    await _save();
    unawaited(_pushBookmarkUpsert(item, st));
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

  Future<void> toggleEpisodeWatched(String id, int season, int episode) async {
    await ensureLoaded();
    final key = _epKey(id, season, episode);
    if (!_seenEpisodes.remove(key)) {
      _seenEpisodes.add(key);
    }
    notifyListeners();
    await _save();
  }

  Future<void> markEpisodeWatched(String id, int season, int episode) async {
    await ensureLoaded();
    if (_seenEpisodes.add(_epKey(id, season, episode))) {
      notifyListeners();
      await _save();
    }
  }

  Future<void> recordWatch(
    MovieItem item, {
    int season = 1,
    int episode = 1,
    String serverName = '',
    int positionSec = 0,
    int durationSec = 0,
  }) async {
    await ensureLoaded();
    final prev = _history[item.id];
    final entry = MovieHistoryEntry(
      item: item,
      season: season,
      episode: episode,
      serverName: serverName,
      positionSec: positionSec,
      durationSec: durationSec,
      updatedAt: DateTime.now(),
    );
    _history[item.id] = entry;
    _seenEpisodes.add(_epKey(item.id, season, episode));
    final epToken = '$season:$episode';
    final epChanged = _lastHistPushEp[item.id] != epToken;
    final lastPush = _lastHistPushAt[item.id];
    final shouldPush = _canSyncCloud &&
        (prev == null ||
            epChanged ||
            lastPush == null ||
            DateTime.now().difference(lastPush) >= const Duration(seconds: 30));
    if (shouldPush) {
      _pendingDeleteHist.remove(item.id);
      _pendingUpsertHist.add(item.id);
    } else if (_canSyncCloud && !_pendingDeleteHist.contains(item.id)) {
      _pendingUpsertHist.add(item.id);
    }
    notifyListeners();
    await _save();
    if (shouldPush) {
      unawaited(_pushHistoryUpsert(entry));
    }
  }

  Future<void> removeHistory(String id) async {
    await ensureLoaded();
    if (_history.remove(id) != null) {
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
