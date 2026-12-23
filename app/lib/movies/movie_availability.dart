// Real Per-Title Server Availability & Audio Language Verifier.
// Checks enabled servers with lightweight HTTP requests (zero script tampering,
// zero protection bypassing) to detect which servers actually host a given
// movie/episode, measure live latency, and read publicly exposed language/quality
// metadata (e.g. HDPlay4u's window.__PA_PLAY__ streams[].languages) so audio
// switching only targets real, verified tracks.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'movie_models.dart';

class MovieLanguageTrack {
  final String code; // ISO code, e.g. 'en', 'hi', 'ta', 'te'
  final String name; // Display label, e.g. 'English', 'Hindi'

  const MovieLanguageTrack({required this.code, required this.name});

  @override
  bool operator ==(Object other) =>
      other is MovieLanguageTrack &&
      other.code.toLowerCase() == code.toLowerCase();

  @override
  int get hashCode => code.toLowerCase().hashCode;
}

enum MovieServerStatus {
  unknown,
  checking,
  verified, // HTTP 200 with confirmed title/language metadata
  available, // HTTP 200 reachable embed page
  blocked, // HTTP 403/503 (Cloudflare/bot check; may still work in WebView)
  missing, // HTTP 404/410/502 or confirmed missing title
  error, // Timeout or network failure
}

class MovieServerCheckResult {
  final String sourceId;
  final MovieServerStatus status;
  final int? latencyMs;
  final List<MovieLanguageTrack> languages;
  final List<String> qualities;
  final String note;
  final DateTime checkedAt;

  const MovieServerCheckResult({
    required this.sourceId,
    required this.status,
    this.latencyMs,
    this.languages = const [],
    this.qualities = const [],
    this.note = '',
    required this.checkedAt,
  });

  bool get isPlayable =>
      status == MovieServerStatus.verified ||
      status == MovieServerStatus.available ||
      status == MovieServerStatus.blocked ||
      status == MovieServerStatus.unknown;

  bool get isConfirmedMissing => status == MovieServerStatus.missing;

  bool hasLanguage(String code) {
    final target = code.trim().toLowerCase();
    if (target.isEmpty) return false;
    return languages.any((l) =>
        l.code.toLowerCase() == target || l.name.toLowerCase() == target);
  }

  String get shortLangSummary {
    if (languages.isEmpty) return '';
    return languages
        .take(5)
        .map((l) => l.code.isNotEmpty
            ? l.code.toUpperCase()
            : l.name.substring(0, l.name.length >= 2 ? 2 : 1).toUpperCase())
        .join('/');
  }
}

/// Appends documented public query parameters (language, quality, subtitle)
/// for providers that natively accept them via URLSearchParams.
/// NOTE: Never passes `autoplay=1` on HDPlay4u because HDPlay4u forces muted=1
/// when autoplay is set.
String applyMoviePlayerParams(
  String baseUrl, {
  required String sourceId,
  String? langCode,
  String? quality,
  String? subCode,
}) {
  final uri = Uri.tryParse(baseUrl);
  if (uri == null) return baseUrl;
  final params = Map<String, String>.from(uri.queryParameters);
  var changed = false;

  if (sourceId == 'hdplay4u') {
    if (langCode != null && langCode.trim().isNotEmpty) {
      params['lang'] = langCode.trim().toLowerCase();
      changed = true;
    }
    if (quality != null &&
        quality.trim().isNotEmpty &&
        quality.toLowerCase() != 'auto') {
      params['quality'] = quality.trim().toLowerCase();
      changed = true;
    }
    if (subCode != null && subCode.trim().isNotEmpty) {
      params['sub'] = subCode.trim().toLowerCase();
      changed = true;
    }
  } else if (sourceId == 'vidfast' &&
      subCode != null &&
      subCode.trim().isNotEmpty &&
      subCode.toLowerCase() != 'off') {
    params['sub'] = subCode.trim().toLowerCase();
    changed = true;
  }

  if (!changed) return baseUrl;
  return uri.replace(queryParameters: params).toString();
}

class MovieAvailabilityChecker extends ChangeNotifier {
  MovieAvailabilityChecker._();
  static final MovieAvailabilityChecker instance = MovieAvailabilityChecker._();

  static const String _ua =
      'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36';

