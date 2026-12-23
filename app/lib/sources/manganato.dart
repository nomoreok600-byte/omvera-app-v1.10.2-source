// MangaNato source (safe).
//
// Port of backend/lib/master/extractors.js (extractManganatoDetail,
// extractManganatoChapterPages, manganatoChaptersApiInfo,
// parseManganatoChaptersApi). Live-verified 2026-11-08:
// - Detail HTML carries NO own chapter list (empty
//   <div id="chapter-list-container">); the real list comes from
//   https://www.manganato.gg/api/manga/__SLUG__/chapters (JSON, paginate
//   with ?limit=&offset=, cap 5000).
// - Chapter pages live in <div class="container-chapter-reader"> as
//   plain src <img> on img-r1/img-r2.2xstorage.com, path
//   /<slug>/<chapterNum>/<n>.webp. Covers on img-r2 with Referer
//   https://www.manganato.gg/.
// - /search/story/<q> is Cloudflare-challenged from datacenter IPs
//   (403 "Just a moment") — implemented anyway; it may work from a
//   phone (Cronet) where curl fails.
import 'dart:convert';
import 'package:flutter/foundation.dart';

import 'common.dart';
import 'manga_source.dart';
import 'source_worker.dart';
import '../html.dart';
import '../models.dart';

/// Chapter number from a chapter URL.
///
/// Manganato serves .5 chapters under DASH slugs (`.../chapter-30-5`)
/// while the chapter images use the DOT form (`.../30.5/...`): the old
/// `chapter-([\d.]+)` read "30" for chapter 30.5, so the fallback's
/// `/<slug>/<num>/` scoping missed every .5 chapter — and
/// [_ownSlugChapters] mislabelled 30.5 as "30", colliding with real
/// chapter 30 in its dedup. Dot slugs (`.../chapter-110.1`) are
/// passed through unchanged. Pure — unit-tested.
String manganatoChapterNumber(String chapterUrl) {
  final dash = RegExp(r'chapter-(\d+)-(\d+)(?:[/?#]|$)', caseSensitive: false)
      .firstMatch(chapterUrl);
  if (dash != null) return '${dash.group(1)}.${dash.group(2)}';
  return RegExp(r'chapter-([\d.]+)', caseSensitive: false)
          .firstMatch(chapterUrl)
          ?.group(1) ??
      '';
}

/// An [http(s)] URL that actually points at an image file. Chapter
/// pages carry a junk `<img id="comment-avatar-#" src="#">` (comment
/// plugin placeholder): pageImages() returns the raw "#", which
/// resolves to the chapter page URL itself — an http(s) URL with no
/// image extension. Without this guard the unscoped fallback returned
/// it as a "page" (live: kekkai ch 1, ch 30.5 and shut-in ch 1 pages
/// all carry it), and the reader then tried to load the chapter HTML
/// as an image. Pure — unit-tested.
bool _isManganatoImageUrl(String u) {
  final path = u.split('?').first.split('#').first.toLowerCase();
  if (!path.startsWith('http://') && !path.startsWith('https://')) {
    return false;
  }
  return RegExp(r'\.(webp|jpe?g|png|gif|avif|bmp)$').hasMatch(path);
}

/// Fallback page list when the reader container yields no images
/// (pure — unit-tested, no network).
///
/// 1. Prefer images whose path carries `/<slug>/<chapterNum>/` — the
///    chapter's own images, whatever host they are on.
/// 2. Otherwise return every non-thumbnail image. Manganato chapter
///    images now live on several hosts (img-r1/r2, imgs-2 and
///    storage.waitst.com — waitst URLs use `/zin/<slug>/chapter-N/`
///    paths, so the slug-path filter above is empty for them), and
///    the old branch restricted this fallback to `2xstorage`, which
///    dropped a waitst chapter's images entirely: zero pages.
///    Thumbnails (`/thumb/`) are always excluded.
/// 3. With no chapter URL to scope by, same as (2).
///
/// Every branch drops non-image URLs (see [_isManganatoImageUrl]):
/// the comment-avatar "#" placeholder must never become a page.
List<String> manganatoFallbackPages(
  List<String> all, {
  String? slug,
  String? chapterNumber,
}) {
  bool isThumb(String u) =>
      RegExp(r'/thumb/', caseSensitive: false).hasMatch(u);
  if (slug != null && chapterNumber != null) {
    final scoped = all
        .where((u) =>
            _isManganatoImageUrl(u) && u.contains('/$slug/$chapterNumber/'))
        .toList();
    if (scoped.isNotEmpty) return scoped;
  }
  return all.where((u) => _isManganatoImageUrl(u) && !isThumb(u)).toList();
}

