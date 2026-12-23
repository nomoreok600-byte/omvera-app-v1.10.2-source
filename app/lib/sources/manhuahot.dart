// ManhuaHot source (safe, WordPress/MADARA).
//
// Port of backend/lib/master/extractors.js (extractManhuaHotDetail,
// extractManhuaHotChapterPages, manhuahotStatusFrom). Live-verified
// 2026-11-08: home, detail and ?s= search return 200.
// Chapter pages are ONLY <img class="wp-manga-chapter-img"> — every
// other <img> on a chapter page is a sidebar cover or UI art.
// NOTE (live probe 2026-11-08): the NEWEST chapter of a title can be
// behind a math-captcha lock ("Chapter Locked — Password is ?") and
// returns 403 with a lock page; older chapters (e.g. chap-1) load
// normally. pages() throws a clear StateError on a lock page.
import 'common.dart';
import 'manga_source.dart';
import 'source_worker.dart';
import '../html.dart';
import '../models.dart';

/// Chapter number from a chapter URL.
///
/// ManhuaHot serves .5 chapters under DASH slugs (`.../chap-71-5`)
/// while the plain `chap-(\d+)` read "71" for chapter 71.5 — and the
/// detail chapter regex required `/chap-\d+/`, so .5 chapters were
/// missing from the chapter list entirely (live 2026-12-03: "10
/// Years Where I Loved You The Most" lists chap-1-5 and chap-71-5;
/// the old code found 71 chapters, the page holds 73). Dot slugs
/// (`.../chap-110.1`, if any) pass through unchanged. Pure —
/// unit-tested.
String manhuahotChapterNumber(String chapterUrl) {
  final dash = RegExp(r'chap-(\d+)-(\d+)(?:[/?#]|$)', caseSensitive: false)
      .firstMatch(chapterUrl);
  if (dash != null) return '${dash.group(1)}.${dash.group(2)}';
  return RegExp(r'chap-([\d.]+)', caseSensitive: false)
          .firstMatch(chapterUrl)
          ?.group(1) ??
      '';
}

class ManhuahotSource extends HttpMangaSource {
  @override
  String get key => 'manhuahot';

  @override
  String get origin => 'https://manhuahot.com';

  @override
  bool get isAdult => false;

  @override
  String get defaultType => 'Manhua';

  @override
  int get id => mangaSourceId(name, lang, versionId);

  @override
  String get name => 'ManhuaHot';

  @override
  String get lang => 'en';

  @override
  int get versionId => 1;

  /// Worker client (injectable for tests: point `base` at a fake
  /// host served by MockClient).
  final SourceWorkerClient _worker;

  ManhuahotSource({SourceWorkerClient? worker})
      : _worker = worker ??
            const SourceWorkerClient(
              source: 'manhuahot',
              origin: 'https://manhuahot.com',
            );

  /// Genres from the last genreList() call (see getFilterList).
  List<Genre> _cachedGenres = const [];

  static final _detailPath = RegExp(r'^/manga/[A-Za-z0-9-]+/$');

  @override
  Future<List<ListItem>> latest({int page = 1}) async {
    // Worker first; any failure falls back to the on-phone scrape.
    final viaWorker = await _worker.fetchLatest(page: page);
    if (viaWorker != null) return viaWorker;
    return _latestScraped(page: page);
  }

  Future<List<ListItem>> _latestScraped({int page = 1}) async {
    // Real latest feed (v1.6.0-test): the MADARA archive ordered by
    // Latest — live-verified 2026-12-01 ("/manga/?m_orderby=latest"
    // shows "Manga Archive / All Mangas / 384 results / Order by:
    // Latest", list items carry the newest chapters with dates).
    // Paged as /manga/page/N/?m_orderby=latest, the same pattern
    // completed() already uses. The old code used the homepage, a
    // curated mix — so Home "Latest" showed popular series.
    // Pre-existing defect, not a v1.6.0 regression.
    final url = page > 1
        ? '$origin/manga/page/$page/?m_orderby=latest'
        : '$origin/manga/?m_orderby=latest';
    final html = await fetchText(url, referer: '$origin/');
    return parseListItems(html, origin, _detailPath);
  }

  @override
  Future<List<ListItem>> popular() async {
    // Worker first; any failure falls back to the on-phone scrape.
    final viaWorker = await _worker.fetchPopular();
    if (viaWorker != null) return viaWorker;
    return _popularScraped();
  }

  Future<List<ListItem>> _popularScraped() async {
    // Real popular feed (v1.6.0-test): the same archive ordered by
    // Most Views — live-verified 2026-12-01 (a different order from
    // latest: "Deliverance of the Counterattack", "I Have To Be A
    // Great Villain"…). Was `=> latest()` — Popular and Latest were
    // the IDENTICAL list by code.
    final html = await fetchText(
      '$origin/manga/?m_orderby=views',
      referer: '$origin/',
    );
    return parseListItems(html, origin, _detailPath);
  }

