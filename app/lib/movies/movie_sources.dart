// Built-in Movie & TV Streaming Extensions & Speed Tracker (100% On-Device).
// Zero API keys: resolves IMDb & TMDB-keyed movies and TV episodes across
// verified live multi-server providers including Hindi / Multi-Audio sources,
// with bounded-concurrency latency benchmarking and Cloudflare detection.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'movie_availability.dart';
import 'movie_models.dart';

class MovieSourceDef {
  final String id;
  final String name;
  final String baseUrl;
  final String quality;
  final int priority;
  final bool supportsHindi;
  final bool isCustom;
  final bool defaultEnabled;
  final String Function(MovieItem item, String audioMode) movieUrl;
  final String Function(MovieItem item, int season, int episode, String audioMode)
      seriesUrl;

  const MovieSourceDef({
    required this.id,
    required this.name,
    required this.baseUrl,
    this.quality = 'HD',
    this.priority = 50,
    this.supportsHindi = false,
    this.isCustom = false,
    this.defaultEnabled = true,
    required this.movieUrl,
    required this.seriesUrl,
  });

  MovieStreamSource buildStream(
    MovieItem item, {
    int season = 1,
    int episode = 1,
    String audioMode = 'original',
    String? langCode,
    String? quality,
    String? subCode,
  }) {
    final rawUrl = item.isSeries
        ? seriesUrl(item, season, episode, audioMode)
        : movieUrl(item, audioMode);
    final finalUrl = applyMoviePlayerParams(
      rawUrl,
      sourceId: id,
      langCode: langCode,
      quality: quality,
      subCode: subCode,
    );
    return MovieStreamSource(
      sourceId: id,
      serverName: name,
      embedUrl: finalUrl,
      referer: '$baseUrl/',
      quality: supportsHindi ? '${this.quality} · Multi/HI' : this.quality,
    );
  }
}

String _mediaKey(MovieItem item) =>
    item.tmdbId.isNotEmpty ? item.tmdbId : item.imdbId;

String _pad2(int n) => n < 10 ? '0$n' : '$n';

