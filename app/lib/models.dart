// Data models matching the XCOMIX backend JSON shapes.

/// Source key carried by a manga id of the form `source--slug`
/// (e.g. `nhentai-to--g-692654`, `buddy--one-piece`), or '' when the id
/// carries no known source prefix. Server library/history rows have the
/// key but no `source` field, so Manga built from them derives the
/// source here instead of resolving by title search — exact title
/// search cannot match adult-gallery English titles, so those
/// bookmarks would never open.
String sourceKeyFromMangaId(String id) {
  const known = {
    'katana',
    'buddy',
    'manganato',
    'manhuahot',
    'mangatown',
    'nhentai-to',
    'hentaifox',
    'hentaidb',
    'fwn-net',
    'fwn-org',
    'fwn-com',
    'novelfull',
    'novelweb',
  };
  final idx = id.indexOf('--');
  if (idx <= 0) return '';
  final key = id.substring(0, idx);
  return known.contains(key) ? key : '';
}

/// Novel source keys (v1.9.0). Media is derived from the id's
/// source-key prefix — server rows carry no media field, and
/// Manga.type is not a reliable discriminator.
const kNovelSourceKeys = {
  'fwn-net',
  'fwn-org',
  'fwn-com',
  'novelfull',
  'novelweb',
};

bool isNovelSourceKey(String key) => kNovelSourceKeys.contains(key);

bool isNovelId(String id) {
  final idx = id.indexOf('--');
  return idx > 0 && isNovelSourceKey(id.substring(0, idx));
}

bool isNovelManga(Manga m) =>
    isNovelSourceKey(m.source) || isNovelId(m.id);

class Manga {
  final String id;
  final String slug;
  final String title;
  final String coverUrl;
  final String status;
  final String type;
  final bool isAdult;
  final int views;
  final int? chapterCount;
  final double? avgRating;
  final String? latestChapter;
  final String? lastChapterAt;
  final String? updatedAt;
  final int?
      followsCount; // follows / bookmarks where the source publishes a count
  // Direct-source origin (the old backend is dead; catalog now comes
  // straight from source sites via CatalogService).
  final String source; // e.g. 'katana'
  final String sourceUrl; // detail page URL on the source site
  final List<String> genres;

  Manga({
    required this.id,
    required this.slug,
    required this.title,
    required this.coverUrl,
    required this.status,
    required this.type,
    required this.isAdult,
    this.views = 0,
    this.chapterCount,
    this.avgRating,
    this.latestChapter,
    this.lastChapterAt,
    this.updatedAt,
    this.followsCount,
    this.source = '',
    this.sourceUrl = '',
    this.genres = const [],
  });

  /// Convenience constructor for manga built directly from a source site
  /// (no backend JSON involved).
  Manga.direct({
    required this.id,
    required this.slug,
    required this.title,
    required this.coverUrl,
    required this.status,
    required this.type,
    required this.isAdult,
    required this.source,
    required this.sourceUrl,
    this.genres = const [],
    this.views = 0,
    this.chapterCount,
    this.avgRating,
    this.latestChapter,
    this.lastChapterAt,
    this.updatedAt,
    this.followsCount,
  });

  factory Manga.fromJson(Map<String, dynamic> j) => Manga(
        id: '${j['id'] ?? ''}',
        slug: '${j['slug'] ?? ''}',
        title: '${j['title'] ?? 'Untitled'}',
        coverUrl: '${j['cover_url'] ?? ''}',
        status: '${j['status'] ?? 'Ongoing'}',
        type: '${j['type'] ?? 'Manga'}',
        isAdult: adultFlagFromJson(j['is_18_plus'], '${j['id'] ?? ''}'),
        views: int.tryParse('${j['views'] ?? 0}') ?? 0,
        chapterCount: j['chapter_count'] != null
            ? int.tryParse('${j['chapter_count']}')
            : null,
        avgRating: j['avg_rating'] != null
            ? double.tryParse('${j['avg_rating']}')
            : null,
        latestChapter:
            j['latest_chapter'] != null ? '${j['latest_chapter']}' : null,
        lastChapterAt:
            j['last_chapter_at'] != null ? '${j['last_chapter_at']}' : null,
        updatedAt: j['updated_at'] != null ? '${j['updated_at']}' : null,
        followsCount: j['follows_count'] != null
            ? int.tryParse('${j['follows_count']}')
            : null,
        source: '${j['source'] ?? ''}'.isNotEmpty
            ? '${j['source']}'
            : sourceKeyFromMangaId('${j['id'] ?? ''}'),
        sourceUrl: '${j['source_url'] ?? ''}',
        genres: (j['genres'] as List?)?.map((e) => '$e').toList() ?? const [],
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'slug': slug,
        'title': title,
        'cover_url': coverUrl,
        'status': status,
        'type': type,
        'is_18_plus': isAdult,
        'views': views,
        'chapter_count': chapterCount,
        'avg_rating': avgRating,
        'latest_chapter': latestChapter,
        'last_chapter_at': lastChapterAt,
        'updated_at': updatedAt,
        'follows_count': followsCount,
        'source': source,
        'source_url': sourceUrl,
        'genres': genres,
      };
}

