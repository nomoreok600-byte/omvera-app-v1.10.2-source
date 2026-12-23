// Anime models + parsers (100% on-device Aniyomi sources + AniList/Jikan metadata).

import 'dart:convert';

/// Video kinds (v1.9.4).
const String kVideoEpisode = 'episode';
const String kVideoHighlight = 'highlight';
const String kVideoTrailer = 'trailer';
const String kVideoPreview = 'preview';

/// Classify a YouTube video title. Highlight/trailer markers win
/// over episode numbers ("EP5 Highlight" is still a highlight).
String classifyAnimeVideo(String title) {
  final t = title.toLowerCase();
  if (t.contains('highlight')) return kVideoHighlight;
  if (RegExp(r'\b(trailer|teaser)\b').hasMatch(t)) return kVideoTrailer;
  if (RegExp(r'\b(pv|preview|promotional video|cm)\b').hasMatch(t) ||
      t.contains('opening theme') ||
      t.contains('ending theme') ||
      t.contains('anime short')) {
    return kVideoPreview;
  }
  return kVideoEpisode;
}

String videoKindLabel(String kind) => switch (kind) {
      kVideoHighlight => 'Highlight',
      kVideoTrailer => 'Trailer',
      kVideoPreview => 'Preview',
      _ => 'Episode',
    };

/// Clean a raw YouTube title down to its descriptive part (v1.9.4):
/// strips 《series》 wrappers, bracket tags, the series name,
/// episode markers and channel/kind filler. Returns '' when nothing
/// descriptive remains (a plain "《Series》EP12").
String cleanVideoTitle(String raw,
    {String seriesTitle = '', String romaji = ''}) {
  var t = raw;
  t = t.replaceAll(RegExp(r'《[^》]*》'), ' ');
  t = t.replaceAll(RegExp(r'\[[^\]]*\]'), ' ');
  for (final name in [seriesTitle, romaji]) {
    if (name.trim().length >= 4) {
      t = t.replaceAll(
          RegExp(RegExp.escape(name.trim()), caseSensitive: false), ' ');
    }
  }
  t = t.replaceAll(
      RegExp(
          r'\b(anime highlight|highlight|official trailer|trailer|teaser|preview|promotional video|muse asia|english sub(title)?s?|eng sub|official episode|full episode)\b',
          caseSensitive: false),
      ' ');
  t = t.replaceAll(
      RegExp(r'\b(episode|ep)\.?\s*\d{1,4}\b', caseSensitive: false), ' ');
  t = t.replaceAll(RegExp(r'[|·•]+'), ' ');
  t = t.replaceAll(RegExp(r'\s+'), ' ').trim();
  t = t.replaceAll(RegExp(r'^[\-–—:]+\s*'), '');
  t = t.replaceAll(RegExp(r'\s*[\-–—:]+$'), '');
  return t.trim();
}

class AnimeEpisode {
  final int? number;
  final String title;
  final String youtubeId;
  final String thumbnail;
  final String site; // e.g. 'AniKoto', 'KickAssAnime', or 'YouTube'
  final String kind; // episode / highlight / trailer / preview

  // On-device Aniyomi extension episode stream fields
  final String sourceId;
  final String episodeUrl;
  final String watchId;
  final String anilistId;
  final List<String> audioTracks; // e.g. ['sub', 'dub']
  final Map<String, String> watchPaths; // {'sub': '...', ...}
  final List<String> providers;
  final String directStreamUrl;
  final String description;
  final bool filler;

  const AnimeEpisode({
    this.number,
    required this.title,
    this.youtubeId = '',
    this.thumbnail = '',
    this.site = 'YouTube',
    this.kind = '',
    this.sourceId = '',
    this.episodeUrl = '',
    this.watchId = '',
    this.anilistId = '',
    this.audioTracks = const [],
    this.watchPaths = const {},
    this.providers = const [],
    this.directStreamUrl = '',
    this.description = '',
    this.filler = false,
  });

  String get effectiveKind => kind.isNotEmpty ? kind : classifyAnimeVideo(title);
  bool get isEpisode => effectiveKind == kVideoEpisode;

  /// True when this episode resolves on-device via an Aniyomi extension or direct stream.
  bool get isStreamEpisode =>
      sourceId.isNotEmpty ||
      episodeUrl.isNotEmpty ||
      anilistId.isNotEmpty ||
      watchPaths.isNotEmpty ||
      directStreamUrl.isNotEmpty;

  /// Stable watched key across YouTube and Aniyomi extension episodes.
  String get watchedKey => youtubeId.isNotEmpty
      ? youtubeId
      : (watchId.isNotEmpty ? watchId : episodeUrl);

  bool get hasSub => audioTracks.isEmpty || audioTracks.contains('sub');
  bool get hasDub => audioTracks.contains('dub');
  bool get supportsDub => hasDub;
  bool get hasHindi => audioTracks.contains('hindi');
  bool get supportsHindi => hasHindi;

  /// Short clean label: "Episode 12" / "Highlight" / "Trailer".
  String get label => isEpisode && number != null
      ? 'Episode $number'
      : videoKindLabel(effectiveKind);

  /// Descriptive remainder of the raw title, cleaned.
  String descriptiveTitle({String seriesTitle = '', String romaji = ''}) {
    if (isStreamEpisode) {
      final t = title.trim();
      if (t.isEmpty) return '';
      if (number != null &&
          t.toLowerCase() == 'episode $number'.toLowerCase()) {
        return '';
      }
      return t;
    }
    return cleanVideoTitle(title, seriesTitle: seriesTitle, romaji: romaji);
  }

