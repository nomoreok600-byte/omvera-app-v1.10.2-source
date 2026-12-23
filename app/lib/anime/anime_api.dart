// On-Device Anime Data Layer (100% Backend-Free).
// Discovery & metadata: public AniList GraphQL + Jikan (MAL) + AniZip.
// Episodes & streams: on-device Aniyomi AnimeHttpSources (AniKoto, KickAssAnime,
// AniZone, AnimeSalt, AnimeHeaven) with multi-source resolution and caching.

import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'anime_extensions.dart';
import 'anime_local_proxy.dart';
import 'anime_models.dart';
import 'anime_source.dart';
import 'anime_sources.dart';

class AnimePage {
  final List<AnimeTitle> items;
  final bool hasNext;
  const AnimePage(this.items, this.hasNext);
  static const empty = AnimePage([], false);
}

class AnimeWatchResult {
  final AnimeWatchPayload? payload;
  final String? error;
  final int? statusCode;

  const AnimeWatchResult({this.payload, this.error, this.statusCode});

  bool get isAuthError => statusCode == 401 || statusCode == 403;
}

/// Live latency and reliability stats for one Aniyomi extension source.
class SourceStats {
  final int emaLatencyMs;
  final int successes;
  final int failures;
  final DateTime? lastCheckedAt;
  final int? lastPingMs;
  final bool? lastPingOk;
  final bool? lastPingBlocked;

  const SourceStats({
    this.emaLatencyMs = 0,
    this.successes = 0,
    this.failures = 0,
    this.lastCheckedAt,
    this.lastPingMs,
    this.lastPingOk,
    this.lastPingBlocked,
  });

  double get successRate {
    final total = successes + failures;
    if (total == 0) return 0.75;
    return successes / total;
  }

  /// Lower score = faster & more reliable.
  double get sortScore {
    final lat = emaLatencyMs > 0 ? emaLatencyMs.toDouble() : 1400.0;
    final penalty = (1.0 - successRate) * 2500.0;
    return lat + penalty;
  }

  SourceStats recordSuccess(int ms) {
    final clamped = ms.clamp(1, 30000);
    final nextEma = emaLatencyMs <= 0
        ? clamped
        : ((emaLatencyMs * 0.6) + (clamped * 0.4)).round();
    return SourceStats(
      emaLatencyMs: nextEma,
      successes: successes + 1,
      failures: failures,
      lastCheckedAt: DateTime.now(),
      lastPingMs: clamped,
      lastPingOk: true,
      lastPingBlocked: false,
    );
  }

  SourceStats recordFailure({int? ms, bool blocked = false}) => SourceStats(
        emaLatencyMs: emaLatencyMs,
        successes: successes,
        failures: failures + 1,
        lastCheckedAt: DateTime.now(),
        lastPingMs: ms ?? lastPingMs,
        lastPingOk: false,
        lastPingBlocked: blocked,
      );
}

/// Tracks per-extension speed & win rates across the session so the racing
/// engine always favors fast, healthy sources.
class SourcePerformanceTracker extends ChangeNotifier {
  final Map<String, SourceStats> _stats = {};

  SourceStats statsFor(String sourceId) =>
      _stats[sourceId] ?? const SourceStats();

  void recordSuccess(String sourceId, int latencyMs) {
    _stats[sourceId] = statsFor(sourceId).recordSuccess(latencyMs);
    notifyListeners();
  }

  void recordFailure(String sourceId, {int? latencyMs, bool blocked = false}) {
    _stats[sourceId] =
        statsFor(sourceId).recordFailure(ms: latencyMs, blocked: blocked);
    notifyListeners();
  }

  void clear() {
    _stats.clear();
    notifyListeners();
  }
}

class AnimeApi {
  AnimeApi({
    http.Client? client,
    AnimeSourceRegistry? registry,
  })  : _client = client ?? http.Client(),
        _registry = registry;

  /// Swappable in tests.
  static AnimeApi instance = AnimeApi();
  final http.Client _client;
  final AnimeSourceRegistry? _registry;

  AnimeSourceRegistry get registry => _registry ?? AnimeSourceRegistry.instance;

  /// Shared latency & health tracker for all built-in Aniyomi extensions.
  final SourcePerformanceTracker performance = SourcePerformanceTracker();

  static const _ua =
      'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/124.0 Mobile Safari/537.36';
  static const museChannelId = 'UCGbshtvS9t-8CW11W7TooQg';
  static const _homeCacheKey = 'xcomix_anime_home_v4';

  final Map<String, ({AnimeWatchPayload payload, DateTime expiresAt})>
      _watchCache = {};
  final Map<String, Future<AnimeWatchResult>> _watchInflight = {};
  final Map<String, ({AnimeTitle title, DateTime expiresAt})> _detailCache = {};
  final Map<String, Future<({AnimeTitle? title, String? error, int? statusCode})>>
      _detailInflight = {};

  /// Per-(animeKey, sourceId, episodeNum) index to direct [SEpisode] objects
  /// resolved by each enabled Aniyomi extension.
  final Map<String, Map<String, Map<int, SEpisode>>> _sourceEpisodeIndex = {};

  Future<({AnimeHomeData? data, bool ok})>? _homeInflight;
  final Set<String> _warmedManifestUrls = {};

  static const _fields = '''
    id
    idMal
    title { english romaji native }
    coverImage { extraLarge large }
    bannerImage
    description(asHtml: false)
    genres
    averageScore
    episodes
    duration
    format
    season
    seasonYear
    status
    isAdult
    trailer { id site }
    studios(isMain: true) { nodes { name } }
  ''';

  Future<http.Response?> _get(Uri uri, {Duration timeout = const Duration(seconds: 12)}) async {
    try {
      return await _client.get(uri, headers: {'User-Agent': _ua}).timeout(timeout);
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, dynamic>?> _anilist(
      String query, Map<String, dynamic> variables) async {
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final r = await _client
            .post(
              Uri.parse('https://graphql.anilist.co'),
              headers: {
                'User-Agent': _ua,
                'Content-Type': 'application/json',
                'Accept': 'application/json',
              },
              body: jsonEncode({'query': query, 'variables': variables}),
            )
            .timeout(const Duration(seconds: 12));
        if (r.statusCode == 200) {
          final decoded = jsonDecode(r.body);
          if (decoded is Map<String, dynamic>) return decoded;
        }
        if (r.statusCode == 429 && attempt == 0) {
          await Future<void>.delayed(const Duration(milliseconds: 1200));
          continue;
        }
      } catch (_) {
        if (attempt == 0) {
          await Future<void>.delayed(const Duration(milliseconds: 500));
        }
      }
    }
    return null;
  }

