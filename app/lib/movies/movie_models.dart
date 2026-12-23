// Pure-Dart Movies & TV data models (100% Backend-Free).
// Metadata source: public Stremio Cinemeta v3 (IMDb-keyed, zero API keys).
import 'dart:convert';

class MovieEpisode {
  final String id;
  final int season;
  final int episode;
  final String title;
  final String overview;
  final String thumbnail;
  final String released;

  const MovieEpisode({
    required this.id,
    required this.season,
    required this.episode,
    required this.title,
    this.overview = '',
    this.thumbnail = '',
    this.released = '',
  });

  String get label => 'S${season.toString().padLeft(2, '0')}E${episode.toString().padLeft(2, '0')}';

  Map<String, dynamic> toJson() => {
        'id': id,
        'season': season,
        'episode': episode,
        'title': title,
        'overview': overview,
        'thumbnail': thumbnail,
        'released': released,
      };

  factory MovieEpisode.fromJson(Map<String, dynamic> j) => MovieEpisode(
        id: '${j['id'] ?? ''}',
        season: (j['season'] as num?)?.toInt() ?? 1,
        episode: (j['episode'] as num?)?.toInt() ?? 1,
        title: '${j['title'] ?? j['name'] ?? ''}'.trim(),
        overview: '${j['overview'] ?? j['description'] ?? ''}'.trim(),
        thumbnail: '${j['thumbnail'] ?? ''}'.trim(),
        released: '${j['released'] ?? ''}'.trim(),
      );
}

class MovieItem {
  final String id; // IMDb id, e.g. 'tt0111161'
  final String type; // 'movie' | 'series'
  final String title;
  final String posterUrl;
  final String bannerUrl;
  final String description;
  final String year;
  final String rating;
  final String runtime;
  final List<String> genres;
  final List<String> cast;
  final List<String> director;
  final List<String> writer;
  final String status;
  final String country;
  final String language;
  final String awards;
  final String imdbVotes;
  final String released;
  final String trailerYoutubeId;
  final String tmdbId;
  final List<MovieEpisode> episodes;

  const MovieItem({
    required this.id,
    required this.type,
    required this.title,
    this.posterUrl = '',
    this.bannerUrl = '',
    this.description = '',
    this.year = '',
    this.rating = '',
    this.runtime = '',
    this.genres = const [],
    this.cast = const [],
    this.director = const [],
    this.writer = const [],
    this.status = '',
    this.country = '',
    this.language = '',
    this.awards = '',
    this.imdbVotes = '',
    this.released = '',
    this.trailerYoutubeId = '',
    this.tmdbId = '',
    this.episodes = const [],
  });

  bool get isSeries => type == 'series';
  bool get isAdult => genres.any((g) {
        final low = g.toLowerCase();
        return low == 'adult' || low == 'erotica';
      });
  String get imdbId => id.startsWith('tt') ? id : id.split(':').last;

  String get metaLine => [
        isSeries ? 'SERIES' : 'MOVIE',
        if (year.isNotEmpty) year,
        if (rating.isNotEmpty) '★ $rating',
        if (runtime.isNotEmpty) runtime,
      ].join(' · ');

  List<int> get seasons {
    final s = episodes.map((e) => e.season).toSet().toList()..sort();
    return s;
  }

  List<MovieEpisode> episodesForSeason(int season) =>
      episodes.where((e) => e.season == season).toList()
        ..sort((a, b) => a.episode.compareTo(b.episode));

  MovieItem copyWith({
    String? bannerUrl,
    String? description,
    String? year,
    String? rating,
    String? runtime,
    List<String>? genres,
    List<String>? cast,
    List<String>? director,
    List<String>? writer,
    String? status,
    String? country,
    String? language,
    String? awards,
    String? imdbVotes,
    String? released,
    String? trailerYoutubeId,
    String? tmdbId,
    List<MovieEpisode>? episodes,
  }) =>
      MovieItem(
        id: id,
        type: type,
        title: title,
        posterUrl: posterUrl,
        bannerUrl: bannerUrl ?? this.bannerUrl,
        description: description ?? this.description,
        year: year ?? this.year,
        rating: rating ?? this.rating,
        runtime: runtime ?? this.runtime,
        genres: genres ?? this.genres,
        cast: cast ?? this.cast,
        director: director ?? this.director,
        writer: writer ?? this.writer,
        status: status ?? this.status,
        country: country ?? this.country,
        language: language ?? this.language,
        awards: awards ?? this.awards,
        imdbVotes: imdbVotes ?? this.imdbVotes,
        released: released ?? this.released,
        trailerYoutubeId: trailerYoutubeId ?? this.trailerYoutubeId,
        tmdbId: tmdbId ?? this.tmdbId,
        episodes: episodes ?? this.episodes,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'type': type,
        'title': title,
        'posterUrl': posterUrl,
        'bannerUrl': bannerUrl,
        'description': description,
        'year': year,
        'rating': rating,
        'runtime': runtime,
        'genres': genres,
        'cast': cast,
        'director': director,
        if (writer.isNotEmpty) 'writer': writer,
        if (status.isNotEmpty) 'status': status,
        if (country.isNotEmpty) 'country': country,
        if (language.isNotEmpty) 'language': language,
        if (awards.isNotEmpty) 'awards': awards,
        if (imdbVotes.isNotEmpty) 'imdbVotes': imdbVotes,
        if (released.isNotEmpty) 'released': released,
        'trailerYoutubeId': trailerYoutubeId,
        if (tmdbId.isNotEmpty) 'tmdbId': tmdbId,
      };

