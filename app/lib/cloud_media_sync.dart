// Pure-Dart codec for syncing Anime and Movies & TV bookmarks, statuses,
// and watch history over the existing xcomix.top /api/library and
// /api/library/history endpoints — zero backend migration required.
//
// Reserved ID prefixes:
//   xanime--<base64url(rawId)>  (Anime)
//   xmovie--<base64url(rawId)>  (Movies & TV)
//
// Both Manga/Novels filters in AppStore exclude these prefixes so media
// libraries never mix, and is_18_plus is always forced to false for Anime
// and Movies & TV.
import 'dart:convert';
import 'package:flutter/foundation.dart';

import 'anime/anime_models.dart';
import 'models.dart';
import 'movies/movie_models.dart';

const String kAnimeCloudPrefix = 'xanime--';
const String kMovieCloudPrefix = 'xmovie--';
const String _kSlugMetaPrefix = 'xm1:';

bool isAnimeCloudId(String id) => id.startsWith(kAnimeCloudPrefix);
bool isMovieCloudId(String id) => id.startsWith(kMovieCloudPrefix);
bool isMediaCloudId(String id) => isAnimeCloudId(id) || isMovieCloudId(id);

String _b64uEncode(String raw) =>
    base64Url.encode(utf8.encode(raw)).replaceAll('=', '');

String? _b64uDecode(String encoded) {
  if (encoded.isEmpty) return null;
  try {
    final rem = encoded.length % 4;
    final padded = rem == 0 ? encoded : '$encoded${'=' * (4 - rem)}';
    return utf8.decode(base64Url.decode(padded));
  } catch (_) {
    return null;
  }
}

String encodeAnimeCloudId(String animeId) =>
    '$kAnimeCloudPrefix${_b64uEncode(animeId)}';

String? decodeAnimeCloudId(String cloudId) {
  if (!isAnimeCloudId(cloudId)) return null;
  return _b64uDecode(cloudId.substring(kAnimeCloudPrefix.length));
}

String encodeMovieCloudId(String movieId) =>
    '$kMovieCloudPrefix${_b64uEncode(movieId)}';

String? decodeMovieCloudId(String cloudId) {
  if (!isMovieCloudId(cloudId)) return null;
  return _b64uDecode(cloudId.substring(kMovieCloudPrefix.length));
}

/// Map Anime/Movie watch status to the server's canonical reading status
/// ('watching' -> 'reading') so any CHECK constraint on library.status
/// accepts it cleanly without HTTP 400.
String watchStatusToCloud(String status) {
  switch (status.trim().toLowerCase()) {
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
    case 'watching':
    case 'reading':
    default:
      return 'reading';
  }
}

/// Map a server library status back to Anime/Movie watch status.
String cloudStatusToWatch(String? status) {
  switch ((status ?? '').trim().toLowerCase()) {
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
    case 'reading':
    case 'watching':
    default:
      return 'watching';
  }
}

String _encodeSlugMeta(Map<String, dynamic> raw, {required String fallback}) {
  final cleaned = <String, dynamic>{};
  raw.forEach((k, v) {
    if (v == null) return;
    if (v is String && v.trim().isEmpty) return;
    cleaned[k] = v;
  });
  final full = '$_kSlugMetaPrefix${_b64uEncode(jsonEncode(cleaned))}';
  if (full.length <= 240) return full;

  // Drop lower-priority optional fields first so the slug stays compact.
  for (final key in const ['ro', 'sr', 'st', 'rt', 'ep', 'tm', 'im', 'y']) {
    cleaned.remove(key);
    final shorter = '$_kSlugMetaPrefix${_b64uEncode(jsonEncode(cleaned))}';
    if (shorter.length <= 240) return shorter;
  }
  return fallback;
}

Map<String, dynamic> _decodeSlugMeta(String slug) {
  if (!slug.startsWith(_kSlugMetaPrefix)) return const {};
  final raw = _b64uDecode(slug.substring(_kSlugMetaPrefix.length));
  if (raw == null || raw.isEmpty) return const {};
  try {
    final decoded = jsonDecode(raw);
    if (decoded is Map) return decoded.cast<String, dynamic>();
  } catch (e) { debugPrint('ignored error: $e'); }
  return const {};
}

// ---- Anime encoding / decoding ----