class Genre {
  final String id;
  final String name;
  final String slug;
  final String partition; // "safe" | "adult"
  final bool isAdult;
  final int count;

  /// Per-source slugs for this genre (v1.5.1): the merged genre list
  /// dedupes by NAME, but each source has its own slug scheme, so one
  /// slug cannot be sent verbatim to every source (Buddy has no
  /// 'anal'; HentaiDB's taxonomy is unverified). Maps source key
  /// ('nhentai-to', 'hentaifox', 'hentaidb', 'buddy', 'katana', ...)
  /// to that source's own slug for this genre. A source ABSENT from
  /// the map has no equivalent slug and must be SKIPPED for this
  /// genre, never sent a slug it does not have. Empty for genres
  /// built outside CatalogService.genres() (detail pages, etc.),
  /// where no per-source information exists.
  final Map<String, String> slugsBySource;

  Genre({
    required this.id,
    required this.name,
    required this.slug,
    required this.partition,
    required this.isAdult,
    this.count = 0,
    this.slugsBySource = const {},
  });

  Genre copyWith({
    String? id,
    String? name,
    String? slug,
    String? partition,
    bool? isAdult,
    int? count,
    Map<String, String>? slugsBySource,
  }) =>
      Genre(
        id: id ?? this.id,
        name: name ?? this.name,
        slug: slug ?? this.slug,
        partition: partition ?? this.partition,
        isAdult: isAdult ?? this.isAdult,
        count: count ?? this.count,
        slugsBySource: slugsBySource ?? this.slugsBySource,
      );

  factory Genre.fromJson(Map<String, dynamic> j) => Genre(
        id: '${j['id'] ?? ''}',
        name: '${j['name'] ?? ''}',
        slug: '${j['slug'] ?? ''}',
        partition: '${j['partition'] ?? 'safe'}',
        isAdult: j['is_adult'] == true,
        count: int.tryParse('${j['count'] ?? 0}') ?? 0,
        slugsBySource: (j['slugs_by_source'] as Map?)
                ?.map((k, v) => MapEntry('$k', '$v')) ??
            const {},
      );
}

class MangaDetail {
  final Manga manga;
  final List<Genre> genres;
  final List<Chapter> chapters; // oldest -> newest as returned by API
  final String author;
  final String synopsis;
  final double? ratingAvg;
  final int ratingCount;
  // "Show everything" fields (v1.3.0): all optional, empty when the
  // source does not publish them — the detail screen hides those rows.
  final List<String> altTitles;
  final List<String> artists;
  final String demographic; // e.g. 'Shounen' (MangaTown)
  final String releaseYear; // e.g. '2022' (Buddy / ManhuaHot)

  MangaDetail({
    required this.manga,
    required this.genres,
    required this.chapters,
    required this.author,
    required this.synopsis,
    this.ratingAvg,
    required this.ratingCount,
    this.altTitles = const [],
    this.artists = const [],
    this.demographic = '',
    this.releaseYear = '',
  });