  static List<String> _parseStringList(Object? raw) {
    if (raw is List) {
      return raw.map((e) => '$e'.trim()).where((e) => e.isNotEmpty).toList();
    }
    if (raw is String && raw.trim().isNotEmpty) {
      return raw
          .split(',')
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();
    }
    return const [];
  }

  factory MovieItem.fromJson(Map<String, dynamic> j) => MovieItem(
        id: '${j['id'] ?? ''}'.trim(),
        type: '${j['type'] ?? 'movie'}'.trim().toLowerCase() == 'series'
            ? 'series'
            : 'movie',
        title: '${j['title'] ?? j['name'] ?? ''}'.trim(),
        posterUrl: '${j['posterUrl'] ?? j['poster'] ?? ''}'.trim(),
        bannerUrl: '${j['bannerUrl'] ?? j['background'] ?? ''}'.trim(),
        description: '${j['description'] ?? ''}'.trim(),
        year: '${j['year'] ?? j['releaseInfo'] ?? ''}'.trim(),
        rating: '${j['rating'] ?? j['imdbRating'] ?? ''}'.trim(),
        runtime: '${j['runtime'] ?? ''}'.trim(),
        genres: _parseStringList(j['genres']),
        cast: _parseStringList(j['cast']),
        director: _parseStringList(j['director']),
        writer: _parseStringList(j['writer']),
        status: '${j['status'] ?? ''}'.trim(),
        country: '${j['country'] ?? ''}'.trim(),
        language: '${j['language'] ?? ''}'.trim(),
        awards: '${j['awards'] ?? ''}'.trim(),
        imdbVotes: '${j['imdbVotes'] ?? ''}'.trim(),
        released: '${j['released'] ?? ''}'.trim(),
        trailerYoutubeId: '${j['trailerYoutubeId'] ?? ''}'.trim(),
        tmdbId: '${j['tmdbId'] ?? j['moviedb_id'] ?? ''}'.trim(),
      );

  /// Parses a Stremio Cinemeta v3 `meta` JSON object.
  factory MovieItem.fromCinemeta(Map<String, dynamic> j) {
    final id = '${j['imdb_id'] ?? j['id'] ?? ''}'.trim();
    final type = '${j['type'] ?? 'movie'}'.trim().toLowerCase() == 'series'
        ? 'series'
        : 'movie';
    final trailers = (j['trailers'] as List?) ?? const [];
    var trailerYt = '';
    for (final t in trailers.whereType<Map>()) {
      final src = '${t['source'] ?? ''}'.trim();
      if (src.isNotEmpty) {
        trailerYt = src;
        break;
      }
    }
    final rawVideos = (j['videos'] as List?) ?? const [];
    final eps = <MovieEpisode>[];
    for (final v in rawVideos.whereType<Map>()) {
      final season = (v['season'] as num?)?.toInt() ?? 0;
      final epNum =
          (v['episode'] as num?)?.toInt() ?? (v['number'] as num?)?.toInt() ?? 0;
      if (season < 1 || epNum < 1) continue;
      eps.add(MovieEpisode(
        id: '${v['id'] ?? '$id:$season:$epNum'}',
        season: season,
        episode: epNum,
        title: '${v['name'] ?? v['title'] ?? 'Episode $epNum'}'.trim(),
        overview: '${v['overview'] ?? v['description'] ?? ''}'.trim(),
        thumbnail: '${v['thumbnail'] ?? ''}'.trim(),
        released: '${v['released'] ?? ''}'.trim(),
      ));
    }
    eps.sort((a, b) {
      final s = a.season.compareTo(b.season);
      return s != 0 ? s : a.episode.compareTo(b.episode);
    });
    return MovieItem(
      id: id,
      type: type,
      title: '${j['name'] ?? ''}'.trim(),
      posterUrl: '${j['poster'] ?? ''}'.trim(),
      bannerUrl: '${j['background'] ?? ''}'.trim(),
      description: '${j['description'] ?? ''}'.trim(),
      year: '${j['releaseInfo'] ?? j['year'] ?? ''}'.trim(),
      rating: '${j['imdbRating'] ?? ''}'.trim(),
      runtime: '${j['runtime'] ?? ''}'.trim(),
      genres: _parseStringList(j['genres'] ?? j['genre']),
      cast: _parseStringList(j['cast']),
      director: _parseStringList(j['director']),
      writer: _parseStringList(j['writer']),
      status: '${j['status'] ?? ''}'.trim(),
      country: '${j['country'] ?? ''}'.trim(),
      language: '${j['language'] ?? ''}'.trim(),
      awards: '${j['awards'] ?? ''}'.trim(),
      imdbVotes: '${j['imdbVotes'] ?? ''}'.trim(),
      released: '${j['released'] ?? ''}'.trim(),
      trailerYoutubeId: trailerYt,
      tmdbId: '${j['moviedb_id'] ?? ''}'.trim(),
      episodes: eps,
    );
  }
}