  final Map<String, Map<String, MovieServerCheckResult>> _cache = {};
  final Set<String> _inFlightKeys = {};

  String cacheKey(String itemId, int season, int episode) =>
      '$itemId:s$season:e$episode';

  bool isChecking(String itemId, int season, int episode) =>
      _inFlightKeys.contains(cacheKey(itemId, season, episode));

  Map<String, MovieServerCheckResult> resultsFor(
    String itemId,
    int season,
    int episode,
  ) =>
      Map.unmodifiable(_cache[cacheKey(itemId, season, episode)] ?? const {});

  MovieServerCheckResult? resultFor(
    String itemId,
    int season,
    int episode,
    String sourceId,
  ) =>
      _cache[cacheKey(itemId, season, episode)]?[sourceId];

  /// Returns all verified audio language tracks across probed servers for this
  /// exact movie/episode (deduplicated, English/Hindi surfaced first).
  List<MovieLanguageTrack> verifiedLanguagesFor(
    String itemId,
    int season,
    int episode,
  ) {
    final map = _cache[cacheKey(itemId, season, episode)];
    if (map == null || map.isEmpty) return const [];
    final seen = <String>{};
    final out = <MovieLanguageTrack>[];
    for (final r in map.values) {
      if (r.status != MovieServerStatus.verified) continue;
      for (final l in r.languages) {
        final k = l.code.toLowerCase();
        if (k.isNotEmpty && seen.add(k)) {
          out.add(l);
        }
      }
    }
    int langRank(String c) {
      switch (c.toLowerCase()) {
        case 'hi':
          return 0;
        case 'en':
          return 1;
        case 'ta':
          return 2;
        case 'te':
          return 3;
        case 'kn':
          return 4;
        case 'ml':
          return 5;
        case 'mr':
          return 6;
        case 'bn':
          return 7;
        default:
          return 20;
      }
    }

    out.sort((a, b) => langRank(a.code).compareTo(langRank(b.code)));
    return out;
  }

  /// Returns verified quality options (e.g. `['1080p', '720p', '480p']`) for a
  /// specific server when publicly exposed.
  List<String> qualitiesFor(
    String itemId,
    int season,
    int episode,
    String sourceId,
  ) =>
      _cache[cacheKey(itemId, season, episode)]?[sourceId]?.qualities ??
      const [];

  Future<MovieServerCheckResult> checkSingle(
    MovieItem item,
    MovieStreamSource stream, {
    int season = 1,
    int episode = 1,
    http.Client? client,
  }) async {
    final ownsClient = client == null;
    final httpClient = client ?? http.Client();
    final key = cacheKey(item.id, season, episode);
    try {
      final res = await _probeOne(httpClient, item, stream);
      final bucket = _cache.putIfAbsent(key, () => {});
      bucket[stream.sourceId] = res;
      notifyListeners();
      return res;
    } finally {
      if (ownsClient) httpClient.close();
    }
  }

  Future<Map<String, MovieServerCheckResult>> probeAll(
    MovieItem item,
    List<MovieStreamSource> streams, {
    int season = 1,
    int episode = 1,
    bool force = false,
    http.Client? client,
  }) async {
    final key = cacheKey(item.id, season, episode);
    if (!force) {
      final existing = _cache[key];
      if (existing != null && existing.length >= streams.length) {
        return Map.unmodifiable(existing);
      }
    }
    if (_inFlightKeys.contains(key)) {
      return resultsFor(item.id, season, episode);
    }

    _inFlightKeys.add(key);
    final bucket = _cache.putIfAbsent(key, () => {});
    if (force) bucket.clear();
    notifyListeners();

    final ownsClient = client == null;
    final httpClient = client ?? http.Client();
    const batchSize = 10;
    try {
      for (var i = 0; i < streams.length; i += batchSize) {
        final batch = streams.skip(i).take(batchSize).toList();
        await Future.wait(batch.map((stream) async {
          if (!force && bucket.containsKey(stream.sourceId)) return;
          bucket[stream.sourceId] = await _probeOne(httpClient, item, stream);
        }));
        notifyListeners();
      }
    } finally {
      if (ownsClient) httpClient.close();
      _inFlightKeys.remove(key);
      notifyListeners();
    }
    return Map.unmodifiable(bucket);
  }