  factory MangaDetail.fromJson(Map<String, dynamic> j) {
    final m = j['manga'] as Map<String, dynamic>? ?? {};
    final gs = (m['genres'] as List? ?? [])
        .map((e) => Genre.fromJson(e as Map<String, dynamic>))
        .toList();
    final chs = (j['chapters'] as List? ?? [])
        .map((e) => Chapter.fromJson(e as Map<String, dynamic>))
        .toList();
    final r = m['rating'] as Map<String, dynamic>?;
    return MangaDetail(
      manga: Manga.fromJson(m),
      genres: gs,
      chapters: chs,
      author: '${m['author'] ?? ''}',
      synopsis: '${m['synopsis'] ?? ''}',
      ratingAvg: r?['avg'] != null ? double.tryParse('${r!['avg']}') : null,
      ratingCount: int.tryParse('${r?['count'] ?? 0}') ?? 0,
      altTitles: (j['alt_titles'] as List?)
              ?.map((e) => '$e')
              .where((e) => e.isNotEmpty)
              .toList() ??
          (m['alt_titles'] as List?)
              ?.map((e) => '$e')
              .where((e) => e.isNotEmpty)
              .toList() ??
          const [],
      artists: (j['artists'] as List?)
              ?.map((e) => '$e')
              .where((e) => e.isNotEmpty)
              .toList() ??
          (m['artists'] as List?)
              ?.map((e) => '$e')
              .where((e) => e.isNotEmpty)
              .toList() ??
          const [],
      demographic: '${j['demographic'] ?? m['demographic'] ?? ''}',
      releaseYear: '${j['release_year'] ?? m['release_year'] ?? ''}',
    );
  }
}

class Chapter {
  final String id;
  final String mangaId;
  final String number;
  final String title;
  final String? createdAt;

  Chapter({
    required this.id,
    required this.mangaId,
    required this.number,
    required this.title,
    this.createdAt,
  });

  factory Chapter.fromJson(Map<String, dynamic> j) => Chapter(
        id: '${j['id'] ?? ''}',
        mangaId: '${j['manga_id'] ?? ''}',
        number: '${j['chapter_number'] ?? ''}',
        title: '${j['title'] ?? ''}',
        createdAt: j['created_at'] != null ? '${j['created_at']}' : null,
      );
}

class ChapterPages {
  final ChapterMeta chapter;
  final List<ReaderPage> pages;
  final String? prevChapterId;
  final String? nextChapterId;

  ChapterPages({
    required this.chapter,
    required this.pages,
    this.prevChapterId,
    this.nextChapterId,
  });

  factory ChapterPages.fromJson(Map<String, dynamic> j) {
    final c = j['chapter'] as Map<String, dynamic>? ?? {};
    return ChapterPages(
      chapter: ChapterMeta.fromJson(c),
      pages: ((j['pages'] as List? ?? []))
          .map((e) => ReaderPage.fromJson(e as Map<String, dynamic>))
          .toList(),
      prevChapterId:
          j['prev_chapter_id'] != null ? '${j['prev_chapter_id']}' : null,
      nextChapterId:
          j['next_chapter_id'] != null ? '${j['next_chapter_id']}' : null,
    );
  }
}

class ChapterMeta {
  final String id;
  final String mangaId;
  final String mangaSlug;
  final String mangaTitle;
  final String mangaCover;
  final String number;
  final String title;

  ChapterMeta({
    required this.id,
    required this.mangaId,
    required this.mangaSlug,
    required this.mangaTitle,
    required this.mangaCover,
    required this.number,
    required this.title,
  });

  factory ChapterMeta.fromJson(Map<String, dynamic> j) => ChapterMeta(
        id: '${j['id'] ?? ''}',
        mangaId: '${j['manga_id'] ?? ''}',
        mangaSlug: '${j['manga_slug'] ?? ''}',
        mangaTitle: '${j['manga_title'] ?? ''}',
        mangaCover: '${j['manga_cover'] ?? ''}',
        number: '${j['chapter_number'] ?? ''}',
        title: '${j['title'] ?? ''}',
      );
}

class ReaderPage {
  final int pageNumber;
  final String sourceUrl; // remote URL — must go through the image proxy

  ReaderPage({required this.pageNumber, required this.sourceUrl});

  factory ReaderPage.fromJson(Map<String, dynamic> j) => ReaderPage(
        pageNumber: int.tryParse('${j['page_number'] ?? 0}') ?? 0,
        sourceUrl: '${j['source_url'] ?? ''}',
      );
}