/// Verified live Movie & TV servers (checked 200 OK for both Movie and TV URLs).
final List<MovieSourceDef> kBuiltInMovieSources = [
  // ---- Hindi / Multi-Audio priority servers ----
  MovieSourceDef(
    id: 'hdplay4u',
    name: 'HDPlay4u (4KHDHub)',
    baseUrl: 'https://hdplay4u.tv',
    quality: '1080p',
    priority: 112,
    supportsHindi: true,
    // Pure player-only endpoint (no site header, search bar, or 1xBet popup script).
    movieUrl: (item, _) => 'https://hdplay4u.tv/${item.imdbId}',
    seriesUrl: (item, s, e, _) =>
        'https://hdplay4u.tv/series/${item.imdbId}/s-${_pad2(s)}/ep-${_pad2(e)}',
  ),
  MovieSourceDef(
    id: 'vidzee',
    name: 'VidZee (Multi)',
    baseUrl: 'https://player.vidzee.wtf',
    quality: '1080p',
    priority: 108,
    supportsHindi: true,
    movieUrl: (item, _) =>
        'https://player.vidzee.wtf/embed/movie/${_mediaKey(item)}',
    seriesUrl: (item, s, e, _) =>
        'https://player.vidzee.wtf/embed/tv/${_mediaKey(item)}/$s/$e',
  ),
  MovieSourceDef(
    id: 'vidfast',
    name: 'VidFast (Multi)',
    baseUrl: 'https://vidfast.vc',
    quality: '1080p',
    priority: 104,
    supportsHindi: true,
    movieUrl: (item, _) =>
        'https://vidfast.vc/movie/${_mediaKey(item)}?autoPlay=true',
    seriesUrl: (item, s, e, _) =>
        'https://vidfast.vc/tv/${_mediaKey(item)}/$s/$e?autoPlay=true',
  ),
  MovieSourceDef(
    id: 'viduki_1',
    name: 'Viduki 1 (Multi)',
    baseUrl: 'https://www.viduki.net',
    quality: '1080p',
    priority: 99,
    supportsHindi: true,
    movieUrl: (item, _) =>
        'https://www.viduki.net/1/movie/${_mediaKey(item)}?id=${_mediaKey(item)}',
    seriesUrl: (item, s, e, _) =>
        'https://www.viduki.net/1/tv/${_mediaKey(item)}/$s/$e',
  ),
  // ---- High-speed HD / 1080p live servers ----
  MovieSourceDef(
    id: 'vidnest',
    name: 'VidNest',
    baseUrl: 'https://vidnest.fun',
    quality: '1080p',
    priority: 106,
    movieUrl: (item, _) =>
        'https://vidnest.fun/movie/${_mediaKey(item)}?servericon=hide&prevepisode=hide&nextepisode=hide',
    seriesUrl: (item, s, e, _) =>
        'https://vidnest.fun/tv/${_mediaKey(item)}/$s/$e?servericon=hide&prevepisode=hide&nextepisode=hide',
  ),
  MovieSourceDef(
    id: 'mapple',
    name: 'Mapple',
    baseUrl: 'https://mapple.fun',
    quality: '1080p',
    priority: 103,
    movieUrl: (item, _) => 'https://mapple.fun/watch/movie/${_mediaKey(item)}',
    seriesUrl: (item, s, e, _) =>
        'https://mapple.fun/watch/tv/${_mediaKey(item)}-$s-$e',
  ),
  MovieSourceDef(
    id: 'vidlink',
    name: 'VidLink Pro',
    baseUrl: 'https://vidlink.pro',
    quality: '1080p',
    priority: 101,
    movieUrl: (item, _) =>
        'https://vidlink.pro/movie/${_mediaKey(item)}?primaryColor=22d3ee&autoplay=true',
    seriesUrl: (item, s, e, _) =>
        'https://vidlink.pro/tv/${_mediaKey(item)}/$s/$e?primaryColor=22d3ee&autoplay=true',
  ),
  MovieSourceDef(
    id: 'vidsrc_sh',
    name: 'VidSrc SH',
    baseUrl: 'https://vidsrc.sh',
    quality: '1080p',
    priority: 97,
    movieUrl: (item, _) => 'https://vidsrc.sh/embed/movie?imdb=${item.imdbId}',
    seriesUrl: (item, s, e, _) =>
        'https://vidsrc.sh/embed/tv?imdb=${item.imdbId}&season=$s&episode=$e',
  ),
  MovieSourceDef(
    id: 'autoembed_me',
    name: 'AutoEmbed',
    baseUrl: 'https://autoembed.me',
    quality: 'HD',
    priority: 95,
    movieUrl: (item, _) =>
        'https://autoembed.me/movie/tmdb/${_mediaKey(item)}',
    seriesUrl: (item, s, e, _) =>
        'https://autoembed.me/tv/tmdb/${_mediaKey(item)}-$s-$e',
  ),
  MovieSourceDef(
    id: 'vidsrc_win',
    name: 'VidSrc WIN',
    baseUrl: 'https://vidsrc.win',
    quality: 'HD',
    priority: 93,
    movieUrl: (item, _) => 'https://vidsrc.win/movie/${_mediaKey(item)}',
    seriesUrl: (item, s, e, _) =>
        'https://vidsrc.win/tv/${_mediaKey(item)}/$s/$e',
  ),
  MovieSourceDef(
    id: 'vidsrc_to',
    name: 'VidSrc TO',
    baseUrl: 'https://vidsrc.to',
    quality: 'HD',
    priority: 91,
    movieUrl: (item, _) => 'https://vidsrc.to/embed/movie/${item.imdbId}',
    seriesUrl: (item, s, e, _) =>
        'https://vidsrc.to/embed/tv/${item.imdbId}/$s/$e',
  ),
  MovieSourceDef(
    id: 'vidsrc_su',
    name: 'VidSrc SU',
    baseUrl: 'https://vidsrc.su',
    quality: 'HD',
    priority: 89,
    movieUrl: (item, _) => 'https://vidsrc.su/embed/movie/${_mediaKey(item)}',
    seriesUrl: (item, s, e, _) =>
        'https://vidsrc.su/embed/tv/${_mediaKey(item)}/$s/$e',
  ),
  MovieSourceDef(
    id: 'viduki_2',
    name: 'Viduki 2',
    baseUrl: 'https://www.viduki.net',
    quality: 'HD',
    priority: 86,
    movieUrl: (item, _) =>
        'https://www.viduki.net/2/movie/${_mediaKey(item)}?id=${_mediaKey(item)}',
    seriesUrl: (item, s, e, _) =>
        'https://www.viduki.net/2/tv/${_mediaKey(item)}/$s/$e',
  ),
  MovieSourceDef(
    id: 'nontongo',
    name: 'NontonGo',
    baseUrl: 'https://www.nontongo.win',
    quality: 'HD',
    priority: 84,
    // Direct player endpoint on usa.nontongo.win skips the v2.0 landing page
    // and its manual server-picker click wall.
    movieUrl: (item, _) =>
        'https://usa.nontongo.win/embed/movie/${_mediaKey(item)}?autoplay=true',
    seriesUrl: (item, s, e, _) =>
        'https://usa.nontongo.win/embed/tv/${_mediaKey(item)}/$s/$e?autoplay=true',
  ),
  MovieSourceDef(
    id: 'cinesrc',
    name: 'CineSrc',
    baseUrl: 'https://cinesrc.st',
    quality: 'HD',
    priority: 82,
    movieUrl: (item, _) => 'https://cinesrc.st/embed/movie/${_mediaKey(item)}',
    seriesUrl: (item, s, e, _) =>
        'https://cinesrc.st/embed/tv/${_mediaKey(item)}?s=$s&e=$e',
  ),
  MovieSourceDef(
    id: '2embed',
    name: '2Embed',
    baseUrl: 'https://www.2embed.cc',
    quality: 'HD',
    priority: 80,
    movieUrl: (item, _) => 'https://www.2embed.cc/embed/${item.imdbId}',
    seriesUrl: (item, s, e, _) =>
        'https://www.2embed.cc/embedtv/${item.imdbId}&s=$s&e=$e',
  ),
  MovieSourceDef(
    id: 'flixmet',
    name: 'Flixmet (Bangla)',
    baseUrl: 'https://flixmet.top',
    quality: 'HD',
    priority: 78,
    movieUrl: (item, _) =>
        'https://flixmet.top/?s=${Uri.encodeQueryComponent(item.title)}',
    seriesUrl: (item, s, e, _) =>
        'https://flixmet.top/?s=${Uri.encodeQueryComponent(item.title)}',
  ),
  MovieSourceDef(
    id: 'vidprime',
    name: 'VidPrime',
    baseUrl: 'https://vidprime.top',
    quality: '1080p',
    priority: 98,
    movieUrl: (item, _) => 'https://vidprime.top/movie/${item.imdbId}',
    seriesUrl: (item, s, e, _) =>
        'https://vidprime.top/tv/${item.imdbId}/$s/$e',
  ),
  MovieSourceDef(
    id: 'primesrc',
    name: 'PrimeSrc (Multi)',
    baseUrl: 'https://primesrc.me',
    quality: '1080p',
    priority: 96,
    supportsHindi: true,
    movieUrl: (item, _) =>
        'https://primesrc.me/embed/movie?imdb=${item.imdbId}',
    seriesUrl: (item, s, e, _) =>
        'https://primesrc.me/embed/tv?imdb=${item.imdbId}&season=$s&episode=$e',
  ),
  MovieSourceDef(
    id: 'vidcore',
    name: 'VidCore',
    baseUrl: 'https://vidcore.io',
    quality: '1080p',
    priority: 94,
    movieUrl: (item, _) => 'https://vidcore.io/movie/${_mediaKey(item)}',
    seriesUrl: (item, s, e, _) =>
        'https://vidcore.io/tv/${_mediaKey(item)}/$s/$e',
  ),
  MovieSourceDef(
    id: 'vidrock',
    name: 'VidRock',
    baseUrl: 'https://vidrock.net',
    quality: '1080p',
    priority: 92,
    movieUrl: (item, _) => 'https://vidrock.net/movie/${_mediaKey(item)}',
    seriesUrl: (item, s, e, _) =>
        'https://vidrock.net/tv/${_mediaKey(item)}/$s/$e',
  ),
  MovieSourceDef(
    id: 'cinemaos',
    name: 'CinemaOS',
    baseUrl: 'https://cinemaos.tech',
    quality: '1080p',
    priority: 90,
    movieUrl: (item, _) => 'https://cinemaos.tech/player/${_mediaKey(item)}',
    seriesUrl: (item, s, e, _) =>
        'https://cinemaos.tech/player/${_mediaKey(item)}/$s/$e',
  ),
  MovieSourceDef(
    id: 'vidapi_xyz',
    name: 'VidAPI',
    baseUrl: 'https://vidapi.site',
    quality: 'HD',
    priority: 88,
    movieUrl: (item, _) =>
        'https://vidapi.site/embed/movie/${_mediaKey(item)}',
    seriesUrl: (item, s, e, _) =>
        'https://vidapi.site/embed/tv/${_mediaKey(item)}&s=$s&e=$e',
  ),
  MovieSourceDef(
    id: 'anyembed',
    name: 'AnyEmbed',
    baseUrl: 'https://anyembed.xyz',
    quality: 'HD',
    priority: 87,
    movieUrl: (item, _) => 'https://anyembed.xyz/movie/${_mediaKey(item)}',
    seriesUrl: (item, s, e, _) =>
        'https://anyembed.xyz/tv/${_mediaKey(item)}/$s/$e',
  ),
  MovieSourceDef(
    id: 'viduki_3',
    name: 'Viduki 3',
    baseUrl: 'https://www.viduki.net',
    quality: 'HD',
    priority: 85,
    movieUrl: (item, _) =>
        'https://www.viduki.net/3/movie/${_mediaKey(item)}?id=${_mediaKey(item)}',
    seriesUrl: (item, s, e, _) =>
        'https://www.viduki.net/3/tv/${_mediaKey(item)}/$s/$e',
  ),
  MovieSourceDef(
    id: 'viduki_4',
    name: 'Viduki 4',
    baseUrl: 'https://www.viduki.net',
    quality: 'HD',
    priority: 83,
    movieUrl: (item, _) =>
        'https://www.viduki.net/4/movie/${_mediaKey(item)}?id=${_mediaKey(item)}',
    seriesUrl: (item, s, e, _) =>
        'https://www.viduki.net/4/tv/${_mediaKey(item)}/$s/$e',
  ),
  // Optional Cloudflare-gated mirrors (disabled by default; toggleable in Extensions)
  MovieSourceDef(
    id: 'multiembed',
    name: 'SuperEmbed (CF)',
    baseUrl: 'https://multiembed.mov',
    quality: '1080p',
    priority: 60,
    supportsHindi: true,
    defaultEnabled: false,
    movieUrl: (item, _) => 'https://multiembed.mov/?video_id=${item.imdbId}',
    seriesUrl: (item, s, e, _) =>
        'https://multiembed.mov/?video_id=${item.imdbId}&s=$s&e=$e',
  ),
  MovieSourceDef(
    id: 'vidsrc_cc',
    name: 'VidSrc CC (CF)',
    baseUrl: 'https://vidsrc.cc',
    quality: '1080p',
    priority: 58,
    defaultEnabled: false,
    movieUrl: (item, _) =>
        'https://vidsrc.cc/v2/embed/movie/${_mediaKey(item)}',
    seriesUrl: (item, s, e, _) =>
        'https://vidsrc.cc/v2/embed/tv/${_mediaKey(item)}/$s/$e',
  ),
  MovieSourceDef(
    id: 'vidplus',
    name: 'VidPlus (CF)',
    baseUrl: 'https://player.vidplus.to',
    quality: '1080p',
    priority: 56,
    defaultEnabled: false,
    movieUrl: (item, _) =>
        'https://player.vidplus.to/embed/movie/${_mediaKey(item)}',
    seriesUrl: (item, s, e, _) =>
        'https://player.vidplus.to/embed/tv/${_mediaKey(item)}/$s/$e',
  ),
];