  Future<MovieServerCheckResult> _probeOne(
    http.Client client,
    MovieItem item,
    MovieStreamSource stream,
  ) async {
    if (stream.sourceId == 'cinesrc' && item.tmdbId.trim().isEmpty) {
      return MovieServerCheckResult(
        sourceId: stream.sourceId,
        status: MovieServerStatus.missing,
        note: 'TMDB ID unavailable',
        checkedAt: DateTime.now(),
      );
    }
    final sw = Stopwatch()..start();
    try {
      final uri = Uri.parse(stream.embedUrl);
      final res = await client
          .get(
            uri,
            headers: {
              'User-Agent': _ua,
              if (stream.referer.isNotEmpty) 'Referer': stream.referer,
              'Accept': 'text/html,application/xhtml+xml,*/*',
            },
          )
          .timeout(const Duration(seconds: 4));
      sw.stop();
      final ms = sw.elapsedMilliseconds;
      final code = res.statusCode;

      if (code == 404 || code == 410 || code == 500 || code == 502) {
        return MovieServerCheckResult(
          sourceId: stream.sourceId,
          status: MovieServerStatus.missing,
          latencyMs: ms,
          note: 'HTTP $code (not available)',
          checkedAt: DateTime.now(),
        );
      }
      if (code == 403 || code == 503) {
        return MovieServerCheckResult(
          sourceId: stream.sourceId,
          status: MovieServerStatus.blocked,
          latencyMs: ms,
          note: 'Verification required',
          checkedAt: DateTime.now(),
        );
      }
      if (code < 200 || code >= 400) {
        return MovieServerCheckResult(
          sourceId: stream.sourceId,
          status: MovieServerStatus.error,
          latencyMs: ms,
          note: 'HTTP $code',
          checkedAt: DateTime.now(),
        );
      }

      final body = res.body;
      if (stream.sourceId == 'hdplay4u') {
        return _parseHdPlay4uMetadata(stream.sourceId, body, ms);
      }
      if (stream.sourceId == 'flixmet') {
        return _parseFlixmetSearchMetadata(stream.sourceId, item, body, ms);
      }

      final lower = body.toLowerCase();
      final looksEmptyMissing = body.length < 400 &&
          (lower.contains('not found') ||
              lower.contains('no video') ||
              lower.contains('unavailable'));
      if (looksEmptyMissing) {
        return MovieServerCheckResult(
          sourceId: stream.sourceId,
          status: MovieServerStatus.missing,
          latencyMs: ms,
          note: 'No video found',
          checkedAt: DateTime.now(),
        );
      }

      return MovieServerCheckResult(
        sourceId: stream.sourceId,
        status: MovieServerStatus.available,
        latencyMs: ms,
        checkedAt: DateTime.now(),
      );
    } catch (_) {
      sw.stop();
      return MovieServerCheckResult(
        sourceId: stream.sourceId,
        status: MovieServerStatus.error,
        latencyMs: sw.elapsedMilliseconds,
        note: 'Timed out',
        checkedAt: DateTime.now(),
      );
    }
  }