/// Reading statuses for the library (v1.4.8, user request: "add more
/// options like reading plan to read complete and dropped").
/// Canonical stored values: 'reading', 'plan', 'complete', 'dropped'.
/// This is the READER's status for a bookmarked title — NOT the
/// publication status (Manga.status: 'Ongoing' / 'Completed').
const List<String> kReadingStatuses = [
  'reading',
  'plan',
  'complete',
  'dropped',
];

/// Normalize any stored / server status value to one of
/// [kReadingStatuses]. Legacy spellings map across ('completed' ->
/// 'complete', 'plan to read' -> 'plan'); anything missing or
/// unrecognised becomes 'reading' — existing entries keep 'reading'
/// as their status, and new bookmarks default to 'reading'.
String normalizeReadingStatus(String? raw) {
  final s = (raw ?? '').trim().toLowerCase();
  switch (s) {
    case 'reading':
    case 'plan':
    case 'complete':
    case 'dropped':
      return s;
    case 'completed':
      return 'complete';
    case 'plan to read':
    case 'plan-to-read':
    case 'to read':
    case 'want to read':
      return 'plan';
    default:
      return 'reading';
  }
}

/// Display label for a canonical reading status.
String readingStatusLabel(String status) {
  switch (normalizeReadingStatus(status)) {
    case 'plan':
      return 'Plan to Read';
    case 'complete':
      return 'Completed';
    case 'dropped':
      return 'Dropped';
    case 'reading':
    default:
      return 'Reading';
  }
}

class LibraryEntry {
  final String id;
  final String status;
  final Manga manga;

  LibraryEntry({required this.id, required this.status, required this.manga});

  /// Round-trip form for the store's persisted server-library cache:
  /// [fromJson] must be able to read exactly what this writes.
  Map<String, dynamic> toJson() => {
        'id': id,
        'status': status,
        'manga': manga.toJson(),
      };

  factory LibraryEntry.fromJson(Map<String, dynamic> j) {
    final m = j['manga'] as Map<String, dynamic>? ?? {};
    return LibraryEntry(
      id: '${j['id'] ?? ''}',
      status: normalizeReadingStatus(j['status'] as String?),
      manga: Manga(
        id: '${m['id'] ?? ''}',
        slug: '${m['slug'] ?? ''}',
        title: '${m['title'] ?? 'Untitled'}',
        coverUrl: '${m['cover_url'] ?? ''}',
        status: '${m['status'] ?? ''}',
        type: '${m['type'] ?? ''}',
        isAdult: adultFlagFromJson(m['is_18_plus'], '${m['id'] ?? ''}'),
        source: '${m['source'] ?? ''}'.isNotEmpty
            ? '${m['source']}'
            : sourceKeyFromMangaId('${m['id'] ?? ''}'),
        sourceUrl: '${m['source_url'] ?? ''}',
        genres: (m['genres'] as List?)?.map((e) => '$e').toList() ?? const [],
      ),
    );
  }
}

class HistoryEntry {
  final String mangaId;
  final String? chapterId;
  final String? updatedAt;
  final String title;
  final String slug;
  final String coverUrl;

  /// Detail-page URL on the source site (reading_history.source_url,
  /// v1.5.2). '' when the server predates the column or the row
  /// predates it — callers fall back to title search / local snapshot.
  final String sourceUrl;

  /// Adult flag from the server (reading_history.is_18_plus, migration
  /// 004). Null when the server predates 004 or the row predates the
  /// flag — callers fall back to the source-key heuristic.
  final bool? isAdult;

  HistoryEntry({
    required this.mangaId,
    this.chapterId,
    this.updatedAt,
    required this.title,
    required this.slug,
    required this.coverUrl,
    this.sourceUrl = '',
    this.isAdult,
  });

  factory HistoryEntry.fromJson(Map<String, dynamic> j) => HistoryEntry(
        mangaId: '${j['manga_id'] ?? ''}',
        chapterId: j['chapter_id'] != null ? '${j['chapter_id']}' : null,
        updatedAt: j['updated_at'] != null ? '${j['updated_at']}' : null,
        title: '${j['title'] ?? j['manga_title'] ?? 'Untitled'}',
        slug: '${j['slug'] ?? j['manga_slug'] ?? ''}',
        coverUrl: '${j['cover_url'] ?? j['manga_cover'] ?? ''}',
        sourceUrl: '${j['source_url'] ?? ''}',
        isAdult: j['is_18_plus'] == null
            ? null
            : j['is_18_plus'] == true || j['is_18_plus'] == 1,
      );