String _deriveHttpOrigin(String rawUrl) {
  final trimmed = rawUrl.trim();
  if (trimmed.isEmpty) return '';
  final withScheme =
      trimmed.startsWith('http://') || trimmed.startsWith('https://')
          ? trimmed
          : 'https://$trimmed';
  try {
    final uri = Uri.parse(withScheme.replaceAll(RegExp(r'\{[^}]+\}'), 'x'));
    if (!uri.hasScheme || uri.host.isEmpty) return '';
    return '${uri.scheme}://${uri.host}${uri.hasPort ? ':${uri.port}' : ''}';
  } catch (_) {
    return '';
  }
}

bool isValidHttpUrlTemplate(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return false;
  if (!trimmed.startsWith('http://') && !trimmed.startsWith('https://')) {
    return false;
  }
  try {
    final uri = Uri.parse(trimmed.replaceAll(RegExp(r'\{[^}]+\}'), 'test'));
    return (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty;
  } catch (_) {
    return false;
  }
}

String _expandMovieTemplate(
  String template,
  MovieItem item, {
  int season = 1,
  int episode = 1,
}) {
  final mediaId = _mediaKey(item);
  return template
      .replaceAll('{imdb}', item.imdbId)
      .replaceAll('{tmdb}', item.tmdbId.isNotEmpty ? item.tmdbId : item.imdbId)
      .replaceAll('{id}', mediaId)
      .replaceAll('{title}', Uri.encodeComponent(item.title))
      .replaceAll('{year}', Uri.encodeComponent(item.year))
      .replaceAll('{season}', '$season')
      .replaceAll('{episode}', '$episode')
      .replaceAll('{s2}', _pad2(season))
      .replaceAll('{e2}', _pad2(episode));
}

/// User-defined Movie & TV server template stored locally in SharedPreferences.
class CustomMovieSourceConfig {
  final String id;
  final String name;
  final String baseUrl;
  final String movieUrlTemplate;
  final String seriesUrlTemplate;
  final String quality;
  final bool supportsHindi;
  final int priority;

  const CustomMovieSourceConfig({
    required this.id,
    required this.name,
    required this.baseUrl,
    required this.movieUrlTemplate,
    this.seriesUrlTemplate = '',
    this.quality = 'HD',
    this.supportsHindi = false,
    this.priority = 95,
  });

  MovieSourceDef toSourceDef() {
    final origin = baseUrl.isNotEmpty
        ? baseUrl
        : _deriveHttpOrigin(movieUrlTemplate);
    final effectiveSeries = seriesUrlTemplate.trim().isNotEmpty
        ? seriesUrlTemplate.trim()
        : movieUrlTemplate.trim();
    return MovieSourceDef(
      id: id,
      name: name,
      baseUrl: origin,
      quality: quality.isNotEmpty ? quality : 'HD',
      priority: priority,
      supportsHindi: supportsHindi,
      isCustom: true,
      defaultEnabled: true,
      movieUrl: (item, _) => _expandMovieTemplate(movieUrlTemplate, item),
      seriesUrl: (item, s, e, _) => _expandMovieTemplate(
        effectiveSeries,
        item,
        season: s,
        episode: e,
      ),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'baseUrl': baseUrl,
        'movieUrl': movieUrlTemplate,
        'seriesUrl': seriesUrlTemplate,
        'quality': quality,
        'supportsHindi': supportsHindi,
        'priority': priority,
      };

  static String generateId(String name) {
    final slug = name
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    final prefix = slug.isEmpty ? 'server' : (slug.length > 20 ? slug.substring(0, 20) : slug);
    return 'custom_${prefix}_${DateTime.now().millisecondsSinceEpoch}';
  }

  factory CustomMovieSourceConfig.fromJson(Map<String, dynamic> j) {
    final name = '${j['name'] ?? ''}'.trim();
    final movieUrl =
        '${j['movieUrl'] ?? j['movieUrlTemplate'] ?? j['url'] ?? ''}'.trim();
    final seriesUrl =
        '${j['seriesUrl'] ?? j['seriesUrlTemplate'] ?? ''}'.trim();
    final rawBase = '${j['baseUrl'] ?? ''}'.trim();
    final baseUrl = rawBase.isNotEmpty ? rawBase : _deriveHttpOrigin(movieUrl);
    final rawId = '${j['id'] ?? ''}'.trim();
    final id = rawId.isNotEmpty
        ? (rawId.startsWith('custom_') ? rawId : 'custom_$rawId')
        : generateId(name);
    return CustomMovieSourceConfig(
      id: id,
      name: name,
      baseUrl: baseUrl,
      movieUrlTemplate: movieUrl,
      seriesUrlTemplate: seriesUrl,
      quality: '${j['quality'] ?? 'HD'}'.trim(),
      supportsHindi: j['supportsHindi'] == true || j['hindi'] == true,
      priority: (j['priority'] as num?)?.toInt() ?? 95,
    );
  }
}

/// Parses a JSON array (or `{ "sources": [...] }` / `{ "servers": [...] }`)
/// into validated [CustomMovieSourceConfig] entries.
List<CustomMovieSourceConfig> parseCustomMovieSourcesJson(String raw) {
  final decoded = jsonDecode(raw);
  final List<dynamic> list;
  if (decoded is List) {
    list = decoded;
  } else if (decoded is Map) {
    final candidate =
        decoded['sources'] ?? decoded['servers'] ?? decoded['items'];
    if (candidate is List) {
      list = candidate;
    } else {
      list = [decoded];
    }
  } else {
    return const [];
  }
  final out = <CustomMovieSourceConfig>[];
  for (final item in list) {
    if (item is! Map) continue;
    final cfg = CustomMovieSourceConfig.fromJson(
      item.cast<String, dynamic>(),
    );
    if (cfg.name.isEmpty) continue;
    if (!isValidHttpUrlTemplate(cfg.movieUrlTemplate)) continue;
    if (cfg.seriesUrlTemplate.isNotEmpty &&
        !isValidHttpUrlTemplate(cfg.seriesUrlTemplate)) {
      continue;
    }
    out.add(cfg);
  }
  return out;
}

class MovieSourcePing {
  final int? latencyMs;
  final bool? ok;
  final bool blocked; // HTTP 403/503 Cloudflare/bot check (may still play in WebView)
  final DateTime? checkedAt;

  const MovieSourcePing({
    this.latencyMs,
    this.ok,
    this.blocked = false,
    this.checkedAt,
  });
}

class MovieExtensionManager extends ChangeNotifier {
  MovieExtensionManager._();
  static final MovieExtensionManager instance = MovieExtensionManager._();

  static const _kEnabled = 'xcomix_movie_sources_enabled_v5';
  static const _kPrimary = 'xcomix_movie_source_primary_v1';
  static const _kAudioMode = 'xcomix_movie_audio_mode_v1';
  static const _kPreferredAudioLang = 'xcomix_movie_preferred_lang_v1';
  static const _kCustomSources = 'xcomix_custom_movie_sources_v1';
  static const _ua =
      'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/124.0 Mobile Safari/537.36';

  bool _loaded = false;
  bool _benchmarking = false;
  Set<String> _enabledIds = kBuiltInMovieSources
      .where((s) => s.defaultEnabled)
      .map((s) => s.id)
      .toSet();
  List<CustomMovieSourceConfig> _customConfigs = [];
  String? _primaryId;
  String _audioMode = 'original'; // 'original' | 'hindi'
  String _preferredAudioLang = ''; // '' = Original (auto), or ISO code e.g. 'en', 'hi', 'bn'
  final Map<String, MovieSourcePing> _pings = {};

  bool get isBenchmarking => _benchmarking;
  String? get primaryId => _primaryId;
  String get audioMode => _audioMode;
  String get preferredAudioLang => _preferredAudioLang;
  bool get preferHindi => _audioMode == 'hindi' || _preferredAudioLang == 'hi';

  List<CustomMovieSourceConfig> get customConfigs =>
      List.unmodifiable(_customConfigs);
  List<MovieSourceDef> get customSources =>
      List.unmodifiable(_customConfigs.map((c) => c.toSourceDef()));
  List<MovieSourceDef> get builtInSources =>
      List.unmodifiable(kBuiltInMovieSources);
  List<MovieSourceDef> get allSources => List.unmodifiable([
        ...kBuiltInMovieSources,
        ..._customConfigs.map((c) => c.toSourceDef()),
      ]);

  CustomMovieSourceConfig? customConfigById(String id) {
    for (final c in _customConfigs) {
      if (c.id == id) return c;
    }
    return null;
  }

  bool isEnabled(String id) => _enabledIds.contains(id);
  MovieSourcePing pingFor(String id) => _pings[id] ?? const MovieSourcePing();

  List<MovieSourceDef> get enabledSources {
    final list = allSources.where((s) => isEnabled(s.id)).toList();
    list.sort((a, b) {
      if (_primaryId != null) {
        if (a.id == _primaryId && b.id != _primaryId) return -1;
        if (b.id == _primaryId && a.id != _primaryId) return 1;
      }
      if (preferHindi && a.supportsHindi != b.supportsHindi) {
        return a.supportsHindi ? -1 : 1;
      }
      final ap = _pings[a.id];
      final bp = _pings[b.id];
      int statusRank(MovieSourcePing? p) {
        if (p?.ok == true) return 0;
        if (p?.blocked == true) return 1;
        if (p?.ok == null) return 2;
        return 3;
      }

      final sCmp = statusRank(ap).compareTo(statusRank(bp));
      if (sCmp != 0) return sCmp;
      if (ap?.ok == true &&
          bp?.ok == true &&
          ap?.latencyMs != null &&
          bp?.latencyMs != null) {
        final cmp = ap!.latencyMs!.compareTo(bp!.latencyMs!);
        if (cmp != 0) return cmp;
      }
      return b.priority.compareTo(a.priority);
    });
    return list;
  }

  List<MovieStreamSource> streamsFor(
    MovieItem item, {
    int season = 1,
    int episode = 1,
    String? audioMode,
    String? langCode,
    String? quality,
    String? subCode,
  }) {
    final mode = audioMode ?? _audioMode;
    return enabledSources
        .map((s) => s.buildStream(
              item,
              season: season,
              episode: episode,
              audioMode: mode,
              langCode: langCode,
              quality: quality,
              subCode: subCode,
            ))
        .toList();
  }

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final rawCustom = prefs.getString(_kCustomSources);
      if (rawCustom != null && rawCustom.isNotEmpty) {
        _customConfigs = parseCustomMovieSourcesJson(rawCustom);
      }
      final saved = prefs.getStringList(_kEnabled);
      if (saved != null && saved.isNotEmpty) {
        final validIds = allSources.map((s) => s.id).toSet();
        final filtered = saved.where(validIds.contains).toSet();
        if (filtered.isNotEmpty) _enabledIds = filtered;
      }
      final prim = prefs.getString(_kPrimary);
      if (prim != null && prim.isNotEmpty) _primaryId = prim;
      final savedAudio = prefs.getString(_kAudioMode);
      if (savedAudio == 'hindi' || savedAudio == 'original') {
        _audioMode = savedAudio!;
      }
      final savedLang = prefs.getString(_kPreferredAudioLang);
      if (savedLang != null) {
        _preferredAudioLang = savedLang.trim().toLowerCase();
      }
    } catch (e) { debugPrint('ignored error: $e'); }
    notifyListeners();
  }

  Future<void> _persistCustom() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _kCustomSources,
        jsonEncode(_customConfigs.map((c) => c.toJson()).toList()),
      );
      await prefs.setStringList(_kEnabled, _enabledIds.toList());
    } catch (e) { debugPrint('ignored error: $e'); }
  }

  Future<bool> addCustomSource(CustomMovieSourceConfig cfg) async {
    await ensureLoaded();
    if (cfg.name.trim().isEmpty) return false;
    if (!isValidHttpUrlTemplate(cfg.movieUrlTemplate)) return false;
    if (cfg.seriesUrlTemplate.isNotEmpty &&
        !isValidHttpUrlTemplate(cfg.seriesUrlTemplate)) {
      return false;
    }
    final normalized = CustomMovieSourceConfig(
      id: cfg.id.isNotEmpty
          ? cfg.id
          : CustomMovieSourceConfig.generateId(cfg.name),
      name: cfg.name.trim(),
      baseUrl: cfg.baseUrl.trim().isNotEmpty
          ? cfg.baseUrl.trim()
          : _deriveHttpOrigin(cfg.movieUrlTemplate),
      movieUrlTemplate: cfg.movieUrlTemplate.trim(),
      seriesUrlTemplate: cfg.seriesUrlTemplate.trim(),
      quality: cfg.quality.trim().isEmpty ? 'HD' : cfg.quality.trim(),
      supportsHindi: cfg.supportsHindi,
      priority: cfg.priority,
    );
    _customConfigs = [
      ..._customConfigs.where((c) => c.id != normalized.id),
      normalized,
    ];
    _enabledIds.add(normalized.id);
    notifyListeners();
    await _persistCustom();
    return true;
  }

  Future<bool> updateCustomSource(CustomMovieSourceConfig cfg) async {
    await ensureLoaded();
    if (!_customConfigs.any((c) => c.id == cfg.id)) {
      return addCustomSource(cfg);
    }
    if (cfg.name.trim().isEmpty) return false;
    if (!isValidHttpUrlTemplate(cfg.movieUrlTemplate)) return false;
    if (cfg.seriesUrlTemplate.isNotEmpty &&
        !isValidHttpUrlTemplate(cfg.seriesUrlTemplate)) {
      return false;
    }
    final normalized = CustomMovieSourceConfig(
      id: cfg.id,
      name: cfg.name.trim(),
      baseUrl: cfg.baseUrl.trim().isNotEmpty
          ? cfg.baseUrl.trim()
          : _deriveHttpOrigin(cfg.movieUrlTemplate),
      movieUrlTemplate: cfg.movieUrlTemplate.trim(),
      seriesUrlTemplate: cfg.seriesUrlTemplate.trim(),
      quality: cfg.quality.trim().isEmpty ? 'HD' : cfg.quality.trim(),
      supportsHindi: cfg.supportsHindi,
      priority: cfg.priority,
    );
    _customConfigs = _customConfigs
        .map((c) => c.id == normalized.id ? normalized : c)
        .toList();
    _pings.remove(normalized.id);
    notifyListeners();
    await _persistCustom();
    return true;
  }

  Future<void> removeCustomSource(String id) async {
    await ensureLoaded();
    _customConfigs = _customConfigs.where((c) => c.id != id).toList();
    _enabledIds.remove(id);
    _pings.remove(id);
    if (_primaryId == id) _primaryId = null;
    notifyListeners();
    await _persistCustom();
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_primaryId == null) await prefs.remove(_kPrimary);
    } catch (e) { debugPrint('ignored error: $e'); }
  }

  Future<int> importCustomSourcesJson(String raw) async {
    await ensureLoaded();
    final parsed = parseCustomMovieSourcesJson(raw);
    if (parsed.isEmpty) return 0;
    final byId = {for (final c in _customConfigs) c.id: c};
    for (final cfg in parsed) {
      byId[cfg.id] = cfg;
      _enabledIds.add(cfg.id);
    }
    _customConfigs = byId.values.toList();
    notifyListeners();
    await _persistCustom();
    return parsed.length;
  }

  Future<int> importCustomSourcesFromUrl(
    String rawUrl, {
    http.Client? client,
  }) async {
    var u = rawUrl.trim();
    if (!u.startsWith('http://') && !u.startsWith('https://')) {
      u = 'https://$u';
    }
    final ownsClient = client == null;
    final httpClient = client ?? http.Client();
    try {
      final res = await httpClient
          .get(Uri.parse(u), headers: {'User-Agent': _ua})
          .timeout(const Duration(seconds: 15));
      if (res.statusCode != 200 || res.body.isEmpty) return 0;
      return await importCustomSourcesJson(res.body);
    } finally {
      if (ownsClient) httpClient.close();
    }
  }

  String exportCustomSourcesJson() {
    return const JsonEncoder.withIndent('  ')
        .convert(_customConfigs.map((c) => c.toJson()).toList());
  }

  Future<void> setAudioMode(String mode) async {
    final next = mode == 'hindi' ? 'hindi' : 'original';
    if (_audioMode == next && _preferredAudioLang == (next == 'hindi' ? 'hi' : '')) {
      return;
    }
    _audioMode = next;
    _preferredAudioLang = next == 'hindi' ? 'hi' : '';
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kAudioMode, next);
      await prefs.setString(_kPreferredAudioLang, _preferredAudioLang);
    } catch (e) { debugPrint('ignored error: $e'); }
  }

  Future<void> setPreferredAudioLang(String code) async {
    final next = code.trim().toLowerCase();
    final nextMode = next == 'hi' ? 'hindi' : 'original';
    if (_preferredAudioLang == next && _audioMode == nextMode) return;
    _preferredAudioLang = next;
    _audioMode = nextMode;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kPreferredAudioLang, next);
      await prefs.setString(_kAudioMode, nextMode);
    } catch (e) { debugPrint('ignored error: $e'); }
  }

  Future<void> toggleSource(String id, bool enabled) async {
    await ensureLoaded();
    if (enabled) {
      _enabledIds.add(id);
    } else if (_enabledIds.length > 1) {
      _enabledIds.remove(id);
      if (_primaryId == id) _primaryId = null;
    }
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_kEnabled, _enabledIds.toList());
      if (_primaryId == null) {
        await prefs.remove(_kPrimary);
      }
    } catch (e) { debugPrint('ignored error: $e'); }
  }

  Future<void> setPrimary(String? id) async {
    await ensureLoaded();
    _primaryId = (id != null && id.isNotEmpty) ? id : null;
    if (_primaryId != null) _enabledIds.add(_primaryId!);
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_primaryId == null) {
        await prefs.remove(_kPrimary);
      } else {
        await prefs.setString(_kPrimary, _primaryId!);
        await prefs.setStringList(_kEnabled, _enabledIds.toList());
      }
    } catch (e) { debugPrint('ignored error: $e'); }
  }

  /// Pings movie servers with bounded concurrency so mobile connections do not
  /// starve, distinguishing reachable (200-399), Cloudflare-protected (403/503),
  /// and truly offline hosts.
  Future<void> benchmarkAll({http.Client? client}) async {
    if (_benchmarking) return;
    _benchmarking = true;
    notifyListeners();
    final ownsClient = client == null;
    final httpClient = client ?? http.Client();
    final sources = allSources;
    const batchSize = 4;
    try {
      for (var i = 0; i < sources.length; i += batchSize) {
        final batch = sources.skip(i).take(batchSize);
        await Future.wait(batch.map((src) async {
          final sw = Stopwatch()..start();
          try {
            final res = await httpClient
                .get(Uri.parse(src.baseUrl), headers: {'User-Agent': _ua})
                .timeout(const Duration(seconds: 8));
            sw.stop();
            final ok = res.statusCode >= 200 && res.statusCode < 400;
            final blocked = res.statusCode == 403 || res.statusCode == 503;
            _pings[src.id] = MovieSourcePing(
              latencyMs: sw.elapsedMilliseconds,
              ok: ok,
              blocked: blocked,
              checkedAt: DateTime.now(),
            );
          } catch (_) {
            sw.stop();
            _pings[src.id] = MovieSourcePing(
              latencyMs: sw.elapsedMilliseconds,
              ok: false,
              blocked: false,
              checkedAt: DateTime.now(),
            );
          }
        }));
        notifyListeners();
      }
    } finally {
      if (ownsClient) httpClient.close();
      _benchmarking = false;
      notifyListeners();
    }
  }
}