  Map<String, dynamic> toJson() => {
        'number': number,
        'title': title,
        'youtubeId': youtubeId,
        'thumbnail': thumbnail,
        'site': site,
        'kind': effectiveKind,
        if (sourceId.isNotEmpty) 'sourceId': sourceId,
        if (episodeUrl.isNotEmpty) 'episodeUrl': episodeUrl,
        if (watchId.isNotEmpty) 'watchId': watchId,
        if (anilistId.isNotEmpty) 'anilistId': anilistId,
        if (audioTracks.isNotEmpty) 'audioTracks': audioTracks,
        if (watchPaths.isNotEmpty) 'watchPaths': watchPaths,
        if (providers.isNotEmpty) 'providers': providers,
        if (directStreamUrl.isNotEmpty) 'directStreamUrl': directStreamUrl,
        if (description.isNotEmpty) 'description': description,
        if (filler) 'filler': filler,
      };

  factory AnimeEpisode.fromJson(Map<String, dynamic> j) => AnimeEpisode(
        number: (j['number'] as num?)?.toInt(),
        title: '${j['title'] ?? ''}',
        youtubeId: '${j['youtubeId'] ?? ''}',
        thumbnail: '${j['thumbnail'] ?? ''}',
        site: '${j['site'] ?? 'YouTube'}',
        kind: '${j['kind'] ?? ''}',
        sourceId: '${j['sourceId'] ?? ''}',
        episodeUrl: '${j['episodeUrl'] ?? ''}',
        watchId: '${j['watchId'] ?? ''}',
        anilistId: '${j['anilistId'] ?? ''}',
        audioTracks: ((j['audioTracks'] as List?) ?? const [])
            .map((e) => '$e')
            .toList(),
        watchPaths: ((j['watchPaths'] as Map?) ?? const {})
            .map((k, v) => MapEntry('$k', '$v')),
        providers: ((j['providers'] as List?) ?? const [])
            .map((e) => '$e')
            .toList(),
        directStreamUrl: '${j['directStreamUrl'] ?? ''}',
        description: '${j['description'] ?? ''}',
        filler: j['filler'] == true,
      );
}

class AnimeStreamSource {
  final String server;
  final String audio;
  final String type; // 'hls' | 'mp4' | 'video' | 'embed'
  final String quality;
  final String url;
  final String proxyUrl;
  final String embedUrl;
  final bool encryptedPlaylist;
  final Map<String, String> headers;

  const AnimeStreamSource({
    required this.server,
    this.audio = 'sub',
    this.type = 'hls',
    this.quality = '',
    required this.url,
    this.proxyUrl = '',
    this.embedUrl = '',
    this.encryptedPlaylist = false,
    this.headers = const {},
  });

  bool get isEmbed => type == 'embed';

  bool get isHls =>
      !isEmbed &&
      (type == 'hls' ||
          url.toLowerCase().contains('.m3u8') ||
          proxyUrl.toLowerCase().contains('hls'));

  bool get isVideoFile =>
      !isEmbed &&
      !isHls &&
      (type == 'mp4' ||
          type == 'video' ||
          RegExp(r'\.(mp4|mkv|webm)(\?|$)', caseSensitive: false).hasMatch(url));

  String get bestUrl => (!isEmbed && proxyUrl.isNotEmpty) ? proxyUrl : url;

  bool get isPlayableDirect =>
      !isEmbed &&
      !encryptedPlaylist &&
      !url.contains('localhost:') &&
      !url.contains('127.0.0.1');

  String get displayLabel {
    final parts = <String>[
      if (server.isNotEmpty) server else 'Stream',
      if (quality.isNotEmpty) quality,
      type.toUpperCase(),
    ];
    return parts.join(' · ');
  }

  String get label => displayLabel;

  factory AnimeStreamSource.fromJson(Map<String, dynamic> j) {
    final rawHeaders = j['headers'];
    final parsedHeaders = <String, String>{};
    if (rawHeaders is Map) {
      rawHeaders.forEach((k, v) {
        final ks = '$k'.trim();
        final vs = '$v'.trim();
        if (ks.isNotEmpty && vs.isNotEmpty) parsedHeaders[ks] = vs;
      });
    }
    return AnimeStreamSource(
      server: '${j['server'] ?? j['name'] ?? 'Option'}',
      audio: '${j['audio'] ?? 'sub'}',
      type: '${j['type'] ?? 'hls'}'.toLowerCase(),
      quality: '${j['quality'] ?? ''}',
      url: '${j['url'] ?? ''}',
      proxyUrl: '${j['proxyUrl'] ?? ''}',
      embedUrl: '${j['embed'] ?? j['embedUrl'] ?? ''}',
      encryptedPlaylist: j['playlist_key'] != null &&
          '${j['playlist_key']}'.trim().isNotEmpty,
      headers: parsedHeaders,
    );
  }
}

class AnimeSubtitleTrack {
  final String url;
  final String proxyUrl;
  final String language;
  final String format;
  final bool isDefault;

  const AnimeSubtitleTrack({
    required this.url,
    this.proxyUrl = '',
    required this.language,
    this.format = 'vtt',
    this.isDefault = false,
  });

  String get label => language;
  String get lang => language;
  String get bestUrl => proxyUrl.isNotEmpty ? proxyUrl : url;

  factory AnimeSubtitleTrack.fromJson(Map<String, dynamic> j) =>
      AnimeSubtitleTrack(
        url: '${j['url'] ?? ''}',
        proxyUrl: '${j['proxyUrl'] ?? ''}',
        language: '${j['language'] ?? j['lang'] ?? 'Subtitles'}',
        format: '${j['format'] ?? 'vtt'}'.toLowerCase(),
        isDefault: j['default'] == true,
      );
}