  Future<Map<String, dynamic>?> _jikan(String pathAndQuery) async {
    final r = await _get(Uri.parse('https://api.jikan.moe/v4$pathAndQuery'));
    if (r == null || r.statusCode != 200) return null;
    try {
      final decoded = jsonDecode(r.body);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  // ---- Home & Caching ----

  Future<({AnimeHomeData home, List<AnimeTitle> top})> cachedHome() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_homeCacheKey);
      if (raw == null || raw.isEmpty) {
        return (home: const AnimeHomeData(), top: const <AnimeTitle>[]);
      }
      final j = jsonDecode(raw);
      if (j is! Map) {
        return (home: const AnimeHomeData(), top: const <AnimeTitle>[]);
      }
      final home = AnimeHomeData(
        trending: decodeTitles('${j['trending'] ?? '[]'}'),
        latest: decodeTitles('${j['latest'] ?? '[]'}'),
        airing: decodeTitles('${j['airing'] ?? '[]'}'),
        seasonal: decodeTitles('${j['seasonal'] ?? '[]'}'),
        movies: decodeTitles('${j['movies'] ?? '[]'}'),
        popular: decodeTitles('${j['popular'] ?? '[]'}'),
        genres: ((j['genres'] as List?) ?? const [])
            .whereType<Map>()
            .map((g) => AnimeGenreItem.fromJson(g.cast<String, dynamic>()))
            .where((g) => g.name.isNotEmpty)
            .toList(),
        recentRaw: ((j['recentRaw'] as List?) ?? const [])
            .whereType<Map>()
            .map((m) => m.cast<String, dynamic>())
            .toList(),
      );
      final top = decodeTitles('${j['top'] ?? '[]'}');
      return (home: home, top: top);
    } catch (_) {
      return (home: const AnimeHomeData(), top: const <AnimeTitle>[]);
    }
  }

  Future<void> _saveCachedHome(AnimeHomeData data,
      {List<AnimeTitle> top = const []}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _homeCacheKey,
        jsonEncode({
          'trending': encodeTitles(data.trending),
          'latest': encodeTitles(data.latest),
          'airing': encodeTitles(data.airing),
          'seasonal': encodeTitles(data.seasonal),
          'movies': encodeTitles(data.movies),
          'popular': encodeTitles(data.popular),
          'genres': data.genres.map((g) => g.toJson()).toList(),
          if (data.recentRaw.isNotEmpty) 'recentRaw': data.recentRaw,
          if (top.isNotEmpty) 'top': encodeTitles(top),
        }),
      );
    } catch (e) { debugPrint('ignored error: $e'); }
  }

  Future<({AnimeHomeData? data, bool ok})> home() {
    final inflight = _homeInflight;
    if (inflight != null) return inflight;
    final task = () async {
      await AnimeExtensionManager.instance.ensureLoaded();
      final (season, year) = currentAnimeSeason();
      final homeQuery = '''
        query (\$season: MediaSeason, \$seasonYear: Int, \$from: Int, \$to: Int, \$nowSec: Int, \$weekAgoSec: Int) {
          trending: Page(page: 1, perPage: 16) {
            media(type: ANIME, sort: TRENDING_DESC, isAdult: false, status_in: [RELEASING, FINISHED]) { $_fields }
          }
          airingNow: Page(page: 1, perPage: 16) {
            media(type: ANIME, status: RELEASING, sort: POPULARITY_DESC, isAdult: false) { $_fields }
          }
          seasonal: Page(page: 1, perPage: 16) {
            media(type: ANIME, season: \$season, seasonYear: \$seasonYear, sort: POPULARITY_DESC, isAdult: false, status_in: [RELEASING, FINISHED]) { $_fields }
          }
          movies: Page(page: 1, perPage: 16) {
            media(type: ANIME, format: MOVIE, sort: POPULARITY_DESC, isAdult: false, status: FINISHED) { $_fields }
          }
          popular: Page(page: 1, perPage: 16) {
            media(type: ANIME, sort: SCORE_DESC, isAdult: false, status_in: [RELEASING, FINISHED]) { $_fields }
          }
          airing: Page(page: 1, perPage: 48) {
            airingSchedules(airingAt_greater: \$from, airingAt_lesser: \$to, sort: TIME) {
              episode
              airingAt
              media { $_fields }
            }
          }
          recentAired: Page(page: 1, perPage: 40) {
            airingSchedules(airingAt_lesser: \$nowSec, airingAt_greater: \$weekAgoSec, sort: TIME_DESC) {
              episode
              airingAt
              media { $_fields }
            }
          }
        }
      ''';
      final now = DateTime.now();
      final nowSec = now.millisecondsSinceEpoch ~/ 1000;
      final weekAgoSec = nowSec - 86400 * 7;
      final from = DateTime(now.year, now.month, now.day).millisecondsSinceEpoch ~/ 1000;
      final to = from + 86400 * 3;
      final json = await _anilist(homeQuery, {
        'season': season,
        'seasonYear': year,
        'from': from,
        'to': to,
        'nowSec': nowSec,
        'weekAgoSec': weekAgoSec,
      });

      var trendingList = <AnimeTitle>[];
      var airingList = <AnimeTitle>[];
      var seasonalList = <AnimeTitle>[];
      var moviesList = <AnimeTitle>[];
      var popularList = <AnimeTitle>[];
      final upcomingRaw = <Map<String, dynamic>>[];
      final recentRaw = <Map<String, dynamic>>[];

      if (json?['data'] is Map) {
        final d = (json!['data'] as Map).cast<String, dynamic>();
        List<AnimeTitle> parseBlock(dynamic pageObj) {
          final list = (pageObj is Map ? pageObj['media'] : null) as List?;
          if (list == null) return const [];
          return list
              .whereType<Map>()
              .map((m) => parseAniListMedia(m.cast<String, dynamic>()))
              .where((a) => a.isReleasedAndPlayable)
              .toList();
        }

        trendingList = parseBlock(d['trending']);
        airingList = parseBlock(d['airingNow']);
        seasonalList = parseBlock(d['seasonal']);
        moviesList = parseBlock(d['movies']);
        popularList = parseBlock(d['popular']);
        final schedules = ((d['airing'] as Map?)?['airingSchedules'] as List?) ?? const [];
        for (final s in schedules.whereType<Map>()) {
          upcomingRaw.add(s.cast<String, dynamic>());
        }
        final recentSchedules =
            ((d['recentAired'] as Map?)?['airingSchedules'] as List?) ?? const [];
        for (final s in recentSchedules.whereType<Map>()) {
          recentRaw.add(s.cast<String, dynamic>());
        }
      }

      if (trendingList.isEmpty) {
        trendingList = (await trending()).items;
      }
      if (seasonalList.isEmpty) {
        seasonalList = (await seasonal()).items;
      }
      if (popularList.isEmpty) {
        popularList = (await topRated()).items;
      }
      if (airingList.isEmpty) {
        airingList =
            (await browse(status: 'RELEASING', sort: 'POPULARITY_DESC')).items;
      }
      if (moviesList.isEmpty) {
        moviesList = (await browse(
          format: 'MOVIE',
          status: 'FINISHED',
          sort: 'POPULARITY_DESC',
        ))
            .items;
      }

      final genres = await genresCatalog();

      final data = AnimeHomeData(
        trending: trendingList,
        latest: airingList,
        airing: airingList,
        seasonal: seasonalList,
        movies: moviesList,
        popular: popularList,
        genres: genres,
        upcomingRaw: upcomingRaw,
        recentRaw: recentRaw,
      );

      final ok = trendingList.isNotEmpty ||
          seasonalList.isNotEmpty ||
          popularList.isNotEmpty ||
          airingList.isNotEmpty ||
          recentRaw.isNotEmpty;
      if (ok) {
        unawaited(_saveCachedHome(data, top: popularList));
      }
      return (data: ok ? data : null, ok: ok);
    }();

    _homeInflight = task;
    return task.whenComplete(() {
      if (identical(_homeInflight, task)) _homeInflight = null;
    });
  }

  Future<AnimePage> trending({int page = 1}) async {
    return browse(page: page, sort: 'TRENDING_DESC');
  }

  Future<AnimePage> seasonal({int page = 1}) async {
    final (season, year) = currentAnimeSeason();
    return browse(page: page, season: season, year: year, sort: 'POPULARITY_DESC');
  }

  Future<AnimePage> topRated({int page = 1}) async {
    return browse(page: page, sort: 'SCORE_DESC');
  }

  /// Queries AniList for the latest episode that has ALREADY AIRED for each
  /// AniList ID. Used by background notifications so every bookmarked anime
  /// (not just Muse Asia) gets new-episode alerts.
  Future<Map<int, int>> latestAiredEpisodesForIds(List<int> ids) async {
    final clean = ids.toSet().where((id) => id > 0).toList();
    if (clean.isEmpty) return const {};
    const query = '''
      query (\$ids: [Int], \$page: Int) {
        Page(page: \$page, perPage: 50) {
          media(id_in: \$ids, type: ANIME, isAdult: false) {
            id
            episodes
            status
            nextAiringEpisode {
              episode
              airingAt
            }
          }
        }
      }
    ''';
    final out = <int, int>{};
    for (var i = 0; i < clean.length; i += 50) {
      final chunk = clean.sublist(i, (i + 50).clamp(0, clean.length));
      final json = await _anilist(query, {'ids': chunk, 'page': 1});
      final mediaList = ((json?['data'] as Map?)?['Page'] as Map?)?['media'];
      if (mediaList is! List) continue;
      for (final raw in mediaList.whereType<Map>()) {
        final id = (raw['id'] as num?)?.toInt();
        if (id == null) continue;
        final next = raw['nextAiringEpisode'];
        final nextEp = next is Map ? (next['episode'] as num?)?.toInt() : null;
        final total = (raw['episodes'] as num?)?.toInt();
        final status = '${raw['status'] ?? ''}'.toUpperCase();
        int? aired;
        if (nextEp != null && nextEp > 1) {
          aired = nextEp - 1;
        } else if (status == 'FINISHED' && total != null && total > 0) {
          aired = total;
        } else if (total != null && total > 0 && nextEp == null) {
          aired = total;
        }
        if (aired != null && aired > 0) {
          out[id] = aired;
        }
      }
    }
    return out;
  }

  Future<AnimePage> latest({int page = 1}) async {
    await AnimeExtensionManager.instance.ensureLoaded();
    // Race enabled Aniyomi sources concurrently for the fastest latest updates.
    final candidates = registry.enabledSources
        .where((s) => s.supportsLatest)
        .take(5)
        .toList();
    if (candidates.isNotEmpty) {
      final completer = Completer<AnimePage?>();
      var pending = candidates.length;
      for (final src in candidates) {
        final sw = Stopwatch()..start();
        src
            .getLatestUpdates(page)
            .timeout(const Duration(seconds: 6))
            .then((extPage) {
          sw.stop();
          if (extPage.animes.isNotEmpty) {
            performance.recordSuccess(src.id, sw.elapsedMilliseconds);
            if (!completer.isCompleted) {
              completer.complete(AnimePage(
                extPage.animes.map((a) => a.toAnimeTitle()).toList(),
                extPage.hasNextPage,
              ));
            }
          } else {
            performance.recordFailure(src.id, latencyMs: sw.elapsedMilliseconds);
          }
        }).catchError((_) {
          sw.stop();
          performance.recordFailure(src.id, latencyMs: sw.elapsedMilliseconds);
        }).whenComplete(() {
          pending--;
          if (pending == 0 && !completer.isCompleted) {
            completer.complete(null);
          }
        });
      }
      final winner = await completer.future;
      if (winner != null && winner.items.isNotEmpty) return winner;
    }
    return browse(page: page, status: 'RELEASING', sort: 'START_DATE_DESC');
  }

  Future<List<AnimeGenreItem>> genresCatalog() async {
    return [
      for (final g in kJikanGenreIds.keys)
        AnimeGenreItem(name: g, slug: g.toLowerCase().replaceAll(' ', '-')),
    ];
  }

  @visibleForTesting
  static Map<String, dynamic> debugPageVariables({
    int page = 1,
    String? search,
    Set<String> genresIn = const {},
    Set<String> genresOut = const {},
    String? format,
    String? season,
    int? year,
    String? status,
    String sort = 'POPULARITY_DESC',
  }) =>
      {
        'page': page,
        if (search != null && search.trim().isNotEmpty) 'search': search.trim(),
        if (genresIn.isNotEmpty) 'genre_in': genresIn.toList(),
        if (genresOut.isNotEmpty) 'genre_not_in': genresOut.toList(),
        if (format != null && format.isNotEmpty) 'format': format,
        if (season != null && season.isNotEmpty) 'season': season,
        if (year != null) 'seasonYear': year,
        if (status != null && status.isNotEmpty) 'status': status,
        'sort': [sort],
      };

  Future<AnimePage> browse({
    int page = 1,
    String? search,
    Set<String> genresIn = const {},
    Set<String> genresOut = const {},
    String? format,
    String? season,
    int? year,
    String? status,
    String sort = 'POPULARITY_DESC',
  }) async {
    final vars = debugPageVariables(
      page: page,
      search: search,
      genresIn: genresIn,
      genresOut: genresOut,
      format: format,
      season: season,
      year: year,
      status: status,
      sort: sort,
    );
    final query = '''
      query (
        \$page: Int,
        \$search: String,
        \$genre_in: [String],
        \$genre_not_in: [String],
        \$format: MediaFormat,
        \$season: MediaSeason,
        \$seasonYear: Int,
        \$status: MediaStatus,
        \$sort: [MediaSort]
      ) {
        Page(page: \$page, perPage: 24) {
          pageInfo { hasNextPage }
          media(
            type: ANIME,
            isAdult: false,
            search: \$search,
            genre_in: \$genre_in,
            genre_not_in: \$genre_not_in,
            format: \$format,
            season: \$season,
            seasonYear: \$seasonYear,
            status: \$status,
            sort: \$sort
          ) {
            $_fields
          }
        }
      }
    ''';

    final json = await _anilist(query, vars);
    if (json != null) {
      final items = parseAniListPage(json);
      final hasNext = aniListHasNextPage(json);
      if (items.isNotEmpty || (search != null && search.isNotEmpty)) {
        return AnimePage(items, hasNext);
      }
    }

    // Jikan fallback
    final jq = jikanBrowseQuery(
      search: search,
      genresIn: genresIn,
      genresOut: genresOut,
      format: format,
      status: status,
      sort: sort,
      page: page,
    );
    final jJson = await _jikan('/anime?$jq');
    if (jJson != null) {
      final items = parseJikanList(jJson);
      final pag = (jJson['pagination'] as Map?)?.cast<String, dynamic>();
      return AnimePage(items, pag?['has_next_page'] == true);
    }
    return AnimePage.empty;
  }

  static (String season, int year) currentAnimeSeason([DateTime? now]) {
    final d = now ?? DateTime.now();
    final season = switch (d.month) {
      1 || 2 || 3 => 'WINTER',
      4 || 5 || 6 => 'SPRING',
      7 || 8 || 9 => 'SUMMER',
      _ => 'FALL',
    };
    return (season, d.year);
  }

  // ---- Detail & Multi-Source On-Device Episode Resolution ----

  String _detailCacheKey(AnimeTitle base, String? preferredSourceId) =>
      '${base.id}:${preferredSourceId ?? ''}';

  Future<({AnimeTitle? title, String? error, int? statusCode})> detailWithEpisodes(
    AnimeTitle base, {
    String? preferredSourceId,
    bool bypassCache = false,
  }) async {
    await AnimeExtensionManager.instance.ensureLoaded();
    final cacheKey = _detailCacheKey(base, preferredSourceId);
    if (!bypassCache) {
      final c = _detailCache[cacheKey];
      if (c != null && c.expiresAt.isAfter(DateTime.now())) {
        return (title: c.title, error: null, statusCode: 200);
      }
    }

    final inflight = _detailInflight[cacheKey];
    if (inflight != null) return inflight;

    final task = () async {
      var enriched = base;
      final alId = base.rawAnilistId;

      // 1. Direct Aniyomi catalog entry (e.g. browsed from an extension's Popular/Latest/Search)
      if (base.sourceId.isNotEmpty && base.sourceUrl.isNotEmpty) {
        final directSrc = registry.byId(base.sourceId);
        if (directSrc != null) {
          final sAnime = SAnime(
            url: base.sourceUrl,
            title: base.title,
            thumbnailUrl: base.coverUrl,
            description: base.description,
            sourceId: directSrc.id,
            sourceName: directSrc.name,
            year: base.seasonYear,
            format: base.format,
            episodeCount: base.episodes,
          );
          final detailsF = directSrc.getAnimeDetails(sAnime).catchError((_) => sAnime);
          final epsF = directSrc.getEpisodeList(sAnime).catchError((_) => const <SEpisode>[]);
          final detailed = await detailsF;
          final rawEps = await epsF;

          final epsMap = <int, SEpisode>{};
          final animeEpisodes = <AnimeEpisode>[];
          for (final ep in rawEps) {
            final numVal = ep.intNumber;
            epsMap[numVal] = ep;
            animeEpisodes.add(AnimeEpisode(
              number: numVal,
              title: ep.name,
              thumbnail: ep.thumbnailUrl.isNotEmpty ? ep.thumbnailUrl : base.coverUrl,
              site: directSrc.name,
              kind: kVideoEpisode,
              sourceId: directSrc.id,
              episodeUrl: ep.url,
              watchId: 'ext:${directSrc.id}:$numVal',
              anilistId: alId ?? base.id,
              audioTracks: [if (ep.hasSub) 'sub', if (ep.hasDub) 'dub'],
              providers: [directSrc.name],
              description: ep.description,
            ));
          }
          _sourceEpisodeIndex.putIfAbsent(base.id, () => {})[directSrc.id] = epsMap;

          final resultTitle = detailed.toAnimeTitle().copyWithEpisodes(animeEpisodes);
          final finalTitle = AnimeTitle(
            id: base.id,
            title: resultTitle.title.isNotEmpty ? resultTitle.title : base.title,
            romaji: base.romaji,
            coverUrl: resultTitle.coverUrl.isNotEmpty ? resultTitle.coverUrl : base.coverUrl,
            bannerUrl: base.bannerUrl,
            description: resultTitle.description.isNotEmpty ? resultTitle.description : base.description,
            genres: resultTitle.genres.isNotEmpty ? resultTitle.genres : base.genres,
            score: base.score,
            episodes: animeEpisodes.isNotEmpty ? animeEpisodes.length : base.episodes,
            durationMin: base.durationMin,
            format: resultTitle.format.isNotEmpty ? resultTitle.format : base.format,
            season: base.season,
            seasonYear: resultTitle.seasonYear ?? base.seasonYear,
            status: resultTitle.status.isNotEmpty ? resultTitle.status : base.status,
            studio: resultTitle.studio.isNotEmpty ? resultTitle.studio : base.studio,
            trailerYoutubeId: base.trailerYoutubeId,
            streamingEpisodes: animeEpisodes,
            characters: base.characters,
            cast: base.cast,
            related: base.related,
            sourceId: directSrc.id,
            sourceUrl: base.sourceUrl,
          );
          _cacheDetail(cacheKey, finalTitle);
          return (
            title: finalTitle,
            error: animeEpisodes.isEmpty ? 'No episodes found on ${directSrc.name}.' : null,
            statusCode: animeEpisodes.isNotEmpty ? 200 : 404,
          );
        }
      }

      // 2. Fetch full AniList metadata + AniZip episode metadata concurrently
      int? malId;
      Map<int, Map<String, dynamic>> anizipEps = const {};
      if (alId != null) {
        const detailQuery = '''
          query (\$id: Int) {
            Media(id: \$id, type: ANIME) {
              $_fields
              relations {
                edges {
                  relationType
                  node { $_fields }
                }
              }
              recommendations(perPage: 10, sort: RATING_DESC) {
                nodes { mediaRecommendation { $_fields } }
              }
              characters(sort: ROLE, perPage: 16) {
                edges {
                  role
                  node { name { full } image { large medium } }
                  voiceActors(language: JAPANESE, sort: RELEVANCE) {
                    name { full }
                    image { large medium }
                  }
                }
              }
            }
          }
        ''';
        final alFuture = _anilist(detailQuery, {'id': int.parse(alId)});
        final azFuture = _get(
          Uri.parse('https://api.ani.zip/mappings?anilist_id=$alId'),
          timeout: const Duration(seconds: 6),
        );
        final alJson = await alFuture;
        final mediaMap = (alJson?['data'] as Map?)?['Media'];
        if (mediaMap is Map) {
          final castMap = mediaMap.cast<String, dynamic>();
          malId = (castMap['idMal'] as num?)?.toInt();
          enriched = parseAniListMedia(
            castMap,
            includeAdult: base.isAdult || castMap['isAdult'] == true,
          );
        }
        final azRes = await azFuture;
        if (azRes != null && azRes.statusCode == 200) {
          try {
            final azJson = jsonDecode(azRes.body);
            if (azJson is Map && azJson['episodes'] is Map) {
              final epMap = <int, Map<String, dynamic>>{};
              (azJson['episodes'] as Map).forEach((k, v) {
                final n = int.tryParse('$k');
                if (n != null && v is Map) {
                  epMap[n] = v.cast<String, dynamic>();
                }
              });
              anizipEps = epMap;
            }
          } catch (e) { debugPrint('ignored error: $e'); }
        }
      }

      // 3. Race enabled on-device Aniyomi sources concurrently:
      //    Return fast as soon as a source resolves (plus a brief settle window
      //    so fast multi-source Sub/Dub info merges cleanly), while slower sources
      //    keep filling _sourceEpisodeIndex in the background.
      final enabled = registry.enabledSources;
      final ordered = <AnimeHttpSource>[];
      if (preferredSourceId != null && preferredSourceId.isNotEmpty) {
        final pref = registry.byId(preferredSourceId);
        if (pref != null) ordered.add(pref);
      }
      for (final s in enabled) {
        if (!ordered.any((o) => o.id == s.id)) ordered.add(s);
      }

      final sourceEpMaps = _sourceEpisodeIndex.putIfAbsent(enriched.id, () => {});
      final primaryByNum = <int, ({AnimeHttpSource source, SEpisode ep})>{};
      final providersByNum = <int, List<String>>{};
      final hasSubByNum = <int, bool>{};
      final hasDubByNum = <int, bool>{};
      final hasHindiByNum = <int, bool>{};
      final earlyResults = <({AnimeHttpSource source, List<SEpisode> episodes})>[];
      final raceDone = Completer<void>();
      Timer? settleTimer;
      var pendingSources = ordered.length;

      if (pendingSources == 0) {
        raceDone.complete();
      } else {
        for (final src in ordered) {
          final sw = Stopwatch()..start();
          src
              .resolveEpisodesForTitle(
                anime: enriched,
                titles: [
                  enriched.title,
                  if (enriched.romaji.isNotEmpty) enriched.romaji,
                ],
                expectedEpisodes: enriched.episodes,
                malId: malId,
              )
              .timeout(const Duration(seconds: 8))
              .then((eps) {
            sw.stop();
            if (eps.isNotEmpty) {
              performance.recordSuccess(src.id, sw.elapsedMilliseconds);
              final bgMap = <int, SEpisode>{
                for (final ep in eps)
                  if (ep.intNumber >= 1) ep.intNumber: ep,
              };
              sourceEpMaps[src.id] = bgMap;
              if (!raceDone.isCompleted) {
                earlyResults.add((source: src, episodes: eps));
                settleTimer ??= Timer(const Duration(milliseconds: 2600), () {
                  if (!raceDone.isCompleted) raceDone.complete();
                });
              }
            }
          }).catchError((_) {
            sw.stop();
            performance.recordFailure(src.id, latencyMs: sw.elapsedMilliseconds);
          }).whenComplete(() {
            pendingSources--;
            if (pendingSources == 0 && !raceDone.isCompleted) {
              settleTimer?.cancel();
              raceDone.complete();
            }
          });
        }
      }

      await raceDone.future;
      settleTimer?.cancel();

      // Sort matched sources by priority (preferred source first).
      final perSourceResults = List<({AnimeHttpSource source, List<SEpisode> episodes})>.from(earlyResults);
      perSourceResults.sort((a, b) {
        if (preferredSourceId != null && preferredSourceId.isNotEmpty) {
          if (a.source.id == preferredSourceId && b.source.id != preferredSourceId) return -1;
          if (b.source.id == preferredSourceId && a.source.id != preferredSourceId) return 1;
        }
        return b.source.priority.compareTo(a.source.priority);
      });

      final availableProviderNames = <String>[];

      for (final res in perSourceResults) {
        if (res.episodes.isEmpty) continue;
        availableProviderNames.add(res.source.name);
        final mapForSource = <int, SEpisode>{};
        for (final ep in res.episodes) {
          final n = ep.intNumber;
          if (n < 1) continue;
          mapForSource[n] = ep;
          providersByNum.putIfAbsent(n, () => []);
          if (!providersByNum[n]!.contains(res.source.name)) {
            providersByNum[n]!.add(res.source.name);
          }
          if (ep.hasSub) hasSubByNum[n] = true;
          if (ep.hasDub) hasDubByNum[n] = true;
          if (ep.hasHindi) hasHindiByNum[n] = true;
          primaryByNum.putIfAbsent(n, () => (source: res.source, ep: ep));
        }
        sourceEpMaps[res.source.id] = mapForSource;
      }

      final mergedEpisodes = <AnimeEpisode>[];
      final sortedNums = primaryByNum.keys.toList()..sort();
      for (final n in sortedNums) {
        final chosen = primaryByNum[n]!;
        final az = anizipEps[n];
        final azTitle = az?['title'] is Map
            ? '${(az!['title'] as Map)['en'] ?? (az['title'] as Map)['x-jat'] ?? ''}'.trim()
            : '';
        final epTitle = azTitle.isNotEmpty
            ? azTitle
            : (chosen.ep.name.isNotEmpty ? chosen.ep.name : 'Episode $n');
        final azImg = '${az?['image'] ?? ''}'.trim();
        final epThumb = chosen.ep.thumbnailUrl.isNotEmpty
            ? chosen.ep.thumbnailUrl
            : (azImg.isNotEmpty
                ? azImg
                : (enriched.bannerUrl.isNotEmpty ? enriched.bannerUrl : enriched.coverUrl));
        final azDesc = '${az?['overview'] ?? az?['summary'] ?? ''}'.trim();
        final provs = providersByNum[n] ?? [chosen.source.name];

        mergedEpisodes.add(AnimeEpisode(
          number: n,
          title: epTitle,
          thumbnail: epThumb,
          site: provs.join(' · '),
          kind: kVideoEpisode,
          sourceId: chosen.source.id,
          episodeUrl: chosen.ep.url,
          watchId: 'aniyomi:${enriched.id}:$n',
          anilistId: alId ?? enriched.id,
          audioTracks: [
            if (hasSubByNum[n] ?? true) 'sub',
            if (hasDubByNum[n] ?? false) 'dub',
            if (hasHindiByNum[n] ?? false) 'hindi',
          ],
          providers: provs,
          description: chosen.ep.description.isNotEmpty ? chosen.ep.description : azDesc,
        ));
      }

      if (mergedEpisodes.isNotEmpty) {
        enriched = enriched.copyWithEpisodes(mergedEpisodes);
        _cacheDetail(cacheKey, enriched);
        return (title: enriched, error: null, statusCode: 200);
      }

      // Preserve any Muse / YouTube fallback trailers if all extensions had zero match
      _cacheDetail(cacheKey, enriched);
      return (
        title: enriched,
        error: 'No episodes found for this title right now. Try switching server or check back later.',
        statusCode: 404,
      );
    }();

    _detailInflight[cacheKey] = task;
    try {
      return await task;
    } finally {
      _detailInflight.remove(cacheKey);
    }
  }

  void _cacheDetail(String key, AnimeTitle value) {
    if (_detailCache.length >= 40) {
      _detailCache.remove(_detailCache.keys.first);
    }
    _detailCache[key] = (
      title: value,
      expiresAt: DateTime.now().add(const Duration(minutes: 6)),
    );
  }

  // ---- Stream Resolution & Preloading ----

  String _watchKey(
    String seriesKey,
    int episodeNumber,
    String audio,
    String? provider, [
    List<String> excludeProviders = const [],
  ]) {
    final normAudio = audio == 'dub' ? 'dub' : 'sub';
    final normProvider = provider?.trim() ?? '';
    final normExclude = ([
      for (final p in excludeProviders)
        if (p.trim().isNotEmpty) p.trim().toLowerCase(),
    ]..sort())
        .join(',');
    return '$seriesKey:$episodeNumber:$normAudio:$normProvider:$normExclude';
  }

  void clearWatchCache() {
    _watchCache.clear();
    _detailCache.clear();
    _sourceEpisodeIndex.clear();
    _warmedManifestUrls.clear();
  }

  Future<AnimeWatchResult> resolveWatch({
    AnimeTitle? anime,
    AnimeEpisode? episode,
    String anilistId = '',
    int episodeNumber = 1,
    String audio = 'sub',
    String? provider,
    List<String> excludeProviders = const [],
    bool bypassCache = false,
  }) async {
    await AnimeExtensionManager.instance.ensureLoaded();
    final effectiveNum = episode?.number ?? episodeNumber;
    final seriesKey = anime?.id ??
        (anilistId.isNotEmpty
            ? (anilistId.startsWith('anilist:') ? anilistId : 'anilist:$anilistId')
            : episode?.anilistId ?? 'unknown');

    final cleanExcludes = [
      for (final p in excludeProviders)
        if (p.trim().isNotEmpty) p.trim().toLowerCase(),
    ];
    final key =
        _watchKey(seriesKey, effectiveNum, audio, provider, cleanExcludes);

    if (!bypassCache) {
      final cached = _watchCache[key];
      if (cached != null && cached.expiresAt.isAfter(DateTime.now())) {
        return AnimeWatchResult(payload: cached.payload, statusCode: 200);
      }
      _watchCache.remove(key);
    }

    final existing = _watchInflight[key];
    if (existing != null) return existing;

    final task = () async {
      final candidateSources = <AnimeHttpSource>[];
      final normAudio = switch (audio.toLowerCase()) {
        'dub' => 'dub',
        'hindi' => 'hindi',
        _ => 'sub',
      };
      final explicitProvider = provider?.trim() ?? '';

      void addCandidate(AnimeHttpSource? src) {
        if (src == null) return;
        if (cleanExcludes.contains(src.id.toLowerCase()) ||
            cleanExcludes.contains(src.name.toLowerCase())) {
          return;
        }
        if (!candidateSources.any((s) => s.id == src.id)) {
          candidateSources.add(src);
        }
      }

      if (explicitProvider.isNotEmpty) {
        addCandidate(registry.byId(explicitProvider));
      }
      if (episode != null && episode.sourceId.isNotEmpty) {
        addCandidate(registry.byId(episode.sourceId));
      }
      if (anime != null && anime.sourceId.isNotEmpty) {
        addCandidate(registry.byId(anime.sourceId));
      }
      for (final s in registry.enabledSources) {
        addCandidate(s);
      }

      if (candidateSources.isEmpty) {
        return const AnimeWatchResult(
          error: 'No working servers left to try right now.',
          statusCode: 404,
        );
      }

      // Rank candidates: explicit provider > audio match > cached episode > speed/priority
      final seriesMaps = _sourceEpisodeIndex[seriesKey] ?? const {};
      final rankMap = <String, int>{};
      for (var i = 0; i < candidateSources.length; i++) {
        rankMap[candidateSources[i].id] = i;
      }

      int audioCountFor(AnimeHttpSource src) {
        final epHit = seriesMaps[src.id]?[effectiveNum];
        var count = 1; // sub baseline
        if (src.supportsDub || epHit?.hasDub == true) count++;
        if (src.supportsHindi || epHit?.hasHindi == true) count++;
        return count;
      }

      final ordered = List<AnimeHttpSource>.from(candidateSources);
      ordered.sort((a, b) {
        if (explicitProvider.isNotEmpty) {
          final aExp = a.id.toLowerCase() == explicitProvider.toLowerCase() ||
              a.name.toLowerCase() == explicitProvider.toLowerCase();
          final bExp = b.id.toLowerCase() == explicitProvider.toLowerCase() ||
              b.name.toLowerCase() == explicitProvider.toLowerCase();
          if (aExp != bExp) return aExp ? -1 : 1;
        }
        if (normAudio == 'hindi' && a.supportsHindi != b.supportsHindi) {
          return a.supportsHindi ? -1 : 1;
        }
        if (normAudio == 'dub' && a.supportsDub != b.supportsDub) {
          return a.supportsDub ? -1 : 1;
        }
        final aAudio = audioCountFor(a);
        final bAudio = audioCountFor(b);
        if (aAudio != bAudio) return bAudio.compareTo(aAudio);
        final aCached = seriesMaps[a.id]?.containsKey(effectiveNum) == true ||
            (episode?.sourceId == a.id && episode!.episodeUrl.isNotEmpty);
        final bCached = seriesMaps[b.id]?.containsKey(effectiveNum) == true ||
            (episode?.sourceId == b.id && episode!.episodeUrl.isNotEmpty);
        if (aCached != bCached) return aCached ? -1 : 1;
        final aStats = performance.statsFor(a.id);
        final bStats = performance.statsFor(b.id);
        if (aStats.successes > 0 || bStats.successes > 0) {
          final cmp = aStats.sortScore.compareTo(bStats.sortScore);
          if (cmp != 0) return cmp;
        }
        final pCmp = b.priority.compareTo(a.priority);
        if (pCmp != 0) return pCmp;
        return (rankMap[a.id] ?? 0).compareTo(rankMap[b.id] ?? 0);
      });

      final availableNames = <String>[];
      final availableAudio = <String>{'sub'};
      for (final s in ordered) {
        final epHit = seriesMaps[s.id]?[effectiveNum];
        if (epHit != null ||
            (episode?.sourceId == s.id && episode!.episodeUrl.isNotEmpty)) {
          if (!availableNames.contains(s.name)) availableNames.add(s.name);
          if (epHit?.hasDub == true ||
              (episode?.sourceId == s.id && episode!.hasDub)) {
            availableAudio.add('dub');
          }
          if (epHit?.hasHindi == true ||
              (episode?.sourceId == s.id && episode!.hasHindi)) {
            availableAudio.add('hindi');
          }
        }
      }

      // When user explicitly requests a single provider, try it alone first;
      // otherwise race all eligible sources concurrently for fastest playback.
      final racePool = explicitProvider.isNotEmpty
          ? [ordered.first]
          : (normAudio == 'hindi'
              ? ordered.where((s) => s.supportsHindi).toList()
              : normAudio == 'dub'
                  ? ordered.where((s) => s.supportsDub).toList()
                  : ordered);

      if (racePool.isEmpty) {
        return AnimeWatchResult(
          error: normAudio == 'hindi'
              ? 'Hindi audio is unavailable for this episode. Try Sub or Dub instead.'
              : 'Dub audio is unavailable for this episode. Try Sub instead.',
          statusCode: 404,
        );
      }

      // Concurrent Extension Racing Engine:
      // - Fires all eligible sources simultaneously.
      // - Direct HLS/MP4 wins over embed-only results (450ms grace window if an
      //   embed responds first while faster/direct sources are still running).
      // - Tiny 25ms tie-break window ensures deterministic priority order when
      //   multiple sources respond instantaneously (e.g. unit tests / cache hits).
      final completer = Completer<AnimeWatchPayload?>();
      Timer? graceTimer;
      Timer? tieTimer;
      var pending = racePool.length;
      final directWinners = <({int rank, int latencyMs, AnimeWatchPayload payload})>[];
      final embedWinners = <({int rank, int latencyMs, AnimeWatchPayload payload})>[];
      final raceSw = Stopwatch()..start();

      void finalizeBest() {
        graceTimer?.cancel();
        tieTimer?.cancel();
        if (completer.isCompleted) return;
        int compareWinners(
          ({int rank, int latencyMs, AnimeWatchPayload payload}) a,
          ({int rank, int latencyMs, AnimeWatchPayload payload}) b,
        ) {
          if (explicitProvider.isEmpty) {
            final aSrc = registry.byId(a.payload.sourceId);
            final bSrc = registry.byId(b.payload.sourceId);
            final aScore = (aSrc != null ? audioCountFor(aSrc) : 1);
            final bScore = (bSrc != null ? audioCountFor(bSrc) : 1);
            if (aScore != bScore) return bScore.compareTo(aScore);
            final aAudioLen = a.payload.availableAudio.length;
            final bAudioLen = b.payload.availableAudio.length;
            if (aAudioLen != bAudioLen) return bAudioLen.compareTo(aAudioLen);
          }
          final latDiff = a.latencyMs - b.latencyMs;
          if (latDiff.abs() <= 25) return a.rank.compareTo(b.rank);
          return latDiff;
        }

        if (directWinners.isNotEmpty) {
          directWinners.sort(compareWinners);
          completer.complete(directWinners.first.payload);
        } else if (embedWinners.isNotEmpty) {
          embedWinners.sort(compareWinners);
          completer.complete(embedWinners.first.payload);
        } else {
          completer.complete(null);
        }
      }

      Future<void> runCandidate(AnimeHttpSource src, int rankIdx) async {
        final sw = Stopwatch()..start();
        try {
          SEpisode? sEp = seriesMaps[src.id]?[effectiveNum];
          if (sEp == null &&
              episode != null &&
              episode.sourceId == src.id &&
              episode.episodeUrl.isNotEmpty) {
            sEp = SEpisode(
              url: episode.episodeUrl,
              name: episode.title,
              episodeNumber: effectiveNum.toDouble(),
              hasSub: episode.hasSub,
              hasDub: episode.hasDub,
            );
          }
          if (sEp == null && anime != null) {
            final eps = await src
                .resolveEpisodesForTitle(
                  anime: anime,
                  titles: [
                    anime.title,
                    if (anime.romaji.isNotEmpty) anime.romaji,
                  ],
                  expectedEpisodes: anime.episodes,
                )
                .timeout(const Duration(seconds: 8));
            if (eps.isNotEmpty) {
              final mapForSrc = <int, SEpisode>{
                for (final e in eps) e.intNumber: e,
              };
              _sourceEpisodeIndex.putIfAbsent(seriesKey, () => {})[src.id] =
                  mapForSrc;
              sEp = mapForSrc[effectiveNum];
            }
          }
          if (sEp == null) {
            sw.stop();
            return;
          }
          // Only trust exact hasDub==false flags from API sources whose episode
          // metadata explicitly enumerates sub vs dub lists; probe all other
          // dub-capable scrapers when the user asks for Dub!
          const exactDubFlagSources = {'allanime', '2081771513481539599'};
          if (normAudio == 'dub' &&
              !sEp.hasDub &&
              exactDubFlagSources.contains(src.id)) {
            sw.stop();
            return;
          }

          final videos = await src
              .getVideoList(sEp, audio: normAudio)
              .timeout(const Duration(seconds: 9));
          sw.stop();
          if (videos.isEmpty) {
            performance.recordFailure(src.id, latencyMs: sw.elapsedMilliseconds);
            return;
          }

          final streams = <AnimeStreamSource>[];
          final subs = <AnimeSubtitleTrack>[];
          final seenSubs = <String>{};
          AnimeSkipRange? intro;
          AnimeSkipRange? outro;

          for (final v in videos) {
            if (v.audio.isNotEmpty && v.audio != normAudio) continue;
            streams.add(v.toStreamSource());
            for (final sub in v.subtitles) {
              if (sub.url.isNotEmpty && seenSubs.add(sub.url)) {
                subs.add(sub.toTrack());
              }
            }
            if (intro == null && v.intro != null) {
              intro = AnimeSkipRange(
                start: v.intro!.start,
                end: v.intro!.end,
                label: 'Skip Intro',
              );
            }
            if (outro == null && v.outro != null) {
              outro = AnimeSkipRange(
                start: v.outro!.start,
                end: v.outro!.end,
                label: 'Skip Outro',
              );
            }
          }

          if (streams.isEmpty) {
            performance.recordFailure(src.id, latencyMs: sw.elapsedMilliseconds);
            return;
          }

          // Always keep direct HLS/MP4 ahead of embeds inside the payload.
          streams.sort((a, b) {
            int rank(AnimeStreamSource s) =>
                s.isHls ? 0 : (s.isVideoFile ? 1 : 2);
            return rank(a).compareTo(rank(b));
          });

          performance.recordSuccess(src.id, sw.elapsedMilliseconds);
          if (!availableNames.contains(src.name)) {
            availableNames.add(src.name);
          }
          availableAudio.add(normAudio);

          final payload = AnimeWatchPayload(
            provider: src.name,
            sourceId: src.id,
            episode: effectiveNum,
            audio: normAudio,
            streams: streams,
            subtitles: subs,
            intro: intro,
            outro: outro,
            availableProviders: List<String>.from(availableNames),
            availableAudio: availableAudio.toList()..sort(),
            latencyMs: sw.elapsedMilliseconds,
            racedCount: racePool.length,
          );

          final hasDirect = streams.any((s) => !s.isEmbed);
          if (hasDirect) {
            directWinners.add((
              rank: rankIdx,
              latencyMs: raceSw.elapsedMilliseconds,
              payload: payload,
            ));
            if (!completer.isCompleted) {
              tieTimer ??= Timer(const Duration(milliseconds: 25), finalizeBest);
            }
          } else {
            embedWinners.add((
              rank: rankIdx,
              latencyMs: raceSw.elapsedMilliseconds,
              payload: payload,
            ));
            if (!completer.isCompleted && directWinners.isEmpty) {
              graceTimer ??= Timer(const Duration(milliseconds: 450), finalizeBest);
            }
          }
        } catch (_) {
          sw.stop();
          performance.recordFailure(src.id, latencyMs: sw.elapsedMilliseconds);
        } finally {
          pending--;
          if (pending == 0 && !completer.isCompleted) {
            finalizeBest();
          }
        }
      }

      for (var i = 0; i < racePool.length; i++) {
        unawaited(runCandidate(racePool[i], i));
      }

      final winner = await completer.future;
      if (winner != null) {
        if (_watchCache.length >= 30) {
          _watchCache.remove(_watchCache.keys.first);
        }
        _watchCache[key] = (
          payload: winner,
          expiresAt: DateTime.now().add(const Duration(minutes: 5)),
        );
        return AnimeWatchResult(payload: winner, statusCode: 200);
      }

      return AnimeWatchResult(
        error: normAudio == 'hindi'
            ? 'No Hindi dub stream found for Episode $effectiveNum. Try Sub or Dub instead.'
            : normAudio == 'dub'
                ? 'No English dub stream found for Episode $effectiveNum. Try Sub instead.'
                : 'No playable stream is available right now. Please try again.',
        statusCode: 404,
      );
    }();

    _watchInflight[key] = task;
    try {
      return await task;
    } finally {
      _watchInflight.remove(key);
    }
  }

  /// Background preload of the next episode's stream URLs & local proxy warmup
  /// so auto-next or manual switching starts with minimal delay.
  Future<AnimeWatchPayload?> preloadWatch({
    AnimeTitle? anime,
    AnimeEpisode? episode,
    String anilistId = '',
    int episodeNumber = 1,
    String audio = 'sub',
    String? provider,
    bool warmManifest = true,
  }) async {
    final res = await resolveWatch(
      anime: anime,
      episode: episode,
      anilistId: anilistId,
      episodeNumber: episodeNumber,
      audio: audio,
      provider: provider,
    );
    final payload = res.payload;
    if (payload == null) return null;

    if (warmManifest && payload.streams.isNotEmpty) {
      final best = payload.directStreams.isNotEmpty
          ? payload.directStreams.first
          : payload.streams.first;
      if (!best.isEmbed && best.url.isNotEmpty) {
        final proxied = await AnimeLocalProxy.instance
            .proxyUrl(best.url, headers: best.headers);
        if (proxied.isNotEmpty && _warmedManifestUrls.add(proxied)) {
          if (_warmedManifestUrls.length > 40) {
            _warmedManifestUrls.remove(_warmedManifestUrls.first);
          }
          unawaited(_warmGetUrl(proxied));
        }
      }
      for (final sub in payload.subtitles.take(1)) {
        final subProxied = await AnimeLocalProxy.instance.proxyUrl(
          sub.url,
          convertSubtitleToVtt: true,
        );
        if (subProxied.isNotEmpty && _warmedManifestUrls.add(subProxied)) {
          unawaited(_warmGetUrl(subProxied));
        }
      }
    }
    return payload;
  }

  Future<void> _warmGetUrl(String url) async {
    try {
      await _client
          .get(Uri.parse(url), headers: {'User-Agent': _ua})
          .timeout(const Duration(seconds: 6));
    } catch (e) { debugPrint('ignored error: $e'); }
  }

  Future<List<AiringItem>> scheduleForDay(DateTime day) async {
    final start = DateTime(day.year, day.month, day.day);
    final end = start.add(const Duration(days: 1));
    const query = '''
      query (\$from: Int, \$to: Int) {
        Page(page: 1, perPage: 50) {
          airingSchedules(airingAt_greater: \$from, airingAt_lesser: \$to,
                          sort: TIME) {
            episode
            airingAt
            media {
              id
              title { english romaji }
              coverImage { large }
              isAdult
              genres
            }
          }
        }
      }''';
    final json = await _anilist(query, {
      'from': start.millisecondsSinceEpoch ~/ 1000,
      'to': end.millisecondsSinceEpoch ~/ 1000,
    });
    final list = (((json?['data'] as Map?)?['Page'] as Map?)?['airingSchedules']
            as List?) ??
        const [];
    final out = <AiringItem>[];
    for (final e in list.whereType<Map>()) {
      final m = e.cast<String, dynamic>();
      final media = (m['media'] as Map?)?.cast<String, dynamic>();
      if (media == null) continue;
      if (media['isAdult'] == true) continue;
      final genres = ((media['genres'] as List?) ?? const []).map((g) => '$g');
      if (genres.any((g) => g.toLowerCase() == 'hentai')) continue;
      final at = (m['airingAt'] as num?)?.toInt();
      if (at == null) continue;
      out.add(AiringItem(
        title: parseAniListMedia(media),
        episode: (m['episode'] as num?)?.toInt() ?? 0,
        airingAt: DateTime.fromMillisecondsSinceEpoch(at * 1000),
      ));
    }
    return out;
  }

  Future<List<MuseVideo>> museLatest() async {
    final r = await _get(Uri.parse(
        'https://www.youtube.com/feeds/videos.xml?channel_id=$museChannelId'));
    if (r == null) return const [];
    try {
      return parseMuseRss(r.body);
    } catch (_) {
      return const [];
    }
  }

  /// Pings all built-in Aniyomi extensions with bounded concurrency (so slow
  /// mobile connections do not starve) and falls back to a lightweight status
  /// check to distinguish Cloudflare challenges (403/503) from dead hosts.
  Future<Map<String, SourceStats>> benchmarkSources() async {
    final sources = registry.allSources;
    const batchSize = 3;
    for (var i = 0; i < sources.length; i += batchSize) {
      final batch = sources.skip(i).take(batchSize);
      await Future.wait(batch.map((src) async {
        final sw = Stopwatch()..start();
        try {
          final page = await src
              .getPopularAnime(1)
              .timeout(const Duration(seconds: 9));
          sw.stop();
          if (page.animes.isNotEmpty) {
            performance.recordSuccess(src.id, sw.elapsedMilliseconds);
            return;
          }
        } catch (_) {
          sw.stop();
        }
        // Fallback status check to detect reachable / Cloudflare-challenged sites.
        final pingSw = Stopwatch()..start();
        try {
          final res = await _client
              .get(Uri.parse(src.baseUrl), headers: {'User-Agent': _ua})
              .timeout(const Duration(seconds: 6));
          pingSw.stop();
          if (res.statusCode >= 200 && res.statusCode < 400) {
            performance.recordSuccess(src.id, pingSw.elapsedMilliseconds);
          } else if (res.statusCode == 403 || res.statusCode == 503) {
            performance.recordFailure(
              src.id,
              latencyMs: pingSw.elapsedMilliseconds,
              blocked: true,
            );
          } else {
            performance.recordFailure(src.id,
                latencyMs: pingSw.elapsedMilliseconds);
          }
        } catch (_) {
          pingSw.stop();
          performance.recordFailure(src.id,
              latencyMs: pingSw.elapsedMilliseconds);
        }
      }));
    }
    return {
      for (final s in sources) s.id: performance.statsFor(s.id),
    };
  }
}