/// Sources whose embed endpoint requires a numeric TMDB ID rather than an
/// IMDb `tt...` identifier.
bool movieSourceRequiresTmdbId(String sourceId) =>
    sourceId == 'cinesrc' || sourceId == 'nontongo';

/// Alternate player URL for NontonGo when the direct `usa.nontongo.win`
/// endpoint is unreachable or blocked.
String nontongoFallbackUrl(MovieItem item, {int season = 1, int episode = 1}) {
  final key = _mediaKey(item);
  if (item.isSeries) {
    return 'https://www.nontongo.win/embed/tv/$key/$season/$episode';
  }
  return 'https://www.nontongo.win/embed/movie/$key';
}

class FlixmetMirror {
  final String label;
  final String embedUrl;
  final String referer;

  const FlixmetMirror({
    required this.label,
    required this.embedUrl,
    this.referer = 'https://flixmet.top/',
  });
}

class FlixmetResult {
  final bool found;
  final String pageUrl;
  final String matchedTitle;
  final List<FlixmetMirror> mirrors;
  final List<MovieLanguageTrack> languages;
  final String note;

  const FlixmetResult({
    required this.found,
    this.pageUrl = '',
    this.matchedTitle = '',
    this.mirrors = const [],
    this.languages = const [],
    this.note = '',
  });
}

