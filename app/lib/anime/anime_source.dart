// Aniyomi Anime Source Contract & Title-Matching Utilities (100% On-Device).
// Mirrors Aniyomi's AnimeHttpSource (SAnime, SEpisode, AnimeVideo, AnimesPage)
// alongside AniList-aware fuzzy matching utilities for zero-backend episode
// resolution and direct extension catalog browsing.

import 'dart:math' as math;
import 'anime_models.dart';

class SAnime {
  final String url;
  final String title;
  final String thumbnailUrl;
  final String author;
  final String artist;
  final String description;
  final String genre;
  final String status;
  final String sourceId;
  final String sourceName;
  final int? year;
  final String format;
  final int? episodeCount;

  const SAnime({
    required this.url,
    required this.title,
    this.thumbnailUrl = '',
    this.author = '',
    this.artist = '',
    this.description = '',
    this.genre = '',
    this.status = '',
    this.sourceId = '',
    this.sourceName = '',
    this.year,
    this.format = '',
    this.episodeCount,
  });

  AnimeTitle toAnimeTitle() {
    final genres = genre
        .split(',')
        .map((g) => g.trim())
        .where((g) => g.isNotEmpty)
        .toList();
    return AnimeTitle(
      id: 'ext:$sourceId:${Uri.encodeComponent(url)}',
      title: title,
      coverUrl: thumbnailUrl,
      description: description,
      genres: genres,
      episodes: episodeCount,
      format: format,
      seasonYear: year,
      status: status,
      studio: author.isNotEmpty ? author : sourceName,
      sourceId: sourceId,
      sourceUrl: url,
      latestEpisode: episodeCount,
    );
  }
}

class SEpisode {
  final String url;
  final String name;
  final double episodeNumber;
  final int dateUpload;
  final String scanlator;
  final bool hasSub;
  final bool hasDub;
  final bool hasHindi;
  final double sourceNumber;
  final String thumbnailUrl;
  final String description;

  const SEpisode({
    required this.url,
    required this.name,
    required this.episodeNumber,
    this.dateUpload = 0,
    this.scanlator = '',
    this.hasSub = true,
    this.hasDub = false,
    this.hasHindi = false,
    double? sourceNumber,
    this.thumbnailUrl = '',
    this.description = '',
  }) : sourceNumber = sourceNumber ?? episodeNumber;

  int get intNumber => episodeNumber.round();
}

class AnimeSubtitle {
  final String url;
  final String label;
  final String lang;
  final String format;
  final bool isDefault;
  final Map<String, String> headers;

  const AnimeSubtitle({
    required this.url,
    required this.label,
    this.lang = '',
    this.format = 'vtt',
    this.isDefault = false,
    this.headers = const {},
  });

  AnimeSubtitleTrack toTrack() => AnimeSubtitleTrack(
        url: url,
        language: label.isNotEmpty ? label : (lang.isNotEmpty ? lang : 'English'),
        format: format,
        isDefault: isDefault,
      );
}

class AnimeSkipSegment {
  final int start;
  final int end;

  const AnimeSkipSegment({required this.start, required this.end});
}

class AnimeVideo {
  final String url;
  final String quality;
  final String videoUrl;
  final Map<String, String> headers;
  final String audio; // 'sub' | 'dub'
  final String type; // 'hls' | 'mp4' | 'embed'
  final List<AnimeSubtitle> subtitles;
  final AnimeSkipSegment? intro;
  final AnimeSkipSegment? outro;

  const AnimeVideo({
    required this.url,
    required this.quality,
    String? videoUrl,
    this.headers = const {},
    this.audio = 'sub',
    this.type = 'hls',
    this.subtitles = const [],
    this.intro,
    this.outro,
  }) : videoUrl = videoUrl ?? url;

  AnimeStreamSource toStreamSource() {
    final target = videoUrl.isNotEmpty ? videoUrl : url;
    return AnimeStreamSource(
      server: quality.isNotEmpty ? quality : 'Primary',
      audio: audio,
      type: type,
      quality: quality,
      url: target,
      embedUrl: type == 'embed' ? target : '',
      headers: headers,
    );
  }
}