class MovieStreamSource {
  final String sourceId;
  final String serverName;
  final String embedUrl;
  final String referer;
  final String quality;

  const MovieStreamSource({
    required this.sourceId,
    required this.serverName,
    required this.embedUrl,
    this.referer = '',
    this.quality = 'HD',
  });
}

class MovieHomeData {
  final List<MovieItem> spotlight;
  final List<MovieItem> popularMovies;
  final List<MovieItem> popularSeries;
  final List<MovieItem> topRatedMovies;
  final List<MovieItem> newMovies;
  final List<MovieItem> newSeries;
  final List<MovieItem> actionMovies;
  final List<MovieItem> sciFiMovies;
  final List<MovieItem> thrillerMovies;
  final List<MovieItem> comedyMovies;
  final List<MovieItem> animationMovies;

  const MovieHomeData({
    this.spotlight = const [],
    this.popularMovies = const [],
    this.popularSeries = const [],
    this.topRatedMovies = const [],
    this.newMovies = const [],
    this.newSeries = const [],
    this.actionMovies = const [],
    this.sciFiMovies = const [],
    this.thrillerMovies = const [],
    this.comedyMovies = const [],
    this.animationMovies = const [],
  });

  bool get isEmpty =>
      spotlight.isEmpty && popularMovies.isEmpty && popularSeries.isEmpty;

  Map<String, dynamic> toJson() => {
        'spotlight': spotlight.map((e) => e.toJson()).toList(),
        'popularMovies': popularMovies.map((e) => e.toJson()).toList(),
        'popularSeries': popularSeries.map((e) => e.toJson()).toList(),
        'topRatedMovies': topRatedMovies.map((e) => e.toJson()).toList(),
        'newMovies': newMovies.map((e) => e.toJson()).toList(),
        'newSeries': newSeries.map((e) => e.toJson()).toList(),
        'actionMovies': actionMovies.map((e) => e.toJson()).toList(),
        'sciFiMovies': sciFiMovies.map((e) => e.toJson()).toList(),
        'thrillerMovies': thrillerMovies.map((e) => e.toJson()).toList(),
        'comedyMovies': comedyMovies.map((e) => e.toJson()).toList(),
        'animationMovies': animationMovies.map((e) => e.toJson()).toList(),
      };

  factory MovieHomeData.fromJson(Map<String, dynamic> j) {
    List<MovieItem> parseList(String key) => ((j[key] as List?) ?? const [])
        .whereType<Map>()
        .map((m) => MovieItem.fromJson(m.cast<String, dynamic>()))
        .where((e) => e.id.isNotEmpty && e.title.isNotEmpty)
        .toList();
    return MovieHomeData(
      spotlight: parseList('spotlight'),
      popularMovies: parseList('popularMovies'),
      popularSeries: parseList('popularSeries'),
      topRatedMovies: parseList('topRatedMovies'),
      newMovies: parseList('newMovies'),
      newSeries: parseList('newSeries'),
      actionMovies: parseList('actionMovies'),
      sciFiMovies: parseList('sciFiMovies'),
      thrillerMovies: parseList('thrillerMovies'),
      comedyMovies: parseList('comedyMovies'),
      animationMovies: parseList('animationMovies'),
    );
  }
}

String encodeMovieItems(List<MovieItem> items) =>
    jsonEncode(items.map((e) => e.toJson()).toList());

List<MovieItem> decodeMovieItems(String raw) {
  final decoded = jsonDecode(raw);
  if (decoded is! List) return const [];
  return decoded
      .whereType<Map>()
      .map((m) => MovieItem.fromJson(m.cast<String, dynamic>()))
      .where((e) => e.id.isNotEmpty && e.title.isNotEmpty)
      .toList();
}

const List<String> kMovieGenres = [
  'Action',
  'Adventure',
  'Animation',
  'Comedy',
  'Crime',
  'Documentary',
  'Drama',
  'Family',
  'Fantasy',
  'Horror',
  'Mystery',
  'Romance',
  'Sci-Fi',
  'Thriller',
];