/// Resolves real `https://flixplayer.top/embed/<uuid>` player URLs from
/// `https://flixmet.top/` so playback opens directly in the clean player
/// instead of dumping users on a WordPress search results page.
class FlixmetResolver {
  FlixmetResolver._();

  static const String _origin = 'https://flixmet.top';
  static const String _ua =
      'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36';

  static final Map<String, FlixmetResult> _cache = {};

  static void clearCache() => _cache.clear();

  static String _cacheKey(MovieItem item, int season, int episode) =>
      '${item.id}|s$season|e$episode';

  static String _decodeHtmlEntities(String input) => input
      .replaceAll('&#038;', '&')
      .replaceAll('&amp;', '&')
      .replaceAll('&#8211;', '-')
      .replaceAll('&#8212;', '-')
      .replaceAll('&#8217;', "'")
      .replaceAll('&#8220;', '"')
      .replaceAll('&#8221;', '"')
      .replaceAll('&quot;', '"')
      .replaceAll('&#039;', "'")
      .replaceAll('&nbsp;', ' ');

  static List<String> _tokens(String text) {
    final cleaned = _decodeHtmlEntities(text)
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ');
    const stop = {
      'the',
      'a',
      'an',
      'of',
      'and',
      'movie',
      'download',
      'watch',
      'free',
      'gdrive',
      'hd',
      'web',
      'dl',
      'bluray',
      '480p',
      '720p',
      '1080p',
      '2160p',
      '4k',
      'dual',
      'audio',
      'org',
      'dub',
      'hindi',
      'eng',
      'english',
      'bangla',
      'bengali',
      'tamil',
      'telugu',
      'pre',
      'imax',
      'season',
      'episode',
      'complete',
    };
    return cleaned
        .split(RegExp(r'\s+'))
        .where((w) => w.length >= 2 && !stop.contains(w))
        .toList();
  }