  /// Parses publicly exposed metadata (`ok`, `streams[].languages`,
  /// `streams[].qualities`) from HDPlay4u's HTML page without inspecting or
  /// decrypting any protected stream payload.
  MovieServerCheckResult _parseHdPlay4uMetadata(
    String sourceId,
    String body,
    int latencyMs,
  ) {
    final m = RegExp(r'window\.__PA_PLAY__\s*=\s*(\{.*?\});', dotAll: true)
        .firstMatch(body);
    if (m == null) {
      return MovieServerCheckResult(
        sourceId: sourceId,
        status: MovieServerStatus.missing,
        latencyMs: latencyMs,
        note: 'Title not listed',
        checkedAt: DateTime.now(),
      );
    }
    try {
      final decoded = jsonDecode(m.group(1)!);
      if (decoded is! Map) {
        return MovieServerCheckResult(
          sourceId: sourceId,
          status: MovieServerStatus.missing,
          latencyMs: latencyMs,
          checkedAt: DateTime.now(),
        );
      }
      final ok = decoded['ok'] == true;
      final streams = (decoded['streams'] as List?) ?? const [];
      if (!ok || streams.isEmpty) {
        return MovieServerCheckResult(
          sourceId: sourceId,
          status: MovieServerStatus.missing,
          latencyMs: latencyMs,
          note: 'No streams listed',
          checkedAt: DateTime.now(),
        );
      }
      final langs = <MovieLanguageTrack>[];
      final seenLangs = <String>{};
      final quals = <String>[];
      final seenQuals = <String>{};
      for (final s in streams.whereType<Map>()) {
        for (final l in ((s['languages'] as List?) ?? const []).whereType<Map>()) {
          final code = '${l['code'] ?? ''}'.trim().toLowerCase();
          final name = '${l['name'] ?? ''}'.trim();
          if (code.isEmpty && name.isEmpty) continue;
          final normCode = code.isNotEmpty
              ? code
              : name.substring(0, name.length >= 2 ? 2 : 1).toLowerCase();
          if (seenLangs.add(normCode)) {
            langs.add(MovieLanguageTrack(
              code: normCode,
              name: name.isNotEmpty ? name : normCode.toUpperCase(),
            ));
          }
        }
        for (final q in ((s['qualities'] as List?) ?? const []).whereType<Map>()) {
          final lbl = '${q['label'] ?? q['slug'] ?? ''}'.trim();
          if (lbl.isNotEmpty && seenQuals.add(lbl.toLowerCase())) {
            quals.add(lbl);
          }
        }
      }
      return MovieServerCheckResult(
        sourceId: sourceId,
        status: MovieServerStatus.verified,
        latencyMs: latencyMs,
        languages: langs,
        qualities: quals,
        checkedAt: DateTime.now(),
      );
    } catch (_) {
      return MovieServerCheckResult(
        sourceId: sourceId,
        status: MovieServerStatus.available,
        latencyMs: latencyMs,
        checkedAt: DateTime.now(),
      );
    }
  }

  MovieServerCheckResult _parseFlixmetSearchMetadata(
    String sourceId,
    MovieItem item,
    String body,
    int latencyMs,
  ) {
    final entryRe = RegExp(
      r'''<h2[^>]*class=["'][^"']*entry-title[^"']*["'][^>]*>\s*<a[^>]+href=["'][^"']+["'][^>]*>(.*?)</a>''',
      caseSensitive: false,
      dotAll: true,
    );
    final qWords = item.title
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
        .split(RegExp(r'\s+'))
        .where((w) => w.length >= 3)
        .toList();
    if (qWords.isEmpty) {
      return MovieServerCheckResult(
        sourceId: sourceId,
        status: MovieServerStatus.missing,
        latencyMs: latencyMs,
        note: 'Title not matched on Flixmet',
        checkedAt: DateTime.now(),
      );
    }
    var matchedTitle = '';
    for (final m in entryRe.allMatches(body)) {
      final raw = (m.group(1) ?? '')
          .replaceAll(RegExp(r'<[^>]+>'), ' ')
          .toLowerCase();
      final hits = qWords.where(raw.contains).length;
      if (hits == qWords.length || (qWords.length >= 2 && hits / qWords.length >= 0.6)) {
        matchedTitle = raw;
        break;
      }
    }
    if (matchedTitle.isEmpty) {
      return MovieServerCheckResult(
        sourceId: sourceId,
        status: MovieServerStatus.missing,
        latencyMs: latencyMs,
        note: 'Not listed on Flixmet',
        checkedAt: DateTime.now(),
      );
    }
    final langs = <MovieLanguageTrack>[];
    if (matchedTitle.contains('bangla') || matchedTitle.contains('bengali')) {
      langs.add(const MovieLanguageTrack(code: 'bn', name: 'Bangla'));
    }
    if (matchedTitle.contains('hindi')) {
      langs.add(const MovieLanguageTrack(code: 'hi', name: 'Hindi'));
    }
    if (matchedTitle.contains('eng')) {
      langs.add(const MovieLanguageTrack(code: 'en', name: 'English'));
    }
    return MovieServerCheckResult(
      sourceId: sourceId,
      status: langs.isNotEmpty
          ? MovieServerStatus.verified
          : MovieServerStatus.available,
      latencyMs: latencyMs,
      languages: langs,
      note: 'FlixPlayer embed',
      checkedAt: DateTime.now(),
    );
  }
}
