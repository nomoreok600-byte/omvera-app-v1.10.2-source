// Microdrama (Short Drama) Watchlist, Watch History, Likes & Watched Episodes
// (per-account local persistence via SharedPreferences).
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'drama_models.dart';

const List<String> kDramaWatchStatuses = [
  'watching',
  'plan',
  'complete',
  'dropped',
];

String normalizeDramaStatus(String? raw) {
  switch ((raw ?? '').trim().toLowerCase()) {
    case 'plan':
    case 'plan to watch':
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

String dramaStatusLabel(String s) => switch (normalizeDramaStatus(s)) {
      'plan' => 'Plan to Watch',
      'complete' => 'Completed',
      'dropped' => 'Dropped',
      _ => 'Watching',
    };

class DramaHistoryEntry {
  final DramaItem item;
  final int episode;
  final int totalEpisodes;
  final int positionSec;
  final int durationSec;
  final DateTime updatedAt;

  const DramaHistoryEntry({
    required this.item,
    this.episode = 1,
    this.totalEpisodes = 0,
    this.positionSec = 0,
    this.durationSec = 0,
    required this.updatedAt,
  });

  String get epBadge =>
      totalEpisodes > 0 ? 'EP $episode/$totalEpisodes' : 'EP $episode';

  Map<String, dynamic> toJson() => {
        'item': item.toJson(),
        'episode': episode,
        'totalEpisodes': totalEpisodes,
        'positionSec': positionSec,
        'durationSec': durationSec,
        'updatedAt': updatedAt.millisecondsSinceEpoch,
      };

  factory DramaHistoryEntry.fromJson(Map<String, dynamic> j) =>
      DramaHistoryEntry(
        item: DramaItem.fromJson(
            ((j['item'] as Map?) ?? const {}).cast<String, dynamic>()),
        episode: (j['episode'] as num?)?.toInt() ?? 1,
        totalEpisodes: (j['totalEpisodes'] as num?)?.toInt() ?? 0,
        positionSec: (j['positionSec'] as num?)?.toInt() ?? 0,
        durationSec: (j['durationSec'] as num?)?.toInt() ?? 0,
        updatedAt: DateTime.fromMillisecondsSinceEpoch(
            (j['updatedAt'] as num?)?.toInt() ?? 0),
      );
}

class DramaLibrary extends ChangeNotifier {
  DramaLibrary._();
  static final DramaLibrary instance = DramaLibrary._();

  static const _kWatchlist = 'omvera_drama_watchlist_v1';
  static const _kStatuses = 'omvera_drama_statuses_v1';
  static const _kHistory = 'omvera_drama_history_v1';
  static const _kSeenEps = 'omvera_drama_seen_eps_v1';
  static const _kLikes = 'omvera_drama_likes_v1';
  static const _kEpProgress = 'omvera_drama_ep_progress_v1';
  static const _kPlayerPrefs = 'omvera_drama_player_prefs_v1';

  String _account = 'guest';
  String get account => _account;
  String _key(String base) => _account == 'guest' ? base : '${base}_$_account';

  bool _loaded = false;
  final Map<String, DramaItem> _watchlist = {};
  final Map<String, String> _statuses = {};
  final Map<String, DramaHistoryEntry> _history = {};
  final Set<String> _seenEpisodes = {};
  final Set<String> _likes = {};
  // 'slug:epN' -> [positionSec, durationSec]
  final Map<String, List<int>> _epProgress = {};

  Future<void> bindAccount(String accountKey) async {
    final next = accountKey.trim().isEmpty ? 'guest' : accountKey.trim();
    if (_account == next && _loaded) return;
    _account = next;
    _loaded = false;
    await ensureLoaded();
    notifyListeners();
  }

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      _watchlist.clear();
      _statuses.clear();
      _history.clear();
      _seenEpisodes.clear();
      _likes.clear();
      _epProgress.clear();

      final rawBm = prefs.getString(_key(_kWatchlist));
      if (rawBm != null && rawBm.isNotEmpty) {
        final decoded = jsonDecode(rawBm);
        if (decoded is Map) {
          decoded.forEach((k, v) {
            if (v is Map) {
              _watchlist['$k'] = DramaItem.fromJson(v.cast<String, dynamic>());
            }
          });
        }
      }
      final rawSt = prefs.getString(_key(_kStatuses));
      if (rawSt != null && rawSt.isNotEmpty) {
        final decoded = jsonDecode(rawSt);
        if (decoded is Map) {
          decoded
              .forEach((k, v) => _statuses['$k'] = normalizeDramaStatus('$v'));
        }
      }
      final rawH = prefs.getString(_key(_kHistory));
      if (rawH != null && rawH.isNotEmpty) {
        final decoded = jsonDecode(rawH);
        if (decoded is Map) {
          decoded.forEach((k, v) {
            if (v is Map) {
              _history['$k'] =
                  DramaHistoryEntry.fromJson(v.cast<String, dynamic>());
            }
          });
        }
      }
      final rawSeen = prefs.getStringList(_key(_kSeenEps));
      if (rawSeen != null) _seenEpisodes.addAll(rawSeen);
      final rawLikes = prefs.getStringList(_key(_kLikes));
      if (rawLikes != null) _likes.addAll(rawLikes);
      final rawProg = prefs.getString(_key(_kEpProgress));
      if (rawProg != null && rawProg.isNotEmpty) {
        final decoded = jsonDecode(rawProg);
        if (decoded is Map) {
          decoded.forEach((k, v) {
            if (v is List && v.length >= 2) {
              _epProgress['$k'] = [
                (v[0] as num?)?.toInt() ?? 0,
                (v[1] as num?)?.toInt() ?? 0,
              ];
            }
          });
        }
      }
    } catch (e) {
      debugPrint('ignored error: $e');
    }
    notifyListeners();
  }

  Future<void> _save() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _key(_kWatchlist),
        jsonEncode(_watchlist.map((k, v) => MapEntry(k, v.toJson()))),
      );
      await prefs.setString(_key(_kStatuses), jsonEncode(_statuses));
      await prefs.setString(
        _key(_kHistory),
        jsonEncode(_history.map((k, v) => MapEntry(k, v.toJson()))),
      );
      await prefs.setStringList(_key(_kSeenEps), _seenEpisodes.toList());
      await prefs.setStringList(_key(_kLikes), _likes.toList());
      await prefs.setString(_key(_kEpProgress), jsonEncode(_epProgress));
    } catch (e) {
      debugPrint('ignored error: $e');
    }
  }

  bool isBookmarked(String slugOrId) => _watchlist.containsKey(slugOrId);
  String statusOf(String slugOrId) => normalizeDramaStatus(_statuses[slugOrId]);
  bool isLiked(String slugOrId) => _likes.contains(slugOrId);
  bool isEpisodeWatched(String slugOrId, int ep) =>
      _seenEpisodes.contains('$slugOrId:ep$ep');
  DramaHistoryEntry? historyFor(String slugOrId) => _history[slugOrId];

  /// 0..1 watched fraction for one episode (0 when unknown).
  double episodeProgress(String slugOrId, int ep) {
    final v = _epProgress['$slugOrId:ep$ep'];
    if (v == null || v.length < 2 || v[1] <= 0) {
      final h = _history[slugOrId];
      if (h != null && h.episode == ep && h.durationSec > 0) {
        return (h.positionSec / h.durationSec).clamp(0.0, 1.0);
      }
      return isEpisodeWatched(slugOrId, ep) ? 1.0 : 0.0;
    }
    return (v[0] / v[1]).clamp(0.0, 1.0);
  }

  int watchedEpisodeCount(String slugOrId) =>
      _seenEpisodes.where((e) => e.startsWith('$slugOrId:ep')).length;

  // Player preferences (autoplay-next, speed, fit, mute) — local, guest-safe.
  Future<({bool autoNext, double speed, String fit, bool muted})>
      loadPlayerPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_kPlayerPrefs);
      if (raw != null && raw.isNotEmpty) {
        final j = jsonDecode(raw);
        if (j is Map) {
          return (
            autoNext: j['autoNext'] != false,
            speed: (j['speed'] as num?)?.toDouble() ?? 1.0,
            fit: '${j['fit'] ?? 'cover'}' == 'contain' ? 'contain' : 'cover',
            muted: j['muted'] == true,
          );
        }
      }
    } catch (e) {
      debugPrint('ignored error: $e');
    }
    return (autoNext: true, speed: 1.0, fit: 'cover', muted: false);
  }

  Future<void> savePlayerPrefs({
    required bool autoNext,
    required double speed,
    required String fit,
    required bool muted,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _kPlayerPrefs,
        jsonEncode({
          'autoNext': autoNext,
          'speed': speed,
          'fit': fit,
          'muted': muted,
        }),
      );
    } catch (e) {
      debugPrint('ignored error: $e');
    }
  }

  List<DramaItem> get sortedWatchlist =>
      _watchlist.values.toList(growable: false);

  List<DramaItem> watchlistByStatus(String status) {
    final norm = normalizeDramaStatus(status);
    return _watchlist.entries
        .where((e) => statusOf(e.key) == norm)
        .map((e) => e.value)
        .toList(growable: false);
  }

  /// Distinct logical stats for the library Stats tile, same shape
  /// as AnimeLibrary.stats / MovieLibrary.stats.
  ({
    int bookmarks,
    int watching,
    int plan,
    int completed,
    int dropped,
    int historySeries,
    int episodesWatched,
  }) get stats => (
        bookmarks: _watchlist.length,
        watching: watchlistByStatus('watching').length,
        plan: watchlistByStatus('plan').length,
        completed: watchlistByStatus('complete').length,
        dropped: watchlistByStatus('dropped').length,
        historySeries: _history.length,
        episodesWatched: _seenEpisodes.length,
      );

  List<DramaHistoryEntry> get sortedHistory {
    final list = _history.values.toList();
    list.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return list;
  }

  Future<void> toggleBookmark(DramaItem item,
      {String status = 'watching'}) async {
    await ensureLoaded();
    final key = item.slug.isNotEmpty ? item.slug : item.id;
    if (_watchlist.containsKey(key)) {
      _watchlist.remove(key);
      _statuses.remove(key);
    } else {
      _watchlist[key] = item;
      _statuses[key] = normalizeDramaStatus(status);
    }
    notifyListeners();
    unawaited(_save());
  }

  Future<void> setStatus(DramaItem item, String status) async {
    await ensureLoaded();
    final key = item.slug.isNotEmpty ? item.slug : item.id;
    _watchlist[key] = item;
    _statuses[key] = normalizeDramaStatus(status);
    notifyListeners();
    unawaited(_save());
  }

  Future<void> toggleLike(DramaItem item) async {
    await ensureLoaded();
    final key = item.slug.isNotEmpty ? item.slug : item.id;
    if (_likes.contains(key)) {
      _likes.remove(key);
    } else {
      _likes.add(key);
    }
    notifyListeners();
    unawaited(_save());
  }

  Future<void> recordWatch(
    DramaItem item, {
    required int episode,
    int totalEpisodes = 0,
    int positionSec = 0,
    int durationSec = 0,
  }) async {
    await ensureLoaded();
    final key = item.slug.isNotEmpty ? item.slug : item.id;
    if (key.isEmpty) return;
    // A bare "opened episode" record (position 0) must not wipe a saved
    // resume point for the same episode.
    final prev = _history[key];
    final keepPos = positionSec <= 0 &&
        prev != null &&
        prev.episode == episode &&
        prev.positionSec > 0;
    final effPos = keepPos ? prev.positionSec : positionSec;
    final effDur = durationSec > 0
        ? durationSec
        : (keepPos ? prev.durationSec : durationSec);
    if (effPos > 0 && effDur > 0) {
      _epProgress['$key:ep$episode'] = [effPos, effDur];
    }
    _history[key] = DramaHistoryEntry(
      item: item,
      episode: episode,
      totalEpisodes: totalEpisodes > 0 ? totalEpisodes : item.episodeCountHint,
      positionSec: effPos,
      durationSec: effDur,
      updatedAt: DateTime.now(),
    );
    _seenEpisodes.add('$key:ep$episode');
    if (_history.length > 150) {
      final sorted = sortedHistory;
      final drop = sorted.sublist(150);
      for (final d in drop) {
        _history.remove(d.item.slug.isNotEmpty ? d.item.slug : d.item.id);
      }
    }
    notifyListeners();
    unawaited(_save());
  }

  Future<void> removeHistory(String slugOrId) async {
    await ensureLoaded();
    if (_history.remove(slugOrId) != null) {
      notifyListeners();
      unawaited(_save());
    }
  }

  Future<void> clearHistory() async {
    await ensureLoaded();
    _history.clear();
    notifyListeners();
    unawaited(_save());
  }

  Future<void> removeBookmark(String slugOrId) async {
    await ensureLoaded();
    if (_watchlist.remove(slugOrId) != null) {
      _statuses.remove(slugOrId);
      notifyListeners();
      unawaited(_save());
    }
  }

  Future<void> clearWatchlist() async {
    await ensureLoaded();
    _watchlist.clear();
    _statuses.clear();
    notifyListeners();
    unawaited(_save());
  }

  /// Undo support for history removal.
  Future<void> restoreHistory(DramaHistoryEntry entry) async {
    await ensureLoaded();
    final key = entry.item.slug.isNotEmpty ? entry.item.slug : entry.item.id;
    if (key.isEmpty) return;
    _history[key] = entry;
    notifyListeners();
    unawaited(_save());
  }
}