  static int _scoreCandidate(String rawTitle, MovieItem item) {
    final decoded = _decodeHtmlEntities(rawTitle);
    final lower = decoded.toLowerCase();
    final itemTitle = item.title.trim().toLowerCase();
    if (itemTitle.isEmpty) return -1;

    final queryTokens = _tokens(itemTitle);
    if (queryTokens.isEmpty) return -1;

    // Strip common SEO suffixes like "Movie Download (2024)..."
    final cutIdx = lower.indexOf('movie download');
    final head = (cutIdx > 0 ? lower.substring(0, cutIdx) : lower).trim();

    final headTokens = _tokens(head).toSet();
    final allTokens = _tokens(lower).toSet();
    var matched = 0;
    for (final t in queryTokens) {
      if (headTokens.contains(t) || allTokens.contains(t)) {
        matched++;
      }
    }
    if (matched == 0) return -1;
    final ratio = matched / queryTokens.length;
    if (queryTokens.length >= 2 && ratio < 0.6) return -1;
    if (queryTokens.length == 1 && !headTokens.contains(queryTokens.first)) {
      return -1;
    }

    var score = (ratio * 100).round();
    if (head == itemTitle) score += 80;
    if (head.startsWith(itemTitle)) score += 35;

    final year = item.year.replaceAll(RegExp(r'[^0-9]'), '');
    if (year.length == 4) {
      if (lower.contains(year)) {
        score += 40;
      } else {
        score -= 10;
      }
    }
    final looksTv = lower.contains('season') || lower.contains('episode');
    if (item.isSeries == looksTv) score += 20;
    return score;
  }