class ManganatoSource extends HttpMangaSource {
  @override
  String get key => 'manganato';

  @override
  String get origin => 'https://www.manganato.gg';

  @override
  bool get isAdult => false;

  @override
  String get defaultType => 'Manga';

  @override
  int get id => mangaSourceId(name, lang, versionId);

  @override
  String get name => 'Manganato';

  @override
  String get lang => 'en';

  @override
  int get versionId => 1;

  /// Worker client (injectable for tests: point `base` at a fake
  /// host served by MockClient).
  final SourceWorkerClient _worker;

  ManganatoSource({SourceWorkerClient? worker})
      : _worker = worker ??
            const SourceWorkerClient(
              source: 'manganato',
              origin: 'https://www.manganato.gg',
            );

  /// Genres from the last genreList() call (see getFilterList).
  List<Genre> _cachedGenres = const [];

  static final _detailPath = RegExp(r'^/manga/[A-Za-z0-9-]+$');

  @override
  Future<List<ListItem>> latest({int page = 1}) async {
    // Worker first; any failure falls back to the on-phone scrape.
    final viaWorker = await _worker.fetchLatest(page: page);
    if (viaWorker != null) return viaWorker;
    return _latestScraped(page: page);
  }

  Future<List<ListItem>> _latestScraped({int page = 1}) async {
    final url = '$origin/genre/all?type=latest&state=all&page=$page';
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
    final html =
        await fetchText('$origin/manga-list/hot-manga', referer: '$origin/');
    final items = parseListItems(html, origin, _detailPath);
    if (items.isNotEmpty) return items;
    return latest();
  }

  @override
  Future<List<ListItem>> completed({int page = 1}) async {
    // Dedicated completed listing (state=completed); the generic
    // listing cards carry no status, so the default filter would
    // find nothing here. Live-verified 2026-11-08.
    final url = '$origin/genre/all?type=latest&state=completed&page=$page';
    final html = await fetchText(url, referer: '$origin/');
    return markCompleted(parseListItems(html, origin, _detailPath));
  }

  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async {
    // Worker first (note: Manganato /search/story/ is
    // Cloudflare-challenged from datacenter IPs, so the Worker
    // usually answers fetch_ok:false here and the scrape below
    // runs — which may work from a phone over Cronet). Any Worker
    // failure falls back to the on-phone scrape.
    final viaWorker = await _worker.fetchSearch(q, page: page);
    if (viaWorker != null) return viaWorker;
    return _searchScraped(q, page: page);
  }

  Future<List<ListItem>> _searchScraped(String q, {int page = 1}) async {
    final enc = Uri.encodeComponent(q);
    final url = '$origin/search/story/$enc';
    final html = await fetchText(url, referer: '$origin/');
    return parseListItems(html, origin, _detailPath);
  }

  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async {
    final slug = genre.trim().toLowerCase();
    final url = '$origin/genre/$slug?type=latest&state=all&page=$page';
    final html = await fetchText(url, referer: '$origin/');
    return parseListItems(html, origin, _detailPath);
  }