/// Jikan (MAL) genre ids for fallback browse genres.
const Map<String, int> kJikanGenreIds = {
  'Action': 1,
  'Adventure': 2,
  'Comedy': 4,
  'Drama': 8,
  'Fantasy': 10,
  'Horror': 14,
  'Mecha': 18,
  'Music': 19,
  'Mystery': 7,
  'Psychological': 40,
  'Romance': 22,
  'Sci-Fi': 24,
  'Slice of Life': 36,
  'Sports': 30,
  'Supernatural': 37,
  'Thriller': 41,
};

String jikanBrowseQuery({
  String? search,
  Set<String> genresIn = const {},
  Set<String> genresOut = const {},
  String? format,
  String? status,
  String sort = 'POPULARITY_DESC',
  int page = 1,
}) {
  String ids(Set<String> genres) =>
      genres.map((g) => kJikanGenreIds[g]).whereType<int>().join(',');
  final (orderBy, direction) = switch (sort) {
    'SCORE_DESC' => ('score', 'desc'),
    'START_DATE_DESC' => ('start_date', 'desc'),
    'TITLE_ENGLISH' => ('title', 'asc'),
    _ => ('members', 'desc'),
  };
  final q = <String, String>{
    'limit': '24',
    'sfw': 'true',
    'page': '$page',
    'order_by': orderBy,
    'sort': direction,
    if (search != null && search.isNotEmpty) 'q': search,
    if (ids(genresIn).isNotEmpty) 'genres': ids(genresIn),
    if (ids(genresOut).isNotEmpty) 'genres_exclude': ids(genresOut),
    if (format != null) 'type': format.toLowerCase(),
    if (status != null)
      'status': switch (status) {
        'RELEASING' => 'airing',
        'FINISHED' => 'complete',
        _ => 'upcoming',
      },
  };
  return Uri(queryParameters: q).query;
}

const Map<String, String> kAnimeSortOptions = {
  'POPULARITY_DESC': 'Most popular',
  'TRENDING_DESC': 'Trending',
  'SCORE_DESC': 'Highest rated',
  'START_DATE_DESC': 'Newest',
  'TITLE_ENGLISH': 'Title A-Z',
};