  static List<MovieLanguageTrack> _detectLanguages(String title) {
    final lower = title.toLowerCase();
    final out = <MovieLanguageTrack>[];
    final seen = <String>{};
    void add(String code, String name) {
      if (seen.add(code)) {
        out.add(MovieLanguageTrack(code: code, name: name));
      }
    }

    if (lower.contains('bangla') || lower.contains('bengali')) {
      add('bn', 'Bangla');
    }
    if (lower.contains('hindi')) add('hi', 'Hindi');
    if (lower.contains('eng')) add('en', 'English');
    if (lower.contains('tamil')) add('ta', 'Tamil');
    if (lower.contains('telugu')) add('te', 'Telugu');
    if (lower.contains('malayalam')) add('ml', 'Malayalam');
    if (lower.contains('kannada')) add('kn', 'Kannada');
    return out;
  }

  static List<String> _extractEmbedUrls(String html) {
    final out = <String>[];
    final seen = <String>{};
    final iframeRe =
        RegExp(r'''<iframe[^>]+src=["']([^"']+)["']''', caseSensitive: false);
    for (final m in iframeRe.allMatches(html)) {
      var url = _decodeHtmlEntities((m.group(1) ?? '').trim());
      if (url.isEmpty) continue;
      if (url.startsWith('//')) url = 'https:$url';
      if (!url.startsWith('http')) continue;
      final lower = url.toLowerCase();
      if (lower.contains('youtube.com/embed') ||
          lower.contains('youtu.be') ||
          lower.contains('facebook.com') ||
          lower.contains('googletagmanager')) {
        continue;
      }
      if (seen.add(url)) out.add(url);
    }
    // Prefer flixplayer.top embeds first.
    out.sort((a, b) {
      final af = a.toLowerCase().contains('flixplayer') ? 0 : 1;
      final bf = b.toLowerCase().contains('flixplayer') ? 0 : 1;
      return af.compareTo(bf);
    });
    return out;
  }