  /// Round-trip form for the store's persisted server-history cache:
  /// [fromJson] must be able to read exactly what this writes.
  Map<String, dynamic> toJson() => {
        'manga_id': mangaId,
        'chapter_id': chapterId,
        'updated_at': updatedAt,
        'title': title,
        'slug': slug,
        'cover_url': coverUrl,
        'source_url': sourceUrl,
        'is_18_plus': isAdult,
      };
}

/// Adult source keys, shared by the store's mode-aware counts and the
/// Library screen's mode filtering — one definition, so the two
/// screens can never disagree about which history row is adult.
bool historySourceKeyIsAdult(String key) =>
    key == 'nhentai-to' ||
    key == 'hentaifox' ||
    key == 'hentaidb' ||
    key == 'buddy';

/// Adult flag of a server history row: the stored flag when present,
/// else the manga-id source key. Null for legacy numeric rows
/// (pre-shutdown, no source prefix and no snapshot): they render as
/// title-less "Untitled" stubs with no cover, so they display no adult
/// content; they are shown in safe mode only.
bool? historyEntryIsAdult(HistoryEntry h) {
  if (h.isAdult != null) return h.isAdult;
  if (!h.mangaId.contains('--')) return null;
  return historySourceKeyIsAdult(h.mangaId.split('--').first);
}

/// Whether a server history row is visible in the given mode.
bool historyEntryVisibleInMode(HistoryEntry h, bool adult) {
  final flag = historyEntryIsAdult(h);
  if (flag == null) return !adult; // legacy stub: safe mode only
  return flag == adult;
}

/// One history entry per series (v1.8.9, user: same series repeated
/// per chapter, count inflated). Legacy server rows are per-chapter
/// (manga_key NULL, so the unique index never collapsed them) and
/// the app's mark-read mirror also caches per chapter. Display and
/// counts use this grouped view: latest chapter read + most recent
/// time per series, ordered by recency. Raw rows stay available
/// for read-state resolution.
List<HistoryEntry> dedupeHistoryBySeries(List<HistoryEntry> rows) {
  final bySeries = <String, HistoryEntry>{};
  for (final h in rows) {
    final key = h.mangaId.isNotEmpty
        ? h.mangaId
        : h.slug.isNotEmpty
            ? 'slug:${h.slug}'
            : 'title:${h.title}';
    final prev = bySeries[key];
    if (prev == null || _historyIsNewer(h, prev)) bySeries[key] = h;
  }
  final out = bySeries.values.toList()
    ..sort((a, b) => _historyTime(b).compareTo(_historyTime(a)));
  return out;
}

DateTime _historyTime(HistoryEntry h) =>
    DateTime.tryParse(h.updatedAt ?? '') ??
    DateTime.fromMillisecondsSinceEpoch(0);

double _chapterNum(String? id) {
  if (id == null) return -1;
  final m =
      RegExp(r'(?:chapter|chap|ch)-?(\d+(?:\.\d+)?)', caseSensitive: false)
          .firstMatch(id);
  return double.tryParse(m?.group(1) ?? '') ?? -1;
}

bool _historyIsNewer(HistoryEntry a, HistoryEntry b) {
  final t = _historyTime(a).compareTo(_historyTime(b));
  if (t != 0) return t > 0;
  // Same timestamp (bulk mark mirror): higher chapter wins.
  final an = _chapterNum(a.chapterId);
  final bn = _chapterNum(b.chapterId);
  return an > bn;
}

/// Community leaderboard entry: a member ranked by activity
/// (comments x2, reviews x3, followers x5, library x1).
class LeaderboardUser {
  final int rank;
  final String id;
  final String username;
  final String avatarUrl;
  final int comments;
  final int reviews;
  final int followers;
  final int score;

  LeaderboardUser({
    required this.rank,
    required this.id,
    required this.username,
    required this.avatarUrl,
    required this.comments,
    required this.reviews,
    required this.followers,
    required this.score,
  });