  @override
  Future<List<ListItem>> completed({int page = 1}) async {
    // MADARA archive filtered to completed titles (?status=completed,
    // paged as /manga/page/N/?status=completed). Live-verified
    // 2026-11-08. The homepage cards carry no status, so the default
    // filter would find nothing here.
    final url = page > 1
        ? '$origin/manga/page/$page/?status=completed'
        : '$origin/manga/?status=completed';
    final html = await fetchText(url, referer: '$origin/');
    return markCompleted(parseListItems(html, origin, _detailPath));
  }

  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async {
    // Worker first; any failure falls back to the on-phone scrape.
    final viaWorker = await _worker.fetchSearch(q, page: page);
    if (viaWorker != null) return viaWorker;
    return _searchScraped(q, page: page);
  }

  Future<List<ListItem>> _searchScraped(String q, {int page = 1}) async {
    final enc = Uri.encodeQueryComponent(q);
    final url = page > 1
        ? '$origin/page/$page/?s=$enc&post_type=wp-manga'
        : '$origin/?s=$enc&post_type=wp-manga';
    final html = await fetchText(url, referer: '$origin/');
    return parseListItems(html, origin, _detailPath);
  }

  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async {
    final slug = genre.trim().toLowerCase();
    final url = page > 1
        ? '$origin/manga-genre/$slug/page/$page/'
        : '$origin/manga-genre/$slug/';
    final html = await fetchText(url, referer: '$origin/');
    return parseListItems(html, origin, _detailPath);
  }

  @override
  Future<List<Genre>> genreList() async {
    final html = await fetchText(origin, referer: '$origin/');
    final out = <Genre>[];
    final seen = <String>{};
    for (final m in RegExp(
      r'''<a[^>]+href=["']https?://manhuahot\.com/manga-genre/([^/"']+)/?["'][^>]*>([\s\S]*?)</a>''',
      caseSensitive: false,
    ).allMatches(html)) {
      final slug = m.group(1)!.trim().toLowerCase();
      final name = normalizeGenreName(stripTags(m.group(2)!));
      if (name.isEmpty || slug.isEmpty || seen.contains(slug)) continue;
      seen.add(slug);
      out.add(
        Genre(
          id: 'manhuahot--$slug',
          name: name,
          slug: slug,
          partition: 'safe',
          isAdult: false,
        ),
      );
    }
    _cachedGenres = out;
    return out;
  }

  /// Filters ManhuaHot supports: a genre picker built from the last
  /// genreList() call (same shape as Katana's). 'All' until the index
  /// has been fetched once. The app's filter sheet is still the
  /// hardcoded one, so today this is only read by getSearchManga and
  /// tests.
  @override
  List<SourceFilter> getFilterList() => [
        FilterSelect<String>(
          'Genre',
          ['All', ..._cachedGenres.map((g) => g.name)],
        ),
      ];

  @override
  Future<MangaDetail> detail(String detailUrl) async {
    final url = detailUrl.endsWith('/') ? detailUrl : '$detailUrl/';
    final html = await fetchText(url, referer: '$origin/');
    final genres = genresFromText(html);
    final prefix = '${url.replaceAll(RegExp(r'/$'), '')}/';
    final chapters = <Chapter>[];
    final seen = <String>{};
    // Anchor-based iteration (not anchorLinks): the release date sits
    // in the text right after each link — "Chap 156 - END April 6,
    // 2026" (verified live 2026-11-08). The href pattern allows the
    // optional `-N` half-chapter segment (`/chap-71-5/` is chapter
    // 71.5 — see [manhuahotChapterNumber]).
    final chapterRe = RegExp(
      r'''<a[^>]+href=["']([^"']*/chap-\d+(?:-\d+)?/[^"']*)["'][^>]*>([\s\S]*?)</a>''',
      caseSensitive: false,
    );
    for (final m in chapterRe.allMatches(html)) {
      final num = manhuahotChapterNumber(m.group(1)!);
      final chapterUrl = resolveUrl(url, m.group(1)!);
      if (!chapterUrl.startsWith(prefix)) continue;
      final number = normalizeChapterNumber(num);
      if (number.isEmpty || seen.contains(number)) continue;
      seen.add(number);
      final linkText = stripTags(m.group(2)!);
      final afterEnd = m.end + 120 > html.length ? html.length : m.end + 120;
      final afterText = stripTags(html.substring(m.end, afterEnd));
      chapters.add(
        Chapter(
          id: chapterUrl,
          mangaId: '',
          number: number,
          title: cleanChapterTitle(linkText, number),
          createdAt: extractChapterDate(linkText, afterText),
        ),
      );
    }
    chapters.sort((a, b) => compareChapterNumbers(a.number, b.number));
    // Verified live 2026-11-08 on the summary block: "Average 4.5 / 5
    // out of 628 Rank 14th, it has 276.2K monthly views", "Alternative
    // Fool in Love", "Author(s) Shui Qian Cheng", "1.5K Users
    // bookmarked This". No separate Artist field on this title.
    final title = titleFrom(html);
    final rating = extractRating(html);
    final updatedAt = extractUpdatedAt(html, chapters);
    final manga = makeManga(
      source: key,
      sourceUrl: url,
      title: title,
      coverUrl: coverFrom(html),
      status: cleanStatus(_status(html)),
      type: defaultType,
      genres: genres,
      latestChapter: chapters.isEmpty ? null : chapters.last.number,
      chapterCount: chapters.length,
      updatedAt: updatedAt,
      lastChapterAt: updatedAt,
      views: extractViews(html) ?? 0,
      avgRating: rating.avg,
      followsCount: extractFollows(html),
    );
    return MangaDetail(
      manga: manga,
      genres: genres
          .map(
            (g) => Genre(
              id: 'manhuahot--${genreSlug(g)}',
              name: g,
              slug: genreSlug(g),
              partition: 'safe',
              isAdult: false,
            ),
          )
          .toList(),
      chapters: chapters,
      author: labelledText(html, 'Author'),
      synopsis: descriptionFrom(html),
      ratingAvg: rating.avg,
      ratingCount: rating.count,
      altTitles: altTitlesFrom(html, mainTitle: title),
      artists: artistsFrom(html),
      releaseYear: releaseYearFrom(html),
    );
  }