  static String? _pickEpisodeUrl(String seriesHtml, int season, int episode) {
    final epsRe = RegExp(
      r'''href=["'](https://flixmet\.top/eps/[^"']+)["']''',
      caseSensitive: false,
    );
    final urls = epsRe
        .allMatches(seriesHtml)
        .map((m) => (m.group(1) ?? '').trim())
        .where((u) => u.isNotEmpty)
        .toSet()
        .toList();
    if (urls.isEmpty) return null;

    String? bestUrl;
    var bestScore = -1;
    final rangeRe = RegExp(r'episode-(\d+)-(\d+)', caseSensitive: false);
    final singleRe = RegExp(r'episode-(\d+)', caseSensitive: false);
    final seasonRe = RegExp(r'season-(\d+)', caseSensitive: false);

    for (final url in urls) {
      final lower = url.toLowerCase();
      var score = 0;
      final sm = seasonRe.firstMatch(lower);
      if (sm != null) {
        final sNum = int.tryParse(sm.group(1) ?? '');
        if (sNum == season) {
          score += 50;
        } else if (sNum != null) {
          continue;
        }
      }
      final rm = rangeRe.firstMatch(lower);
      if (rm != null) {
        final a = int.tryParse(rm.group(1) ?? '') ?? 0;
        final b = int.tryParse(rm.group(2) ?? '') ?? 0;
        if (episode >= a && episode <= b) {
          score += 100;
        }
      } else {
        final em = singleRe.firstMatch(lower);
        if (em != null) {
          final eNum = int.tryParse(em.group(1) ?? '');
          if (eNum == episode) score += 120;
        }
      }
      if (score > bestScore) {
        bestScore = score;
        bestUrl = url;
      }
    }
    return bestScore > 0 ? bestUrl : null;
  }

  static Future<String?> _getHtml(
    http.Client client,
    String url, {
    String referer = '$_origin/',
    Duration timeout = const Duration(seconds: 7),
  }) async {
    try {
      final res = await client.get(
        Uri.parse(url),
        headers: {
          'User-Agent': _ua,
          'Referer': referer,
          'Accept': 'text/html,application/xhtml+xml,*/*',
        },
      ).timeout(timeout);
      if (res.statusCode >= 200 && res.statusCode < 300) {
        return res.body;
      }
    } catch (e) { debugPrint('ignored error: $e'); }
    return null;
  }

  static Future<FlixmetResult> resolve(
    MovieItem item, {
    int season = 1,
    int episode = 1,
    http.Client? client,
  }) async {
    final key = _cacheKey(item, season, episode);
    final cached = _cache[key];
    if (cached != null) return cached;

    final ownsClient = client == null;
    final httpClient = client ?? http.Client();
    try {
      final query = item.title.trim();
      if (query.isEmpty) {
        return const FlixmetResult(found: false, note: 'Missing title');
      }

      final searchUrl =
          '$_origin/?s=${Uri.encodeQueryComponent(query)}';
      final searchHtml = await _getHtml(httpClient, searchUrl);
      if (searchHtml == null || searchHtml.isEmpty) {
        return const FlixmetResult(
          found: false,
          note: 'Flixmet did not respond',
        );
      }

      final entryRe = RegExp(
        r'''<h2[^>]*class=["'][^"']*entry-title[^"']*["'][^>]*>\s*<a[^>]+href=["']([^"']+)["'][^>]*>(.*?)</a>''',
        caseSensitive: false,
        dotAll: true,
      );
      String? bestPage;
      var bestTitle = '';
      var bestScore = -1;
      for (final m in entryRe.allMatches(searchHtml)) {
        final href = (m.group(1) ?? '').trim();
        final rawT =
            (m.group(2) ?? '').replaceAll(RegExp(r'<[^>]+>'), ' ').trim();
        if (!href.startsWith(_origin)) continue;
        final sc = _scoreCandidate(rawT, item);
        if (sc > bestScore) {
          bestScore = sc;
          bestPage = href;
          bestTitle = _decodeHtmlEntities(rawT);
        }
      }

      if (bestPage == null || bestScore < 45) {
        final res = const FlixmetResult(
          found: false,
          note: 'Title not listed on Flixmet',
        );
        _cache[key] = res;
        return res;
      }

      var targetPage = bestPage;
      var pageHtml = await _getHtml(httpClient, targetPage);
      if (pageHtml == null || pageHtml.isEmpty) {
        return const FlixmetResult(
          found: false,
          note: 'Flixmet page failed to load',
        );
      }

      if (item.isSeries) {
        final epPage = _pickEpisodeUrl(pageHtml, season, episode);
        if (epPage != null) {
          final epHtml = await _getHtml(httpClient, epPage, referer: bestPage);
          if (epHtml != null && epHtml.isNotEmpty) {
            targetPage = epPage;
            pageHtml = epHtml;
          }
        }
      }

      final seenEmbeds = <String>{};
      final embedUrls = <String>[];
      void addAll(List<String> list) {
        for (final u in list) {
          if (seenEmbeds.add(u)) embedUrls.add(u);
        }
      }

      addAll(_extractEmbedUrls(pageHtml));

      // Probe Flixmet player tabs 2 & 3 in parallel for backup mirrors.
      final sep = targetPage.contains('?') ? '&' : '?';
      final extras = await Future.wait([
        _getHtml(httpClient, '$targetPage${sep}player=2', referer: targetPage),
        _getHtml(httpClient, '$targetPage${sep}player=3', referer: targetPage),
      ]);
      for (final html in extras) {
        if (html != null && html.isNotEmpty) {
          addAll(_extractEmbedUrls(html));
        }
      }

      if (embedUrls.isEmpty) {
        final res = FlixmetResult(
          found: false,
          pageUrl: targetPage,
          matchedTitle: bestTitle,
          languages: _detectLanguages(bestTitle),
          note: 'No stream mirror on Flixmet page',
        );
        _cache[key] = res;
        return res;
      }

      final mirrors = <FlixmetMirror>[
        for (var i = 0; i < embedUrls.length; i++)
          FlixmetMirror(
            label: embedUrls.length == 1
                ? 'Flixmet HD'
                : 'Flixmet #${i + 1}',
            embedUrl: embedUrls[i],
            referer: '$_origin/',
          ),
      ];
      final res = FlixmetResult(
        found: true,
        pageUrl: targetPage,
        matchedTitle: bestTitle,
        mirrors: mirrors,
        languages: _detectLanguages(bestTitle),
      );
      _cache[key] = res;
      return res;
    } finally {
      if (ownsClient) httpClient.close();
    }
  }
}