class AnimesPage {
  final List<SAnime> animes;
  final bool hasNextPage;

  const AnimesPage(this.animes, this.hasNextPage);

  static const AnimesPage empty = AnimesPage([], false);
}

/// Abstract Aniyomi HTTP Anime Source executed 100% on-device.
abstract class AnimeHttpSource {
  String get id;
  String get pkg;
  String get name;
  String get lang => 'en';
  String get baseUrl;
  bool get supportsDub => false;
  bool get supportsHindi => false;
  bool get supportsLatest => true;
  bool get defaultEnabled => true;
  int get priority => 10;

  Future<AnimesPage> getPopularAnime(int page);
  Future<AnimesPage> getLatestUpdates(int page);
  Future<AnimesPage> getSearchAnime(int page, String query);
  Future<SAnime> getAnimeDetails(SAnime anime);
  Future<List<SEpisode>> getEpisodeList(SAnime anime);
  Future<List<AnimeVideo>> getVideoList(
    SEpisode episode, {
    String audio = 'sub',
  });

  /// Matches an AniList/Jikan [anime] card on this extension and returns its
  /// episode list with source URLs intact.
  Future<List<SEpisode>> resolveEpisodesForTitle({
    required AnimeTitle anime,
    List<String> titles = const [],
    int? expectedEpisodes,
    int? malId,
    int prequelOffset = 0,
  });
}

// ---------------------------------------------------------------------------
// Title Normalization & Matching (ported from core/new-provider-utils.js)
// ---------------------------------------------------------------------------

String normalizeAnimeText(String str) {
  return str
      .toLowerCase()
      .replaceAll(RegExp(r'[''’`´]'), '')
      .replaceAll('&', ' and ')
      .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
      .trim();
}

double diceCoeff(String a, String b) {
  final sa = normalizeAnimeText(a).replaceAll(' ', '');
  final sb = normalizeAnimeText(b).replaceAll(' ', '');
  if (sa.isEmpty || sb.isEmpty) return 0;
  if (sa == sb) return 1;
  if (sa.length < 2 || sb.length < 2) return sa == sb ? 1 : 0;

  final bigrams = <String, int>{};
  for (var i = 0; i < sa.length - 1; i++) {
    final bg = sa.substring(i, i + 2);
    bigrams[bg] = (bigrams[bg] ?? 0) + 1;
  }
  var hits = 0;
  for (var i = 0; i < sb.length - 1; i++) {
    final bg = sb.substring(i, i + 2);
    final count = bigrams[bg] ?? 0;
    if (count > 0) {
      hits++;
      bigrams[bg] = count - 1;
    }
  }
  return (2.0 * hits) / (sa.length + sb.length - 2);
}

({int? season, int? part}) _extractMarkers(String rawTitle) {
  var s = rawTitle.toLowerCase();
  int? season;
  int? part;

  final sMatches = [
    RegExp(r'\bseason\s+(\d+)\b', caseSensitive: false),
    RegExp(r'\b(\d+)(?:st|nd|rd|th)\s+season\b', caseSensitive: false),
    RegExp(r'\bs(\d+)\b', caseSensitive: false),
  ];
  for (final re in sMatches) {
    final m = re.firstMatch(s);
    if (m != null) {
      season = int.tryParse(m.group(1) ?? '');
      break;
    }
  }

  final pMatch =
      RegExp(r'\b(?:part|cour)\s+(\d+)\b', caseSensitive: false).firstMatch(s);
  if (pMatch != null) {
    part = int.tryParse(pMatch.group(1) ?? '');
  }

  if (season == null) {
    final romans = {'ii': 2, 'iii': 3, 'iv': 4, 'v': 5};
    for (final entry in romans.entries) {
      if (RegExp(r'(?:^|\s)' + entry.key + r'(?:\s|$)').hasMatch(s)) {
        season = entry.value;
        break;
      }
    }
  }
  return (season: season, part: part);
}