class AnimeSkipRange {
  final int start;
  final int end;
  final String label;

  const AnimeSkipRange({
    required this.start,
    required this.end,
    required this.label,
  });

  bool contains(int sec) => end > start && sec >= start && sec < end - 1;

  static AnimeSkipRange? tryParse(dynamic raw, String label) {
    if (raw is! Map) return null;
    final start = (raw['start'] as num?)?.toInt();
    final end = (raw['end'] as num?)?.toInt();
    if (start == null || end == null || end <= start) return null;
    return AnimeSkipRange(start: start, end: end, label: label);
  }
}

class AnimeWatchPayload {
  final String provider;
  final String sourceId;
  final int episode;
  final String audio;
  final List<AnimeStreamSource> streams;
  final List<AnimeSubtitleTrack> subtitles;
  final AnimeSkipRange? intro;
  final AnimeSkipRange? outro;
  final List<String> availableProviders;
  final List<String> availableAudio;
  final int? latencyMs;
  final int racedCount;
  final bool audioFallback;

  const AnimeWatchPayload({
    required this.provider,
    this.sourceId = '',
    required this.episode,
    required this.audio,
    required this.streams,
    this.subtitles = const [],
    this.intro,
    this.outro,
    this.availableProviders = const [],
    this.availableAudio = const [],
    this.latencyMs,
    this.racedCount = 0,
    this.audioFallback = false,
  });

  List<AnimeStreamSource> get directStreams =>
      streams.where((s) => s.isPlayableDirect).toList();
}

class AnimeGenreItem {
  final String name;
  final String slug;

  const AnimeGenreItem({required this.name, required this.slug});

  Map<String, dynamic> toJson() => {'name': name, 'slug': slug};

  factory AnimeGenreItem.fromJson(Map<String, dynamic> j) => AnimeGenreItem(
        name: '${j['name'] ?? ''}'.trim(),
        slug: '${j['slug'] ?? ''}'.trim(),
      );
}

class AnimeHomeData {
  final List<AnimeTitle> trending;
  final List<AnimeTitle> latest;
  final List<AnimeTitle> airing;
  final List<AnimeTitle> seasonal;
  final List<AnimeTitle> movies;
  final List<AnimeTitle> popular;
  final List<AnimeGenreItem> genres;
  final List<Map<String, dynamic>> upcomingRaw;
  final List<Map<String, dynamic>> recentRaw;

  const AnimeHomeData({
    this.trending = const [],
    this.latest = const [],
    this.airing = const [],
    this.seasonal = const [],
    this.movies = const [],
    this.popular = const [],
    this.genres = const [],
    this.upcomingRaw = const [],
    this.recentRaw = const [],
  });

  List<AiringItem> scheduleForDay(DateTime day, {bool includeAdult = false}) =>
      parseScheduleForDayList(upcomingRaw, day, includeAdult: includeAdult);

  List<AiringItem> recentEpisodes({bool includeAdult = false, int limit = 12}) =>
      parseRecentAiredList(recentRaw, includeAdult: includeAdult, limit: limit);
}

/// One cast member (v1.9.4): round image + name slider on detail.
class AnimeCharacter {
  final String name;
  final String imageUrl;
  final String role; // MAIN / SUPPORTING / BACKGROUND
  final String voiceActor;
  final String voiceActorImage;

  const AnimeCharacter({
    required this.name,
    this.imageUrl = '',
    this.role = '',
    this.voiceActor = '',
    this.voiceActorImage = '',
  });

  Map<String, dynamic> toJson() => {
        'name': name,
        'imageUrl': imageUrl,
        'role': role,
        'voiceActor': voiceActor,
        'voiceActorImage': voiceActorImage,
      };

  factory AnimeCharacter.fromJson(Map<String, dynamic> j) => AnimeCharacter(
        name: '${j['name'] ?? ''}',
        imageUrl: '${j['imageUrl'] ?? ''}',
        role: '${j['role'] ?? ''}',
        voiceActor: '${j['voiceActor'] ?? ''}',
        voiceActorImage: '${j['voiceActorImage'] ?? ''}',
      );
}

class AnimeTitle {
  final String id; // 'anilist:123' or 'jikan:123'
  final String title;
  final String romaji;
  final String coverUrl;
  final String bannerUrl;
  final String description;
  final List<String> genres;
  final int? score; // 0-100
  final int? episodes;
  final int? durationMin;
  final String format; // TV / MOVIE / OVA ...
  final String season; // WINTER/SPRING/SUMMER/FALL
  final int? seasonYear;
  final String status;
  final String studio;
  final String trailerYoutubeId;
  final List<AnimeEpisode> streamingEpisodes;
  final List<String> characters;
  final List<AnimeCharacter> cast;
  final List<AnimeTitle> related;

  /// Latest episode number & timestamp when available.
  final int? latestEpisode;
  final int? latestAiredAt;

  /// Optional Aniyomi extension attribution when browsed directly from a source.
  final String sourceId;
  final String sourceUrl;
  final bool isAdult;

  const AnimeTitle({
    required this.id,
    required this.title,
    this.romaji = '',
    this.coverUrl = '',
    this.bannerUrl = '',
    this.description = '',
    this.genres = const [],
    this.score,
    this.episodes,
    this.durationMin,
    this.format = '',
    this.season = '',
    this.seasonYear,
    this.status = '',
    this.studio = '',
    this.trailerYoutubeId = '',
    this.streamingEpisodes = const [],
    this.characters = const [],
    this.cast = const [],
    this.related = const [],
    this.latestEpisode,
    this.latestAiredAt,
    this.sourceId = '',
    this.sourceUrl = '',
    this.isAdult = false,
  });