  /// Status from the post-status heading/content pair first, then any
  /// info/status/summary block carrying a KNOWN status word, then the
  /// generic labelled text.
  String _status(String html) {
    final pair = RegExp(
      r'''class="[^"]*\bpost-status\b[^"]*"[\s\S]{0,800}?\bsummary-content\b[^>]*>([^<]{1,60})<''',
      caseSensitive: false,
    ).firstMatch(html);
    if (pair != null) {
      final v = decodeEntities(pair.group(1)!).trim();
      if (v.isNotEmpty &&
          !RegExp(r'[{}"=<>\[\]]').hasMatch(v) &&
          !v.startsWith('-')) {
        return v;
      }
    }
    final re = RegExp(
      r'''<([a-z0-9]+)[^>]*class="[^"]*\b(?:post-info|info|status|summary|detail)s?\b[^"]*"[^>]*>([\s\S]{0,4000}?)</\1>''',
      caseSensitive: false,
    );
    for (final m in re.allMatches(html)) {
      final txt = m
          .group(2)!
          .replaceAll(
              RegExp(r'<script\b[^>]*>[\s\S]*?</script>', caseSensitive: false),
              ' ')
          .replaceAll(
              RegExp(r'<style\b[^>]*>[\s\S]*?</style>', caseSensitive: false),
              ' ')
          .replaceAll(RegExp(r'<[^>]+>'), ' ')
          .replaceAll(RegExp(r'\s+'), ' ');
      final sm = RegExp(
        r'\bStatus\s*:?\s*(Ongoing|On[\s-]?going|Completed|Complete|Hiatus|Dropped|On[\s-]?hold|Paused|Cancelled|Canceled)\b',
        caseSensitive: false,
      ).firstMatch(txt);
      if (sm != null) {
        return sm.group(1)!.replaceAll(RegExp(r'\s+'), ' ').trim();
      }
    }
    return labelledText(html, 'Status');
  }

  @override
  Future<List<String>> chapterPages(
    String chapterUrl,
    String mangaUrl,
  ) async {
    final html = await fetchText(chapterUrl, referer: '$origin/');
    if (html.contains('Chapter Locked') || html.contains('mhcl-lock-box')) {
      throw StateError(
        'This chapter is locked on ManhuaHot (captcha). Try an older chapter.',
      );
    }
    final out = <String>[];
    final seen = <String>{};
    for (final tag
        in RegExp(r'<img[^>]*>', caseSensitive: false).allMatches(html)) {
      if (!RegExp(r'wp-manga-chapter-img', caseSensitive: false)
          .hasMatch(tag.group(0)!)) {
        continue;
      }
      final src = RegExp(r'''data-src=["']([^"']+)["']''', caseSensitive: false)
              .firstMatch(tag.group(0)!)
              ?.group(1) ??
          RegExp(r'''src=["']([^"']+)["']''', caseSensitive: false)
              .firstMatch(tag.group(0)!)
              ?.group(1);
      if (src == null) continue;
      final url = resolveUrl(chapterUrl, src.trim());
      if (url.isEmpty || seen.contains(url)) continue;
      seen.add(url);
      out.add(url);
    }
    return out;
  }
}