String encodeAnimeSlug(AnimeTitle title) => _encodeSlugMeta(
      {
        'k': 'a',
        'f': title.format,
        if (title.seasonYear != null) 'y': title.seasonYear,
        if (title.episodes != null) 'ep': title.episodes,
        if (title.score != null) 'rt': title.score,
        if (title.status.isNotEmpty) 'st': title.status,
        if (title.sourceId.isNotEmpty) 'sr': title.sourceId,
        if (title.romaji.isNotEmpty) 'ro': title.romaji,
      },
      fallback: encodeAnimeCloudId(title.id),
    );

AnimeTitle animeTitleFromCloud({
  required String cloudId,
  required String title,
  required String coverUrl,
  required String slug,
  String type = '',
  String status = '',
  String sourceUrl = '',
}) {
  final id = decodeAnimeCloudId(cloudId) ?? cloudId;
  final meta = _decodeSlugMeta(slug);
  return AnimeTitle(
    id: id,
    title: title.trim().isNotEmpty ? title : 'Untitled',
    romaji: '${meta['ro'] ?? ''}',
    coverUrl: coverUrl,
    format: '${meta['f'] ?? (type.isNotEmpty && type != 'anime' ? type : '')}',
    seasonYear: (meta['y'] as num?)?.toInt(),
    episodes: (meta['ep'] as num?)?.toInt(),
    score: (meta['rt'] as num?)?.toInt(),
    status: '${meta['st'] ?? status}',
    sourceId: '${meta['sr'] ?? ''}',
    sourceUrl: sourceUrl,
    isAdult: false,
  );
}

String encodeAnimeHistoryMeta({
  int? episodeNumber,
  int positionSec = 0,
  String audio = 'sub',
  String youtubeId = '',
}) {
  final parts = <String>[
    if (episodeNumber != null && episodeNumber > 0) 'ep:$episodeNumber',
    if (positionSec > 0) 'pos:$positionSec',
    if (audio.isNotEmpty) 'aud:$audio',
    if (youtubeId.isNotEmpty) 'yt:${_b64uEncode(youtubeId)}',
  ];
  return parts.isEmpty ? 'ep:0' : parts.join('|');
}

({int? episodeNumber, int positionSec, String audio, String youtubeId})
    decodeAnimeHistoryMeta(String? raw) {
  int? ep;
  int pos = 0;
  String audio = 'sub';
  String yt = '';
  if (raw != null && raw.isNotEmpty) {
    for (final part in raw.split('|')) {
      final idx = part.indexOf(':');
      if (idx <= 0) continue;
      final k = part.substring(0, idx);
      final v = part.substring(idx + 1);
      switch (k) {
        case 'ep':
          final parsed = int.tryParse(v);
          if (parsed != null && parsed > 0) ep = parsed;
          break;
        case 'pos':
          pos = int.tryParse(v) ?? 0;
          break;
        case 'aud':
          if (v.isNotEmpty) audio = v;
          break;
        case 'yt':
          yt = _b64uDecode(v) ?? v;
          break;
      }
    }
  }
  return (episodeNumber: ep, positionSec: pos, audio: audio, youtubeId: yt);
}

({AnimeTitle title, String status})? decodeAnimeCloudLibraryEntry(
    LibraryEntry entry) {
  if (!isAnimeCloudId(entry.manga.id)) return null;
  final title = animeTitleFromCloud(
    cloudId: entry.manga.id,
    title: entry.manga.title,
    coverUrl: entry.manga.coverUrl,
    slug: entry.manga.slug,
    type: entry.manga.type,
    status: entry.manga.status,
    sourceUrl: entry.manga.sourceUrl,
  );
  return (title: title, status: cloudStatusToWatch(entry.status));
}

({
  AnimeTitle title,
  int? episodeNumber,
  String youtubeId,
  String audio,
  int positionSec,
  DateTime updatedAt,
})? decodeAnimeCloudHistoryEntry(HistoryEntry entry) {
  if (!isAnimeCloudId(entry.mangaId)) return null;
  final title = animeTitleFromCloud(
    cloudId: entry.mangaId,
    title: entry.title,
    coverUrl: entry.coverUrl,
    slug: entry.slug,
    sourceUrl: entry.sourceUrl,
  );
  final meta = decodeAnimeHistoryMeta(entry.chapterId);
  final ts = DateTime.tryParse(entry.updatedAt ?? '') ??
      DateTime.fromMillisecondsSinceEpoch(0);
  return (
    title: title,
    episodeNumber: meta.episodeNumber,
    youtubeId: meta.youtubeId,
    audio: meta.audio,
    positionSec: meta.positionSec,
    updatedAt: ts,
  );
}