  String? get rawAnilistId {
    if (id.startsWith('anilist:')) {
      final raw = id.split(':').last;
      if (int.tryParse(raw) != null) return raw;
    }
    return null;
  }

  /// Excludes unreleased/upcoming, music videos, and zero-episode stubs so
  /// users only browse anime with episodes available to watch.
  bool get isReleasedAndPlayable {
    final st = status.toUpperCase();
    final fmt = format.toUpperCase();
    if (st == 'NOT_YET_RELEASED' || st == 'CANCELLED') return false;
    if (fmt == 'MUSIC') return false;
    if (episodes == 0) return false;
    final nowYear = DateTime.now().year;
    if (seasonYear != null &&
        seasonYear! > nowYear &&
        st != 'RELEASING' &&
        st != 'FINISHED') {
      return false;
    }
    return true;
  }

  AnimeTitle copyWithRelated(List<AnimeTitle> related) => AnimeTitle(
        id: id,
        title: title,
        romaji: romaji,
        coverUrl: coverUrl,
        bannerUrl: bannerUrl,
        description: description,
        genres: genres,
        score: score,
        episodes: episodes,
        durationMin: durationMin,
        format: format,
        season: season,
        seasonYear: seasonYear,
        status: status,
        studio: studio,
        trailerYoutubeId: trailerYoutubeId,
        streamingEpisodes: streamingEpisodes,
        characters: characters,
        cast: cast,
        related: related,
        latestEpisode: latestEpisode,
        latestAiredAt: latestAiredAt,
        sourceId: sourceId,
        sourceUrl: sourceUrl,
        isAdult: isAdult,
      );

  AnimeTitle copyWithEpisodes(List<AnimeEpisode> eps) => AnimeTitle(
        id: id,
        title: title,
        romaji: romaji,
        coverUrl: coverUrl,
        bannerUrl: bannerUrl,
        description: description,
        genres: genres,
        score: score,
        episodes: episodes,
        durationMin: durationMin,
        format: format,
        season: season,
        seasonYear: seasonYear,
        status: status,
        studio: studio,
        trailerYoutubeId: trailerYoutubeId,
        streamingEpisodes: eps,
        characters: characters,
        cast: cast,
        related: related,
        latestEpisode: latestEpisode,
        latestAiredAt: latestAiredAt,
        sourceId: sourceId,
        sourceUrl: sourceUrl,
        isAdult: isAdult,
      );

  String get metaLine {
    final parts = <String>[
      if (format.isNotEmpty) format.replaceAll('_', ' '),
      if (seasonYear != null) '$seasonYear',
      if (latestEpisode != null)
        'Ep $latestEpisode'
      else if (episodes != null)
        '$episodes eps',
      if (score != null) (score! / 10).toStringAsFixed(1),
    ];
    return parts.join('  ·  ');
  }