  @override
  Future<List<Genre>> genreList() async {
    final html = await fetchText(origin, referer: '$origin/');
    final out = <Genre>[];
    final seen = <String>{};
    for (final m in RegExp(
      r'''<a[^>]+href=["']https?://(?:www\.)?manganato\.gg/genre/([^"'\?]+)["'][^>]*>([\s\S]*?)</a>''',
      caseSensitive: false,
    ).allMatches(html)) {
      final slug = m.group(1)!.trim().toLowerCase();
      if (slug == 'all') continue;
      final name = normalizeGenreName(stripTags(m.group(2)!));
      if (name.isEmpty || slug.isEmpty || seen.contains(slug)) continue;
      seen.add(slug);
      out.add(
        Genre(
          id: 'manganato--$slug',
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

  /// Filters Manganato supports: a genre picker built from the last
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
    final url = detailUrl.replaceAll(RegExp(r'/$'), '');
    final html = await fetchText(url, referer: '$origin/');
    final genres = genresFromText(html);
    var chapters = _ownSlugChapters(html, url);
    // Real chapter list comes from the JSON API; the HTML fallback above
    // only ever holds the "Start reading" button.
    try {
      final apiChapters = await _apiChapters(html, url);
      if (apiChapters.isNotEmpty) chapters = apiChapters;
    } catch (_) {
      // API unreachable: own-slug fallback links stand.
    }
    // Verified live 2026-11-08 on the detail page: JSON-LD
    // `"ratingValue": "4.60", "ratingCount": "55"`; info block
    // "Last updated: Nov-08-2026 11:20:46 AM" and "View: 302,103".
    // No Alternative / Artist field exists on MangaNato.
    final title = titleFrom(html);
    final rating = extractRating(html);
    final updatedAt = extractUpdatedAt(html, chapters);
    final manga = makeManga(
      source: key,
      sourceUrl: url,
      title: title,
      coverUrl: coverFrom(html),
      status: cleanStatus(labelledText(html, 'Status')),
      type: defaultType,
      genres: genres,
      latestChapter: chapters.isEmpty ? null : chapters.last.number,
      chapterCount: chapters.length,
      updatedAt: updatedAt,
      lastChapterAt: updatedAt,
      views: extractViews(html) ?? 0,
      avgRating: rating.avg,
    );
    return MangaDetail(
      manga: manga,
      genres: genres
          .map(
            (g) => Genre(
              id: 'manganato--${genreSlug(g)}',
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
    );
  }

  /// Own-slug chapter links only — every other /chapter-/ link on the
  /// page is the sidebar's other titles.
  List<Chapter> _ownSlugChapters(String html, String detailUrl) {
    String ownSlug = '';
    try {
      ownSlug = Uri.parse(detailUrl)
          .path
          .split('/')
          .where((p) => p.isNotEmpty)
          .toList()[1];
    } catch (e) { debugPrint('ignored error: $e'); }
    final chapters = <Chapter>[];
    final seen = <String>{};
    for (final l
        in anchorLinks(html, RegExp(r'chapter-', caseSensitive: false))) {
      String url;
      if (l.url.startsWith('/manga/')) {
        url = resolveUrl(origin, l.url);
      } else if (RegExp(r'^/chapter-', caseSensitive: false).hasMatch(l.url)) {
        url = '$detailUrl${l.url}';
      } else {
        url = resolveUrl(detailUrl, l.url);
      }
      final num = manganatoChapterNumber(l.url);
      final number = normalizeChapterNumber(num);
      if (ownSlug.isEmpty ||
          !url.startsWith('$origin/manga/$ownSlug/') ||
          number.isEmpty ||
          seen.contains(number)) {
        continue;
      }
      seen.add(number);
      chapters.add(
        Chapter(
          id: url,
          mangaId: '',
          number: number,
          title: cleanChapterTitle(l.text, number),
        ),
      );
    }
    chapters.sort((a, b) => compareChapterNumbers(a.number, b.number));
    return chapters;
  }

  /// Fetch the full chapter list from the JSON chapters API.
  Future<List<Chapter>> _apiChapters(String html, String detailUrl) async {
    final m = RegExp(
                r'''data-api-url="([^"]+)"[^>]*data-chapter-url-template="([^"]+)"''',
                caseSensitive: false)
            .firstMatch(html) ??
        RegExp(r'''data-chapter-url-template="([^"]+)"[^>]*data-api-url="([^"]+)"''',
                caseSensitive: false)
            .firstMatch(html);
    if (m == null) return [];
    final slug = slugFromDetailUrl(key, detailUrl);
    if (slug.isEmpty) return [];
    final apiUrl =
        (m.group(1)!.contains('__SLUG__') ? m.group(1)! : m.group(2)!)
            .replaceAll('__SLUG__', slug);
    final template =
        m.group(1)!.contains('__SLUG__') ? m.group(2)! : m.group(1)!;
    if (!apiUrl.startsWith('http')) return [];
    final out = <Chapter>[];
    var offset = 0;
    var hasMore = true;
    while (hasMore && out.length < 5000) {
      final sep = apiUrl.contains('?') ? '&' : '?';
      final body = await fetchText('$apiUrl${sep}limit=1000&offset=$offset',
          referer: '$origin/');
      final data = jsonDecode(body) as Map<String, dynamic>;
      final list =
          (data['data'] as Map<String, dynamic>?)?['chapters'] as List? ?? [];
      if (list.isEmpty) break;
      for (final c in list) {
        final cm = c as Map<String, dynamic>;
        if (cm['chapter_slug'] == null || cm['chapter_num'] == null) continue;
        final url = template
            .replaceAll('__MANGA__', slug)
            .replaceAll('__CHAPTER__', '${cm['chapter_slug']}');
        final number = normalizeChapterNumber('${cm['chapter_num']}');
        out.add(
          Chapter(
            id: url,
            mangaId: '',
            number: number,
            title: cleanChapterTitle('${cm['chapter_name'] ?? ''}', number),
            // API field verified live 2026-11-08:
            // "updated_at": "2026-11-08T11:20:46.000000Z".
            createdAt: cm['updated_at'] != null
                ? parseHumanDateToIso('${cm['updated_at']}')
                : null,
          ),
        );
      }
      offset += list.length;
      final pg = (data['data'] as Map<String, dynamic>?)?['pagination']
          as Map<String, dynamic>?;
      hasMore = pg != null && pg['has_more'] == true;
      if (hasMore) await politeDelay(300);
    }
    out.sort((a, b) => compareChapterNumbers(a.number, b.number));
    return out;
  }

  @override
  Future<List<String>> chapterPages(
    String chapterUrl,
    String mangaUrl,
  ) async {
    final html = await fetchText(chapterUrl, referer: '$origin/');
    // Slug for the fallback scoping; the chapter NUMBER comes from
    // [manganatoChapterNumber] — the URL slug for .5 chapters is
    // dashed (`chapter-30-5`) while image paths use the dot form
    // (`/30.5/`), so the old `chapter-([\d.]+)` read "30" and the
    // scoped fallback missed every .5 chapter.
    final slugMatch = RegExp(
      r'/manga/([^/]+)/chapter-',
      caseSensitive: false,
    ).firstMatch(chapterUrl);
    final chapterNumber = manganatoChapterNumber(chapterUrl);
    // Scope to the reader container first: the rest of the page is
    // sidebar covers and UI images.
    final container = RegExp(
      r'<div class="container-chapter-reader">([\s\S]*?)</div>\s*<div',
      caseSensitive: false,
    ).firstMatch(html);
    // When the container regex misses, do NOT scan the whole page:
    // the rest of the page is sidebar covers and UI images, and
    // returning them as "pages" inflated a chapter to 101 (fixture)
    // / 115 (reported) pages. Route straight to the scoped fallback.
    if (container == null) {
      final all =
          pageImages(html).map((u) => resolveUrl(chapterUrl, u)).toList();
      return manganatoFallbackPages(
        all,
        slug: slugMatch?.group(1),
        chapterNumber: chapterNumber.isEmpty ? null : chapterNumber,
      );
    }
    final scope = container.group(1)!;
    final own = <String>[];
    final seen = <String>{};
    for (final im
        in RegExp(r'''<img[^>]+?src=["']([^"']+)["']''', caseSensitive: false)
            .allMatches(scope)) {
      final url = resolveUrl(chapterUrl, im.group(1)!);
      if (url.isEmpty || seen.contains(url)) continue;
      seen.add(url);
      own.add(url);
    }
    if (slugMatch != null && own.isNotEmpty) return own;
    final all = pageImages(html).map((u) => resolveUrl(chapterUrl, u)).toList();
    return manganatoFallbackPages(
      all,
      slug: slugMatch?.group(1),
      chapterNumber: chapterNumber.isEmpty ? null : chapterNumber,
    );
  }
}
