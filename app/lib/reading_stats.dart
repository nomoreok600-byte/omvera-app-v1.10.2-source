import 'dart:convert';
import 'package:flutter/foundation.dart';

import 'package:shared_preferences/shared_preferences.dart';

/// Local reading statistics (v1.8.3): total reader time, active
/// days (for the streak), and chapters opened — tracked from this
/// build forward. There is no honest way to reconstruct past
/// reading time, so nothing is backfilled or faked; the You screen
/// labels the section accordingly.
///
/// Account safety (v1.8.2 lesson): stats are stored under a key
/// derived from the signed-in account (id, else email, else
/// username); guests share the 'guest' bucket. Switching accounts
/// can never surface another account's numbers.
class ReadingStats {
  final int totalSeconds;
  final Set<String> activeDays; // 'yyyy-mm-dd' local dates
  final Set<String> chapterIds; // unique chapters opened, tracked era
  final DateTime? firstTrackedAt;

  const ReadingStats({
    this.totalSeconds = 0,
    this.activeDays = const {},
    this.chapterIds = const {},
    this.firstTrackedAt,
  });

  int get chaptersTracked => chapterIds.length;

  /// Current streak in days: consecutive active days ending today,
  /// or ending yesterday (today not read yet does not break a
  /// streak until the day is over).
  int streak({DateTime? now}) {
    if (activeDays.isEmpty) return 0;
    final today = _dayOf(now ?? DateTime.now());
    var cursor = today;
    if (!activeDays.contains(_dayKey(cursor))) {
      cursor = cursor.subtract(const Duration(days: 1));
      if (!activeDays.contains(_dayKey(cursor))) return 0;
    }
    var count = 0;
    while (activeDays.contains(_dayKey(cursor))) {
      count++;
      cursor = cursor.subtract(const Duration(days: 1));
    }
    return count;
  }

  static DateTime _dayOf(DateTime t) => DateTime(t.year, t.month, t.day);

  static String _dayKey(DateTime t) =>
      '${t.year.toString().padLeft(4, '0')}-'
      '${t.month.toString().padLeft(2, '0')}-'
      '${t.day.toString().padLeft(2, '0')}';

  Map<String, dynamic> toJson() => {
        'totalSeconds': totalSeconds,
        'activeDays': activeDays.toList()..sort(),
        // Cap the stored id set: the count is what matters, and an
        // unbounded id list would grow prefs forever. Past the cap
        // the count saturates honestly at the cap.
        'chapterIds': chapterIds.take(5000).toList(),
        'firstTrackedAt': firstTrackedAt?.toIso8601String(),
      };

  factory ReadingStats.fromJson(Map<String, dynamic> j) {
    return ReadingStats(
      totalSeconds: (j['totalSeconds'] as num?)?.toInt() ?? 0,
      activeDays: {
        for (final d in (j['activeDays'] as List? ?? const [])) '$d',
      },
      chapterIds: {
        for (final id in (j['chapterIds'] as List? ?? const [])) '$id',
      },
      firstTrackedAt: DateTime.tryParse('${j['firstTrackedAt'] ?? ''}'),
    );
  }

  /// Human total: '45m', '3h 20m', '2d 4h'. Under a minute reads
  /// '<1m' once any time exists, '0m' before that.
  static String formatTotal(int seconds) {
    if (seconds <= 0) return '0m';
    if (seconds < 60) return '<1m';
    final minutes = seconds ~/ 60;
    if (minutes < 60) return '${minutes}m';
    final hours = minutes ~/ 60;
    if (hours < 24) {
      final m = minutes % 60;
      return m == 0 ? '${hours}h' : '${hours}h ${m}m';
    }
    final days = hours ~/ 24;
    final h = hours % 24;
    return h == 0 ? '${days}d' : '${days}d ${h}h';
  }
}

class ReadingStatsStore {
  static const _kPrefix = 'xcomix_reading_stats_v1:';

  /// Storage bucket for the current session. [user] is the store's
  /// user map (null for guests).
  static String accountKey(Map<String, dynamic>? user, bool loggedIn) {
    if (!loggedIn || user == null) return 'guest';
    final id = '${user['id'] ?? ''}'.trim();
    if (id.isNotEmpty && id != 'null') return 'u:$id';
    final email = '${user['email'] ?? ''}'.trim().toLowerCase();
    if (email.isNotEmpty) return 'e:$email';
    final name = '${user['username'] ?? ''}'.trim().toLowerCase();
    if (name.isNotEmpty) return 'n:$name';
    return 'guest';
  }

  static String _key(String accountKey) => '$_kPrefix$accountKey';

  static Future<ReadingStats> load(String accountKey) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key(accountKey));
      if (raw == null || raw.isEmpty) return const ReadingStats();
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return ReadingStats.fromJson(decoded);
      }
    } catch (e) { debugPrint('ignored error: $e'); }
    return const ReadingStats();
  }

  static Future<void> _save(String accountKey, ReadingStats stats) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_key(accountKey), jsonEncode(stats.toJson()));
    } catch (e) { debugPrint('ignored error: $e'); }
  }

  /// Record [seconds] of reader time (and optionally a chapter
  /// open) for [accountKey]. Deltas are capped per call so a
  /// forgotten foreground reader cannot mint hours in one flush;
  /// the reader flushes every few seconds while open.
  static Future<ReadingStats> record(
    String accountKey, {
    int seconds = 0,
    String? chapterId,
    DateTime? now,
  }) async {
    final current = await load(accountKey);
    final at = now ?? DateTime.now();
    final capped = seconds.clamp(0, 600);
    final next = ReadingStats(
      totalSeconds: current.totalSeconds + capped,
      activeDays: {
        ...current.activeDays,
        if (capped > 0 || chapterId != null) ReadingStats._dayKey(at),
      },
      chapterIds: {
        ...current.chapterIds,
        if (chapterId != null && chapterId.isNotEmpty) chapterId,
      },
      firstTrackedAt: current.firstTrackedAt ?? at,
    );
    await _save(accountKey, next);
    return next;
  }
}