  List<AnimeCharacter> get castMembers => cast.isNotEmpty
      ? cast
      : [for (final n in characters) AnimeCharacter(name: n)];

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'romaji': romaji,
        'coverUrl': coverUrl,
        'bannerUrl': bannerUrl,
        'description': description,
        'genres': genres,
        'score': score,
        'episodes': episodes,
        'durationMin': durationMin,
        'format': format,
        'season': season,
        'seasonYear': seasonYear,
        'status': status,
        'studio': studio,
        'trailerYoutubeId': trailerYoutubeId,
        'streamingEpisodes': streamingEpisodes.map((e) => e.toJson()).toList(),
        'characters': characters,
        'cast': cast.map((c) => c.toJson()).toList(),
        if (latestEpisode != null) 'latestEpisode': latestEpisode,
        if (latestAiredAt != null) 'latestAiredAt': latestAiredAt,
        if (sourceId.isNotEmpty) 'sourceId': sourceId,
        if (sourceUrl.isNotEmpty) 'sourceUrl': sourceUrl,
        if (isAdult) 'isAdult': true,
      };

  factory AnimeTitle.fromJson(Map<String, dynamic> j) => AnimeTitle(
        id: '${j['id'] ?? ''}',
        title: '${j['title'] ?? ''}',
        romaji: '${j['romaji'] ?? ''}',
        coverUrl: '${j['coverUrl'] ?? ''}',
        bannerUrl: '${j['bannerUrl'] ?? ''}',
        description: '${j['description'] ?? ''}',
        genres: ((j['genres'] as List?) ?? const []).map((e) => '$e').toList(),
        score: (j['score'] as num?)?.toInt(),
        episodes: (j['episodes'] as num?)?.toInt(),
        durationMin: (j['durationMin'] as num?)?.toInt(),
        format: '${j['format'] ?? ''}',
        season: '${j['season'] ?? ''}',
        seasonYear: (j['seasonYear'] as num?)?.toInt(),
        status: '${j['status'] ?? ''}',
        studio: '${j['studio'] ?? ''}',
        trailerYoutubeId: '${j['trailerYoutubeId'] ?? ''}',
        streamingEpisodes: ((j['streamingEpisodes'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => AnimeEpisode.fromJson(e.cast<String, dynamic>()))
            .toList(),
        characters:
            ((j['characters'] as List?) ?? const []).map((e) => '$e').toList(),
        cast: ((j['cast'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => AnimeCharacter.fromJson(e.cast<String, dynamic>()))
            .where((c) => c.name.isNotEmpty)
            .toList(),
        latestEpisode: (j['latestEpisode'] as num?)?.toInt(),
        latestAiredAt: (j['latestAiredAt'] as num?)?.toInt(),
        sourceId: '${j['sourceId'] ?? ''}',
        sourceUrl: '${j['sourceUrl'] ?? ''}',
        isAdult: j['isAdult'] == true,
      );
}

class MuseVideo {
  final String videoId;
  final String title;
  final String thumbnail;
  final DateTime? published;

  const MuseVideo({
    required this.videoId,
    required this.title,
    this.thumbnail = '',
    this.published,
  });
}

class AiringItem {
  final AnimeTitle title;
  final int episode;
  final DateTime airingAt;

  const AiringItem({
    required this.title,
    required this.episode,
    required this.airingAt,
  });
}

List<AiringItem> parseScheduleForDayList(
    List<Map<String, dynamic>> rawList, DateTime day,
    {bool includeAdult = false}) {
  final start = DateTime(day.year, day.month, day.day);
  final end = start.add(const Duration(days: 1));
  final out = <AiringItem>[];

  for (final m in rawList) {
    final atSec = (m['airingAt'] as num?)?.toInt();
    if (atSec == null) continue;
    final airedAt = DateTime.fromMillisecondsSinceEpoch(atSec * 1000);
    if (airedAt.isBefore(start) || !airedAt.isBefore(end)) continue;

    AnimeTitle? card;
    if (m['media'] is Map) {
      final media = (m['media'] as Map).cast<String, dynamic>();
      if (!includeAdult && media['isAdult'] == true) continue;
      if (includeAdult && media['isAdult'] != true) continue;
      card = parseAniListMedia(media, includeAdult: includeAdult);
    } else if (m['titleJson'] is Map) {
      card = AnimeTitle.fromJson((m['titleJson'] as Map).cast<String, dynamic>());
      if (card.isAdult != includeAdult) continue;
    }
    if (card == null || card.title.isEmpty) continue;
    out.add(AiringItem(
      title: card,
      episode: (m['episode'] as num?)?.toInt() ?? 0,
      airingAt: airedAt,
    ));
  }
  return out;
}

/// Parses recently aired episode schedules newest-first, de-duplicated per
/// series so each card represents the newest episode that has already aired.
List<AiringItem> parseRecentAiredList(
  List<Map<String, dynamic>> rawList, {
  bool includeAdult = false,
  int limit = 12,
}) {
  final now = DateTime.now();
  final seenIds = <String>{};
  final out = <AiringItem>[];

  for (final m in rawList) {
    final atSec = (m['airingAt'] as num?)?.toInt();
    final ep = (m['episode'] as num?)?.toInt() ?? 0;
    if (atSec == null || ep <= 0) continue;
    final airedAt = DateTime.fromMillisecondsSinceEpoch(atSec * 1000);
    if (airedAt.isAfter(now)) continue;

    AnimeTitle? card;
    if (m['media'] is Map) {
      final media = (m['media'] as Map).cast<String, dynamic>();
      if (!includeAdult && media['isAdult'] == true) continue;
      if (includeAdult && media['isAdult'] != true) continue;
      card = parseAniListMedia(media, includeAdult: includeAdult);
    } else if (m['titleJson'] is Map) {
      card = AnimeTitle.fromJson((m['titleJson'] as Map).cast<String, dynamic>());
      if (card.isAdult != includeAdult) continue;
    }
    if (card == null || card.title.isEmpty || !card.isReleasedAndPlayable) {
      continue;
    }
    if (!seenIds.add(card.id)) continue;
    out.add(AiringItem(title: card, episode: ep, airingAt: airedAt));
  }
  out.sort((a, b) => b.airingAt.compareTo(a.airingAt));
  if (out.length > limit) return out.sublist(0, limit);
  return out;
}

// ---- helpers ----

String stripHtml(String? raw) {
  if (raw == null || raw.isEmpty) return '';
  var s = raw
      .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
      .replaceAll(RegExp(r'</p\s*>', caseSensitive: false), '\n\n')
      .replaceAll(RegExp(r'<[^>]+>'), '');
  s = s
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#039;', "'")
      .replaceAll('&apos;', "'")
      .replaceAll('&nbsp;', ' ');
  return s.replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();
}

String cleanSynopsis(String? raw) {
  var s = stripHtml(raw);
  if (s.isEmpty) return '';
  s = s.replaceAll('~!', '').replaceAll('!~', '');
  s = s.replaceAllMapped(
      RegExp(r'!?\[([^\]]*)\]\([^)]*\)'), (m) => m.group(1) ?? '');
  s = s.replaceAll(RegExp(r'(\*\*|__)'), '');
  final kept = <String>[];
  for (final line in s.split('\n')) {
    final t = line.trim();
    if (RegExp(r'^[-•*]\s+.*\(\s*(episode|ep)\.?\s*\d+\s*\)\s*$',
            caseSensitive: false)
        .hasMatch(t)) {
      continue;
    }
    if (RegExp(r'^(episode|ep)\.?\s*\d+\s*[:\-–]', caseSensitive: false)
        .hasMatch(t)) {
      continue;
    }
    kept.add(line);
  }
  s = kept.join('\n');
  s = s.replaceAll(RegExp(r'(\n\s*[-•*]\s+[^\n]*){3,}\s*$'), '');
  return s.replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();
}

String youtubeIdFromUrl(String? url) {
  if (url == null || url.isEmpty) return '';
  final uri = Uri.tryParse(url.trim());
  if (uri == null) return '';
  final host = uri.host.toLowerCase();
  if (host == 'youtu.be') {
    return uri.pathSegments.isNotEmpty ? uri.pathSegments.first : '';
  }
  if (!host.endsWith('youtube.com') && !host.endsWith('youtube-nocookie.com')) {
    return '';
  }
  final v = uri.queryParameters['v'];
  if (v != null && v.isNotEmpty) return v;
  final seg = uri.pathSegments;
  for (var i = 0; i + 1 < seg.length; i++) {
    if (const {'embed', 'shorts', 'live', 'v'}.contains(seg[i])) {
      return seg[i + 1];
    }
  }
  return '';
}

int? episodeNumberFromTitle(String title) {
  final m = RegExp(r'(?:episode|ep\.?|#)\s*(\d{1,4})\b', caseSensitive: false)
      .firstMatch(title);
  if (m != null) return int.tryParse(m.group(1)!);
  final m2 =
      RegExp(r'\bEP\s*(\d{1,4})\b', caseSensitive: false).firstMatch(title);
  return m2 == null ? null : int.tryParse(m2.group(1)!);
}

String normalizeTitle(String s) => s
    .toLowerCase()
    .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

List<AnimeEpisode> matchMuseEpisodes(AnimeTitle anime, List<MuseVideo> videos) {
  final names = <String>{
    normalizeTitle(anime.title),
    normalizeTitle(anime.romaji),
  }..removeWhere((n) => n.length < 4);
  if (names.isEmpty) return const [];
  final out = <AnimeEpisode>[];
  final seen = <String>{};
  for (final v in videos) {
    final vt = normalizeTitle(v.title);
    final hit = names.any((n) => vt.contains(n));
    if (!hit || !seen.add(v.videoId)) continue;
    out.add(AnimeEpisode(
      number: episodeNumberFromTitle(v.title),
      title: v.title,
      youtubeId: v.videoId,
      thumbnail: v.thumbnail,
      site: 'Muse Asia on YouTube',
      kind: classifyAnimeVideo(v.title),
    ));
  }
  out.sort(compareAnimeVideos);
  return out;
}

int compareAnimeVideos(AnimeEpisode a, AnimeEpisode b) {
  final ka = a.isEpisode ? 0 : 1;
  final kb = b.isEpisode ? 0 : 1;
  if (ka != kb) return ka.compareTo(kb);
  return (a.number ?? 9999).compareTo(b.number ?? 9999);
}

List<AnimeEpisode> mergeEpisodes(List<AnimeEpisode> a, List<AnimeEpisode> b) {
  final seen = <String>{};
  final out = <AnimeEpisode>[];
  for (final e in [...a, ...b]) {
    final key = e.watchedKey;
    if (key.isEmpty || !seen.add(key)) continue;
    out.add(e);
  }
  out.sort(compareAnimeVideos);
  return out;
}

// ---- AniList parsing (legacy + fallback) ----

AnimeTitle parseAniListMedia(Map<String, dynamic> m,
    {bool includeAdult = false}) {
  final title = (m['title'] as Map?)?.cast<String, dynamic>() ?? const {};
  final cover = (m['coverImage'] as Map?)?.cast<String, dynamic>() ?? const {};
  final trailer = (m['trailer'] as Map?)?.cast<String, dynamic>();
  final studios = ((m['studios'] as Map?)?['nodes'] as List?) ?? const [];
  final chars = ((m['characters'] as Map?)?['nodes'] as List?) ?? const [];
  final cast = parseAniListCast(m);
  final genres = ((m['genres'] as List?) ?? const []).map((e) => '$e').toList();
  final isAdult = m['isAdult'] == true ||
      genres.any((g) => g.toLowerCase() == 'hentai');
  final eps = <AnimeEpisode>[];
  for (final e in ((m['streamingEpisodes'] as List?) ?? const [])) {
    if (e is! Map) continue;
    final em = e.cast<String, dynamic>();
    final yt = youtubeIdFromUrl('${em['url'] ?? ''}');
    if (yt.isEmpty) continue;
    final t = '${em['title'] ?? ''}';
    eps.add(AnimeEpisode(
      number: episodeNumberFromTitle(t),
      title: t,
      youtubeId: yt,
      thumbnail: '${em['thumbnail'] ?? ''}',
      site: 'YouTube',
      kind: classifyAnimeVideo(t),
    ));
  }
  eps.sort(compareAnimeVideos);
  return AnimeTitle(
    related: parseAniListRelated(m, includeAdult: includeAdult),
    id: 'anilist:${m['id']}',
    title: '${title['english'] ?? title['romaji'] ?? title['native'] ?? ''}',
    romaji: '${title['romaji'] ?? ''}',
    coverUrl: '${cover['extraLarge'] ?? cover['large'] ?? ''}',
    bannerUrl: '${m['bannerImage'] ?? ''}',
    description: cleanSynopsis(m['description'] as String?),
    genres: genres,
    score: (m['averageScore'] as num?)?.toInt(),
    episodes: (m['episodes'] as num?)?.toInt(),
    durationMin: (m['duration'] as num?)?.toInt(),
    format: '${m['format'] ?? ''}',
    season: '${m['season'] ?? ''}',
    seasonYear: (m['seasonYear'] as num?)?.toInt(),
    status: '${m['status'] ?? ''}',
    studio: studios.isNotEmpty && studios.first is Map
        ? '${(studios.first as Map)['name'] ?? ''}'
        : '',
    trailerYoutubeId: (trailer != null && trailer['site'] == 'youtube')
        ? '${trailer['id'] ?? ''}'
        : '',
    streamingEpisodes: eps,
    characters: cast.isNotEmpty
        ? cast.map((c) => c.name).toList()
        : chars
            .whereType<Map>()
            .map((c) => '${((c['name'] as Map?)?['full']) ?? ''}')
            .where((n) => n.isNotEmpty)
            .toList(),
    cast: cast,
    isAdult: isAdult,
  );
}

List<AnimeCharacter> parseAniListCast(Map<String, dynamic> m) {
  final chars = m['characters'] as Map?;
  if (chars == null) return const [];
  final out = <AnimeCharacter>[];
  final edges = (chars['edges'] as List?) ?? const [];
  for (final e in edges.whereType<Map>()) {
    final em = e.cast<String, dynamic>();
    final node = (em['node'] as Map?)?.cast<String, dynamic>();
    if (node == null) continue;
    final name = '${(node['name'] as Map?)?['full'] ?? ''}'.trim();
    if (name.isEmpty) continue;
    final img = (node['image'] as Map?)?.cast<String, dynamic>();
    final vas = (em['voiceActors'] as List?) ?? const [];
    final va = vas.isNotEmpty && vas.first is Map
        ? (vas.first as Map).cast<String, dynamic>()
        : null;
    final vaImg = (va?['image'] as Map?)?.cast<String, dynamic>();
    out.add(AnimeCharacter(
      name: name,
      imageUrl: '${img?['large'] ?? img?['medium'] ?? ''}',
      role: '${em['role'] ?? ''}',
      voiceActor: '${(va?['name'] as Map?)?['full'] ?? ''}'.trim(),
      voiceActorImage: '${vaImg?['large'] ?? vaImg?['medium'] ?? ''}',
    ));
  }
  if (out.isNotEmpty) return out;
  for (final c in ((chars['nodes'] as List?) ?? const []).whereType<Map>()) {
    final cm = c.cast<String, dynamic>();
    final name = '${(cm['name'] as Map?)?['full'] ?? ''}'.trim();
    if (name.isEmpty) continue;
    final img = (cm['image'] as Map?)?.cast<String, dynamic>();
    out.add(AnimeCharacter(
      name: name,
      imageUrl: '${img?['large'] ?? img?['medium'] ?? ''}',
    ));
  }
  return out;
}

bool _isSafeRelated(Map<String, dynamic> node, {bool includeAdult = false}) {
  if (includeAdult) return true;
  if (node['isAdult'] == true) return false;
  final genres = ((node['genres'] as List?) ?? const []).map((g) => '$g');
  if (genres.any((g) => g.toLowerCase() == 'hentai')) return false;
  return true;
}

List<AnimeTitle> parseAniListRelated(Map<String, dynamic> m,
    {bool includeAdult = false}) {
  final out = <AnimeTitle>[];
  final seen = <int>{};
  final relEdges =
      ((m['relations'] as Map?)?['edges'] as List?) ?? const [];
  for (final e in relEdges.whereType<Map>()) {
    final em = e.cast<String, dynamic>();
    final node = (em['node'] as Map?)?.cast<String, dynamic>();
    if (node == null || !_isSafeRelated(node, includeAdult: includeAdult)) {
      continue;
    }
    final fmt = '${node['format'] ?? ''}';
    if (fmt == 'MANGA' || fmt == 'NOVEL' || fmt == 'ONE_SHOT') continue;
    final id = (node['id'] as num?)?.toInt();
    if (id == null || !seen.add(id)) continue;
    out.add(parseAniListMedia(node, includeAdult: includeAdult));
  }
  final recNodes =
      ((m['recommendations'] as Map?)?['nodes'] as List?) ?? const [];
  for (final n in recNodes.whereType<Map>()) {
    final rec = (n['mediaRecommendation'] as Map?)?.cast<String, dynamic>();
    if (rec == null || !_isSafeRelated(rec, includeAdult: includeAdult)) {
      continue;
    }
    final id = (rec['id'] as num?)?.toInt();
    if (id == null || !seen.add(id)) continue;
    out.add(parseAniListMedia(rec, includeAdult: includeAdult));
  }
  return out;
}

List<AnimeTitle> parseAniListPage(Map<String, dynamic> json,
    {bool includeAdult = false}) {
  final media = ((json['data'] as Map?)?['Page'] as Map?)?['media'] as List?;
  if (media == null) return const [];
  final out = <AnimeTitle>[];
  for (final e in media.whereType<Map>()) {
    final m = e.cast<String, dynamic>();
    if (!includeAdult) {
      if (m['isAdult'] == true) continue;
      final genres = ((m['genres'] as List?) ?? const []).map((g) => '$g');
      if (genres.any((g) => g.toLowerCase() == 'hentai')) continue;
    }
    final parsed = parseAniListMedia(m, includeAdult: includeAdult);
    if (!parsed.isReleasedAndPlayable) continue;
    out.add(parsed);
  }
  return out;
}

bool aniListHasNextPage(Map<String, dynamic> json) {
  final info =
      ((json['data'] as Map?)?['Page'] as Map?)?['pageInfo'] as Map?;
  return info?['hasNextPage'] == true;
}

// ---- Jikan (MAL) fallback parsing ----

AnimeTitle parseJikanAnime(Map<String, dynamic> j) {
  final images = (j['images'] as Map?)?.cast<String, dynamic>() ?? const {};
  final jpg = (images['jpg'] as Map?)?.cast<String, dynamic>() ?? const {};
  final trailer = (j['trailer'] as Map?)?.cast<String, dynamic>();
  final genres = [
    for (final g in ((j['genres'] as List?) ?? const []).whereType<Map>())
      '${g['name'] ?? ''}',
  ]..removeWhere((g) => g.isEmpty);
  final studios = [
    for (final s in ((j['studios'] as List?) ?? const []).whereType<Map>())
      '${s['name'] ?? ''}',
  ]..removeWhere((s) => s.isEmpty);
  final rawScore = (j['score'] as num?)?.toDouble();
  final ytId = '${trailer?['youtube_id'] ?? ''}'.isNotEmpty
      ? '${trailer?['youtube_id']}'
      : youtubeIdFromUrl('${trailer?['embed_url'] ?? trailer?['url'] ?? ''}');
  return AnimeTitle(
    id: 'jikan:${j['mal_id']}',
    title: '${j['title_english'] ?? j['title'] ?? ''}',
    romaji: '${j['title'] ?? ''}',
    coverUrl: '${jpg['large_image_url'] ?? jpg['image_url'] ?? ''}',
    description: cleanSynopsis(j['synopsis'] as String?),
    genres: genres,
    score: rawScore == null ? null : (rawScore * 10).round(),
    episodes: (j['episodes'] as num?)?.toInt(),
    format: '${j['type'] ?? ''}',
    season: '${j['season'] ?? ''}'.toUpperCase(),
    seasonYear: (j['year'] as num?)?.toInt(),
    status: '${j['status'] ?? ''}',
    studio: studios.isNotEmpty ? studios.first : '',
    trailerYoutubeId: ytId,
    isAdult: '${j['rating'] ?? ''}'.toLowerCase().contains('rx') ||
        genres.any((g) => g.toLowerCase() == 'hentai'),
  );
}

List<AnimeTitle> parseJikanList(Map<String, dynamic> json) {
  final data = json['data'] as List?;
  if (data == null) return const [];
  final out = <AnimeTitle>[];
  for (final e in data.whereType<Map>()) {
    final m = e.cast<String, dynamic>();
    final genres = ((m['genres'] as List?) ?? const [])
        .whereType<Map>()
        .map((g) => '${g['name'] ?? ''}'.toLowerCase());
    if (genres.contains('hentai')) continue;
    final parsed = parseJikanAnime(m);
    final rawStatus = parsed.status.toLowerCase();
    if (rawStatus.contains('not yet')) continue;
    if (!parsed.isReleasedAndPlayable) continue;
    out.add(parsed);
  }
  return out;
}

List<AnimeTitle> parseJikanRecommendations(Map<String, dynamic> json) {
  final data = json['data'] as List?;
  if (data == null) return const [];
  final out = <AnimeTitle>[];
  final seen = <int>{};
  for (final item in data.whereType<Map>().take(14)) {
    final entry = (item['entry'] as Map?)?.cast<String, dynamic>();
    if (entry == null) continue;
    final id = (entry['mal_id'] as num?)?.toInt();
    if (id == null || !seen.add(id)) continue;
    final images =
        (entry['images'] as Map?)?.cast<String, dynamic>() ?? const {};
    final jpg = (images['jpg'] as Map?)?.cast<String, dynamic>() ?? const {};
    out.add(AnimeTitle(
      id: 'jikan:$id',
      title: '${entry['title'] ?? ''}',
      coverUrl: '${jpg['large_image_url'] ?? jpg['image_url'] ?? ''}',
    ));
  }
  return out;
}

// ---- Muse Asia YouTube RSS parsing ----

List<MuseVideo> parseMuseRss(String xml) {
  final out = <MuseVideo>[];
  final entries = RegExp(r'<entry>([\s\S]*?)</entry>').allMatches(xml);
  for (final m in entries) {
    final block = m.group(1) ?? '';
    final id = _xmlTag(block, 'yt:videoId');
    final title = _xmlUnescape(_xmlTag(block, 'title'));
    if (id.isEmpty || title.isEmpty) continue;
    final thumbMatch =
        RegExp(r'<media:thumbnail[^>]+url="([^"]+)"').firstMatch(block);
    final pub = DateTime.tryParse(_xmlTag(block, 'published'));
    out.add(MuseVideo(
      videoId: id,
      title: title,
      thumbnail:
          thumbMatch?.group(1) ?? 'https://i.ytimg.com/vi/$id/hqdefault.jpg',
      published: pub,
    ));
  }
  return out;
}

String _xmlTag(String block, String tag) {
  final m = RegExp('<$tag>([\\s\\S]*?)</$tag>').firstMatch(block);
  return m?.group(1)?.trim() ?? '';
}

String _xmlUnescape(String s) => s
    .replaceAll('&amp;', '&')
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&#39;', "'")
    .replaceAll('&apos;', "'");

String encodeTitles(List<AnimeTitle> items) =>
    jsonEncode(items.map((e) => e.toJson()).toList());

List<AnimeTitle> decodeTitles(String raw) {
  try {
    final decoded = jsonDecode(raw) as List;
    return decoded
        .whereType<Map>()
        .map((e) => AnimeTitle.fromJson(e.cast<String, dynamic>()))
        .where((a) => a.id.isNotEmpty)
        .toList();
  } catch (_) {
    return const [];
  }
}

// ---- Comment keys (v1.9.3) ----
// Anime comments reuse the manga comments backend with opaque
// keys: series scope 'anime:<title id>', episode scope
// 'ep:<number>' (or 'ep:yt:<video id>' / 'ep:<watchId>' when unnumbered).
String animeCommentKey(AnimeTitle anime) => 'anime:${anime.id}';

String animeEpisodeCommentKey(AnimeEpisode episode) =>
    episode.number != null
        ? 'ep:${episode.number}'
        : (episode.youtubeId.isNotEmpty
            ? 'ep:yt:${episode.youtubeId}'
            : 'ep:${episode.watchId}');

