// Public Movies & TV Metadata API (100% Backend-Free, zero API keys).
// Uses Stremio's open Cinemeta v3 endpoints for catalogs, server-side sorting,
// genre filtering, relevance-ranked search, cast, trailers, similar picks, and
// season/episode listings.

import 'dart:convert';
import 'package:flutter/foundation.dart';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'movie_models.dart';

class MovieApi {
  MovieApi({http.Client? client}) : _client = client ?? http.Client();
  static final MovieApi instance = MovieApi();

  static const String _base = 'https://v3-cinemeta.strem.io';
  static const String _cacheKey = 'xcomix_movies_home_v2';
  static const String _ua =
      'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/124.0 Mobile Safari/537.36';

  final http.Client _client;
  final Map<String, MovieItem> _detailCache = {};
  final Map<String, List<MovieItem>> _similarCache = {};

  Future<List<MovieItem>> _fetchCatalog(String path) async {
    try {
      final res = await _client
          .get(Uri.parse('$_base$path'), headers: {'User-Agent': _ua})
          .timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) return const [];
      final decoded = jsonDecode(res.body);
      final metas =
          decoded is Map ? (decoded['metas'] as List? ?? const []) : const [];
      return metas
          .whereType<Map>()
          .map((m) => MovieItem.fromCinemeta(m.cast<String, dynamic>()))
          .where((e) => e.id.isNotEmpty && e.title.isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  List<MovieItem> _safeFilter(List<MovieItem> items) =>
      items.where((e) => !e.isAdult).toList();

  Future<MovieHomeData?> cachedHome() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_cacheKey) ??
          prefs.getString('xcomix_movies_home_v1');
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final data = MovieHomeData.fromJson(decoded);
      return data.isEmpty ? null : data;
    } catch (_) {
      return null;
    }
  }

  Future<void> _saveHome(MovieHomeData data) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_cacheKey, jsonEncode(data.toJson()));
    } catch (e) { debugPrint('ignored error: $e'); }
  }

  Future<({MovieHomeData? data, bool ok})> home() async {
    final results = await Future.wait([
      _fetchCatalog('/catalog/movie/top.json'),
      _fetchCatalog('/catalog/series/top.json'),
      _fetchCatalog('/catalog/movie/imdbRating.json'),
      _fetchCatalog('/catalog/movie/year.json'),
      _fetchCatalog('/catalog/series/year.json'),
      _fetchCatalog('/catalog/movie/top/genre=Action.json'),
      _fetchCatalog('/catalog/movie/top/genre=Sci-Fi.json'),
      _fetchCatalog('/catalog/movie/top/genre=Thriller.json'),
      _fetchCatalog('/catalog/movie/top/genre=Comedy.json'),
      _fetchCatalog('/catalog/movie/top/genre=Animation.json'),
    ]);
    final popularMovies = _safeFilter(results[0]);
    final popularSeries = _safeFilter(results[1]);
    final topRatedMovies = _safeFilter(results[2]);
    final newMovies = _safeFilter(results[3]);
    final newSeries = _safeFilter(results[4]);
    final actionMovies = _safeFilter(results[5]);
    final sciFiMovies = _safeFilter(results[6]);
    final thrillerMovies = _safeFilter(results[7]);
    final comedyMovies = _safeFilter(results[8]);
    final animationMovies = _safeFilter(results[9]);

    final spotlight = <MovieItem>[
      ...newMovies
          .where((m) => m.bannerUrl.isNotEmpty || m.posterUrl.isNotEmpty)
          .take(4),
      ...popularMovies.where((m) => m.bannerUrl.isNotEmpty).take(3),
      ...popularSeries.where((m) => m.bannerUrl.isNotEmpty).take(2),
      ...newSeries.where((m) => m.bannerUrl.isNotEmpty).take(1),
    ];
    final seenSpot = <String>{};
    final uniqueSpot =
        spotlight.where((e) => seenSpot.add('${e.type}:${e.id}')).take(10).toList();

    final data = MovieHomeData(
      spotlight: uniqueSpot,
      popularMovies: popularMovies.take(24).toList(),
      popularSeries: popularSeries.take(24).toList(),
      topRatedMovies: topRatedMovies.take(20).toList(),
      newMovies: newMovies.take(20).toList(),
      newSeries: newSeries.take(20).toList(),
      actionMovies: actionMovies.take(20).toList(),
      sciFiMovies: sciFiMovies.take(20).toList(),
      thrillerMovies: thrillerMovies.take(20).toList(),
      comedyMovies: comedyMovies.take(20).toList(),
      animationMovies: animationMovies.take(20).toList(),
    );
    if (!data.isEmpty) {
      await _saveHome(data);
      return (data: data, ok: true);
    }
    return (data: null, ok: false);
  }

  /// Browses Cinemeta catalogs. [catalog] supports `'top'`, `'imdbRating'`,
  /// or `'year'`.
  Future<List<MovieItem>> browse({
    String type = 'movie',
    String? genre,
    String catalog = 'top',
    int skip = 0,
  }) async {
    final safeType = type == 'series' ? 'series' : 'movie';
    final effectiveGenre = (genre == null || genre.trim().isEmpty)
        ? null
        : genre.trim();
    final safeCat = switch (catalog) {
      'imdbRating' => 'imdbRating',
      'year' => 'year',
      _ => 'top',
    };
    final parts = <String>[];
    if (effectiveGenre != null && effectiveGenre.isNotEmpty) {
      parts.add('genre=${Uri.encodeComponent(effectiveGenre)}');
    }
    if (skip > 0) {
      parts.add('skip=$skip');
    }
    final path = parts.isEmpty
        ? '/catalog/$safeType/$safeCat.json'
        : '/catalog/$safeType/$safeCat/${parts.join('&')}.json';
    final list = await _fetchCatalog(path);
    return _safeFilter(list);
  }

  Future<List<MovieItem>> similar(MovieItem item) async {
    final key = '${item.type}:${item.id}';
    final cached = _similarCache[key];
    if (cached != null) return cached;
    final genre = item.genres.isNotEmpty ? item.genres.first : null;
    final list = await browse(
      type: item.type,
      genre: genre,
    );
    final filtered =
        list.where((e) => e.id != item.id).take(14).toList();
    if (filtered.isNotEmpty) _similarCache[key] = filtered;
    return filtered;
  }

  Future<List<MovieItem>> search(
    String query, {
    String type = 'all',
  }) async {
    final q = query.trim();
    if (q.isEmpty) return const [];
    final enc = Uri.encodeComponent(q);
    final futures = <Future<List<MovieItem>>>[
      if (type == 'all' || type == 'movie')
        _fetchCatalog('/catalog/movie/top/search=$enc.json'),
      if (type == 'all' || type == 'series')
        _fetchCatalog('/catalog/series/top/search=$enc.json'),
    ];
    final lists = await Future.wait(futures);
    final out = <MovieItem>[];
    final seen = <String>{};
    for (final list in lists) {
      for (final item in _safeFilter(list)) {
        if (seen.add('${item.type}:${item.id}')) out.add(item);
      }
    }
    final ql = q.toLowerCase();
    double ratingNum(MovieItem m) => double.tryParse(m.rating) ?? 0.0;
    int score(MovieItem m) {
      final tl = m.title.toLowerCase();
      if (tl == ql) return 0;
      if (tl.startsWith(ql)) return 1;
      if (tl.contains(ql)) return 2;
      return 3;
    }

    out.sort((a, b) {
      final s = score(a).compareTo(score(b));
      if (s != 0) return s;
      return ratingNum(b).compareTo(ratingNum(a));
    });
    return out;
  }

  Future<MovieItem> detail(MovieItem base) async {
    final cacheKey = '${base.type}:${base.id}';
    final cached = _detailCache[cacheKey];
    if (cached != null) return cached;
    try {
      final res = await _client
          .get(
            Uri.parse('$_base/meta/${base.type}/${base.imdbId}.json'),
            headers: {'User-Agent': _ua},
          )
          .timeout(const Duration(seconds: 10));
      if (res.statusCode == 200) {
        final decoded = jsonDecode(res.body);
        final meta = decoded is Map ? decoded['meta'] : null;
        if (meta is Map) {
          final item = MovieItem.fromCinemeta(meta.cast<String, dynamic>());
          if (item.id.isNotEmpty && item.title.isNotEmpty) {
            _detailCache[cacheKey] = item;
            return item;
          }
        }
      }
    } catch (e) { debugPrint('ignored error: $e'); }
    return base;
  }
}