  factory LeaderboardUser.fromJson(Map<String, dynamic> j) => LeaderboardUser(
        rank: int.tryParse('${j['rank'] ?? 0}') ?? 0,
        id: '${j['id'] ?? ''}',
        username: '${j['username'] ?? 'unknown'}',
        avatarUrl: '${j['avatar_url'] ?? ''}',
        comments: int.tryParse('${j['comments'] ?? 0}') ?? 0,
        reviews: int.tryParse('${j['reviews'] ?? 0}') ?? 0,
        followers: int.tryParse('${j['followers'] ?? 0}') ?? 0,
        score: int.tryParse('${j['score'] ?? 0}') ?? 0,
      );
}

/// Public user profile (v1.4.6): everything GET /api/users/:username
/// returns. Deliberately has NO email/role/private field — the backend
/// never sends one, and any extra keys in the JSON are ignored here, so
/// a private field can never surface through this model. [rank] is 0
/// when the backend could not rank the user; [isFollowing] is whether
/// the requesting user follows this user (false for anonymous loads).
/// Public profile of one member (v1.4.6, Agent A).
///
/// One type only: the profile screen (lib/screens/user_profile.dart)
/// uses this class directly — there is no second PublicProfile.
/// Stats are nullable ON PURPOSE: a stat the backend does not return
/// (e.g. `rank: null` when the user is outside the leaderboard
/// aggregate) is OMITTED by the screen, never shown as a placeholder
/// 0. The server always sends followers/following/comments/reviews/
/// library/score as numbers; rank may be null.
class PublicProfile {
  final String id;
  final String username;
  final String avatarUrl;
  final String bannerUrl;
  final String bio;
  final String createdAt;
  final int? followers;
  final int? following;
  final int? comments;
  final int? reviews;
  final int? library;
  final int? score;
  final int? rank;
  final bool isFollowing;

  const PublicProfile({
    this.id = '',
    required this.username,
    this.avatarUrl = '',
    this.bannerUrl = '',
    this.bio = '',
    this.createdAt = '',
    this.followers,
    this.following,
    this.comments,
    this.reviews,
    this.library,
    this.score,
    this.rank,
    this.isFollowing = false,
  });

  PublicProfile copyWith({
    String? id,
    String? username,
    String? avatarUrl,
    String? bannerUrl,
    String? bio,
    String? createdAt,
    int? followers,
    int? following,
    int? comments,
    int? reviews,
    int? library,
    int? score,
    int? rank,
    bool? isFollowing,
  }) =>
      PublicProfile(
        id: id ?? this.id,
        username: username ?? this.username,
        avatarUrl: avatarUrl ?? this.avatarUrl,
        bannerUrl: bannerUrl ?? this.bannerUrl,
        bio: bio ?? this.bio,
        createdAt: createdAt ?? this.createdAt,
        followers: followers ?? this.followers,
        following: following ?? this.following,
        comments: comments ?? this.comments,
        reviews: reviews ?? this.reviews,
        library: library ?? this.library,
        score: score ?? this.score,
        rank: rank ?? this.rank,
        isFollowing: isFollowing ?? this.isFollowing,
      );

  static int? _asInt(dynamic v) {
    if (v == null) return null;
    if (v is int) return v;
    if (v is double) return v.toInt();
    return int.tryParse('$v');
  }

  factory PublicProfile.fromJson(Map<String, dynamic> j) => PublicProfile(
        id: '${j['id'] ?? ''}',
        username: '${j['username'] ?? 'unknown'}',
        avatarUrl: '${j['avatar_url'] ?? ''}',
        bannerUrl: '${j['banner_url'] ?? ''}',
        bio: '${j['bio'] ?? ''}',
        createdAt: j['created_at'] != null ? '${j['created_at']}' : '',
        followers: _asInt(j['followers']),
        following: _asInt(j['following']),
        comments: _asInt(j['comments']),
        reviews: _asInt(j['reviews']),
        library: _asInt(j['library']),
        score: _asInt(j['score']),
        rank: _asInt(j['rank']),
        isFollowing: j['is_following'] == true,
      );
}

/// Adult flag from a server row (v1.8.2): accept true/1/'1'; when
/// the flag is absent, derive from the manga id's source key so an
/// adult title with a missing flag never classifies as safe.
bool adultFlagFromJson(Object? value, String mangaId) {
  if (value == true || value == 1 || value == '1') return true;
  if (value == false || value == 0 || value == '0') return false;
  return historySourceKeyIsAdult(sourceKeyFromMangaId(mangaId));
}