bool titleMarkersConflict(String queryTitle, String candidateTitle) {
  final qm = _extractMarkers(queryTitle);
  final cm = _extractMarkers(candidateTitle);
  if (qm.season != null && cm.season != null && qm.season != cm.season) {
    return true;
  }
  if (qm.season != null && qm.season! > 1 && cm.season == null) {
    final trailingNum = RegExp(r'\b' '${qm.season}' r'\s*$')
        .hasMatch(candidateTitle.trim());
    if (!trailingNum) return true;
  }
  if (qm.season == null && cm.season != null && cm.season! > 1) {
    return true;
  }
  if (qm.part != null && cm.part != null && qm.part != cm.part) {
    return true;
  }
  return false;
}

double titleIdentityScore(String query, String candidate) {
  final nq = normalizeAnimeText(query);
  final nc = normalizeAnimeText(candidate);
  if (nq.isEmpty || nc.isEmpty) return 0;
  if (nq == nc) return 1.0;

  var base = diceCoeff(nq, nc);
  if (nc.contains(nq) || nq.contains(nc)) {
    final shorter = math.min(nq.length, nc.length);
    final longer = math.max(nq.length, nc.length);
    if (longer > 0) {
      final containment = shorter / longer;
      base = math.max(base, 0.72 + containment * 0.25);
    }
  }
  if (titleMarkersConflict(query, candidate)) {
    base *= 0.42;
  }
  return base;
}

double titleScore({
  required List<String> queryTitles,
  required String candidateTitle,
  int? targetYear,
  int? candidateYear,
  int? targetEpisodes,
  int? candidateEpisodes,
}) {
  var best = 0.0;
  for (final q in queryTitles) {
    if (q.trim().isEmpty) continue;
    final s = titleIdentityScore(q, candidateTitle);
    if (s > best) best = s;
  }
  if (best < 0.35) return best;

  if (targetYear != null && candidateYear != null) {
    if ((targetYear - candidateYear).abs() == 0) {
      best += 0.06;
    } else if ((targetYear - candidateYear).abs() >= 2) {
      best -= 0.08;
    }
  }
  if (targetEpisodes != null &&
      targetEpisodes > 0 &&
      candidateEpisodes != null &&
      candidateEpisodes > 0) {
    if (candidateEpisodes >= targetEpisodes) {
      best += 0.04;
    } else if (candidateEpisodes < (targetEpisodes * 0.5)) {
      best -= 0.05;
    }
  }
  return best.clamp(0.0, 1.2);
}

List<String> buildTitleSearchQueries(AnimeTitle anime, [List<String> extra = const []]) {
  final queries = <String>[];
  final seen = <String>{};

  void addQuery(String raw) {
    final cleaned = raw.trim();
    if (cleaned.length < 2) return;
    final key = normalizeAnimeText(cleaned);
    if (key.isEmpty || !seen.add(key)) return;
    queries.add(cleaned);
  }

  addQuery(anime.title);
  if (anime.romaji.isNotEmpty) addQuery(anime.romaji);
  for (final t in extra) {
    addQuery(t);
  }

  // Add simplified base title without ": Season X" / "Part Y" suffixes
  final base = anime.title
      .replaceAll(
        RegExp(
          r'[:\-–]\s*(?:season|part|cour)\s*\d+.*$',
          caseSensitive: false,
        ),
        '',
      )
      .replaceAll(RegExp(r'\s+\(\d{4}\)$'), '')
      .trim();
  if (base.isNotEmpty && base.length >= 3) addQuery(base);

  return queries;
}

double parseEpisodeNumFromText(String raw, {double fallback = 1}) {
  final m = RegExp(r'(\d+(?:\.\d+)?)').firstMatch(raw);
  if (m != null) {
    return double.tryParse(m.group(1) ?? '') ?? fallback;
  }
  return fallback;
}