// ---- Movies & TV encoding / decoding ----

String encodeMovieSlug(MovieItem item) => _encodeSlugMeta(
      {
        'k': 'm',
        'mt': item.type,
        if (item.year.isNotEmpty) 'y': item.year,
        if (item.rating.isNotEmpty) 'rt': item.rating,
        if (item.tmdbId.isNotEmpty) 'tm': item.tmdbId,
        if (item.status.isNotEmpty) 'st': item.status,
      },
      fallback: encodeMovieCloudId(item.id),
    );

MovieItem movieItemFromCloud({
  required String cloudId,
  required String title,
  required String coverUrl,
  required String slug,
  String type = '',
  String status = '',
}) {
  final id = decodeMovieCloudId(cloudId) ?? cloudId;
  final meta = _decodeSlugMeta(slug);
  final rawType = '${meta['mt'] ?? type}'.toLowerCase();
  final resolvedType =
      (rawType == 'series' || rawType == 'tv') ? 'series' : 'movie';
  return MovieItem(
    id: id,
    type: resolvedType,
    title: title.trim().isNotEmpty ? title : 'Untitled',
    posterUrl: coverUrl,
    year: '${meta['y'] ?? ''}',
    rating: '${meta['rt'] ?? ''}',
    tmdbId: '${meta['tm'] ?? ''}',
    status: '${meta['st'] ?? status}',
  );
}

String encodeMovieHistoryMeta({
  int season = 1,
  int episode = 1,
  int positionSec = 0,
  int durationSec = 0,
  String serverName = '',
}) {
  final parts = <String>[
    's:$season',
    'e:$episode',
    if (positionSec > 0) 'pos:$positionSec',
    if (durationSec > 0) 'dur:$durationSec',
    if (serverName.isNotEmpty)
      'srv:${_b64uEncode(serverName.length > 36 ? serverName.substring(0, 36) : serverName)}',
  ];
  return parts.join('|');
}

({
  int season,
  int episode,
  int positionSec,
  int durationSec,
  String serverName,
}) decodeMovieHistoryMeta(String? raw) {
  int season = 1;
  int episode = 1;
  int pos = 0;
  int dur = 0;
  String server = '';
  if (raw != null && raw.isNotEmpty) {
    for (final part in raw.split('|')) {
      final idx = part.indexOf(':');
      if (idx <= 0) continue;
      final k = part.substring(0, idx);
      final v = part.substring(idx + 1);
      switch (k) {
        case 's':
          season = int.tryParse(v) ?? 1;
          break;
        case 'e':
          episode = int.tryParse(v) ?? 1;
          break;
        case 'pos':
          pos = int.tryParse(v) ?? 0;
          break;
        case 'dur':
          dur = int.tryParse(v) ?? 0;
          break;
        case 'srv':
          server = _b64uDecode(v) ?? v;
          break;
      }
    }
  }
  return (
    season: season,
    episode: episode,
    positionSec: pos,
    durationSec: dur,
    serverName: server,
  );
}

({MovieItem item, String status})? decodeMovieCloudLibraryEntry(
    LibraryEntry entry) {
  if (!isMovieCloudId(entry.manga.id)) return null;
  final item = movieItemFromCloud(
    cloudId: entry.manga.id,
    title: entry.manga.title,
    coverUrl: entry.manga.coverUrl,
    slug: entry.manga.slug,
    type: entry.manga.type,
    status: entry.manga.status,
  );
  return (item: item, status: cloudStatusToWatch(entry.status));
}

({
  MovieItem item,
  int season,
  int episode,
  String serverName,
  int positionSec,
  int durationSec,
  DateTime updatedAt,
})? decodeMovieCloudHistoryEntry(HistoryEntry entry) {
  if (!isMovieCloudId(entry.mangaId)) return null;
  final item = movieItemFromCloud(
    cloudId: entry.mangaId,
    title: entry.title,
    coverUrl: entry.coverUrl,
    slug: entry.slug,
  );
  final meta = decodeMovieHistoryMeta(entry.chapterId);
  final ts = DateTime.tryParse(entry.updatedAt ?? '') ??
      DateTime.fromMillisecondsSinceEpoch(0);
  return (
    item: item,
    season: meta.season,
    episode: meta.episode,
    serverName: meta.serverName,
    positionSec: meta.positionSec,
    durationSec: meta.durationSec,
    updatedAt: ts,
  );
}
