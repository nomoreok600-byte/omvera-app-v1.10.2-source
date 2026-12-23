// ManhwaBuddy source (ADULT — owner correction 2026-11-08: Buddy is
// an adult source, not a safe one).
//
// Port of backend/lib/source.js (extractMangaMeta, extractChapterLinks,
// extractListingLinks, extractBuddyPageImages). Live-verified 2026-11-08:
// home, detail and /search/?s= all return 200. Page images come ONLY
// from img*.manhwabuddy.com hosts when present — covers/logos/related
// images on the main domain are junk and must be excluded. Adult-gate
// cookies are sent so 18+ pages return real content.
import 'common.dart';
import 'manga_source.dart';
import 'source_worker.dart';
import '../html.dart';
import '../models.dart';

class BuddySource extends HttpMangaSource {
  @override
  String get key => 'buddy';

  @override
  String get origin => 'https://manhwabuddy.com';

  @override
  bool get isAdult => true;

  @override
  String get defaultType => 'Manhwa';

  @override
  int get id => mangaSourceId(name, lang, versionId);

  @override
  String get name => 'ManhwaBuddy';

  @override
  String get lang => 'en';

  @override
  int get versionId => 1;

  /// Worker client (injectable for tests: point `base` at a fake
  /// host served by MockClient).
  final SourceWorkerClient _worker;

  BuddySource({SourceWorkerClient? worker})
      : _worker = worker ??
            const SourceWorkerClient(
              source: 'buddy',
              origin: 'https://manhwabuddy.com',
            );

  /// Genres from the last genreList() call (see getFilterList).
  List<Genre> _cachedGenres = const [];

  static final _detailPath =
      RegExp(r'^/(manga|manhwa|manhua|comic)/[a-zA-Z0-9._-]+/?$');

  Future<String> _get(String url) =>
      fetchText(url, referer: '$origin/', cookie: adultCookies);

  /// Index of the "Latest Update" section heading in the homepage
  /// HTML (v1.6.0-test): the homepage carries TWO lists — "Popular
  /// Manhwa" first (20 titles, no dates), then "Latest Update"
  /// (newest chapters with dates). The old latest() parsed the whole
  /// page top-down, so it returned the Popular 20 FIRST — that was
  /// the "Latest shows popular" defect. There is no distinct
  /// latest-feed URL on this site (the /manga/ archive 404s), so the
  /// fix is section-scoped parsing of the homepage. Returns -1 when
  /// the heading is not found; callers fall back to the whole page
  /// rather than a dead screen.
  int _latestUpdateIndex(String html) {
    final heading = RegExp(
      r'<h[1-6][^>]*>\s*Latest Update\s*</h[1-6]>',
      caseSensitive: false,
    ).firstMatch(html);
    if (heading != null) return heading.start;
    return html.toLowerCase().indexOf('latest update');
  }

  @override
  Future<List<ListItem>> latest({int page = 1}) async {
    // Worker first; any failure falls back to the on-phone scrape.
    final viaWorker = await _worker.fetchLatest(page: page);
    if (viaWorker != null) return viaWorker;
    return _latestScraped(page: page);
  }

  Future<List<ListItem>> _latestScraped({int page = 1}) async {
    final url = page > 1 ? '$origin/page/$page/' : origin;
    final html = await _get(url);
    // Parse ONLY the "Latest Update" section. Paged /page/N/ pages
    // carry the same two sections (the Popular 20 repeat on every
    // page); the Latest Update list continues with new titles.
    final idx = _latestUpdateIndex(html);
    return _listing(idx >= 0 ? html.substring(idx) : html);
  }

  @override
  Future<List<ListItem>> popular() async {
    // Worker first; any failure falls back to the on-phone scrape.
    final viaWorker = await _worker.fetchPopular();
    if (viaWorker != null) return viaWorker;
    return _popularScraped();
  }

  Future<List<ListItem>> _popularScraped() async {
    // Parse ONLY the "Popular Manhwa" section (everything before the
    // "Latest Update" heading). Was `=> latest()` — Popular and
    // Latest were the IDENTICAL list by code.
    final html = await _get(origin);
    final idx = _latestUpdateIndex(html);
    if (idx > 0) return _listing(html.substring(0, idx));
    // Fallback when the heading is gone (site redesign): the Popular
    // 20 lead the page, so the first 20 items are the popular list.
    final items = _listing(html);
    return items.length > 20 ? items.sublist(0, 20) : items;
  }

  @override
  Future<List<ListItem>> completed({int page = 1}) async {
    // No dedicated completed listing: filter the latest listing by
    // the card status carried on ListItem.
    final items = await latest(page: page);
    return items.where((it) => it.status.toLowerCase() == 'completed').toList();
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
        ? '$origin/search/page/$page/?s=$enc'
        : '$origin/search/?s=$enc';
    final html = await _get(url);
    return _listing(html);
  }

  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async {
    final slug = genre.trim().toLowerCase();
    final url =
        page > 1 ? '$origin/genre/$slug/page/$page/' : '$origin/genre/$slug/';
    final html = await _get(url);
    return _listing(html);
  }

  @override
  Future<List<Genre>> genreList() async {
    final html = await _get(origin);
    final out = <Genre>[];
    final seen = <String>{};
    for (final m in RegExp(
      r'''<a[^>]+href=["'](?:https?://manhwabuddy\.com)?/genre/([^/"']+)/?["'][^>]*>([\s\S]*?)</a>''',
      caseSensitive: false,
    ).allMatches(html)) {
      final slug = m.group(1)!.trim().toLowerCase();
      final name = normalizeGenreName(stripTags(m.group(2)!));
      if (name.isEmpty || slug.isEmpty || seen.contains(slug)) continue;
      seen.add(slug);
      out.add(
        Genre(
          id: 'buddy--$slug',
          name: name,
          slug: slug,
          partition: 'adult',
          isAdult: true,
        ),
      );
    }
    _cachedGenres = out;
    return out;
  }

  /// Filters Buddy supports: a genre picker built from the last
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

  List<ListItem> _listing(String html) {
    final items = <ListItem>[];
    final seen = <String>{};
    final re = RegExp(
      r'''href=["'](?:https?://[^"'/]+)?/(manga|manhwa|manhua|comic)/([a-zA-Z0-9._-]+)/?["']''',
      caseSensitive: false,
    );
    // Reuse the shared parser but with the Buddy-specific rule: skip
    // chapter links, paging and raw slugs.
    for (final m in re.allMatches(html)) {
      final slug = m.group(2)!;
      if (slug == 'page' ||
          RegExp(r'chapter-', caseSensitive: false).hasMatch(slug) ||
          RegExp(r'-raw$', caseSensitive: false).hasMatch(slug)) {
        continue;
      }
      final url = '$origin/${m.group(1)}/${slug.toLowerCase()}/';
      if (seen.contains(url)) continue;
      seen.add(url);
      items.add(ListItem(url: url, title: ''));
    }
    // Fill titles/covers from the shared anchor parser.
    final parsed = parseListItems(html, origin, _detailPath);
    final byUrl = {for (final p in parsed) p.url: p};
    return items
        .map((it) => byUrl[it.url] ?? it)
        .where((it) => it.title.isNotEmpty)
        .toList();
  }

  @override
  Future<MangaDetail> detail(String detailUrl) async {
    final url = detailUrl.endsWith('/') ? detailUrl : '$detailUrl/';
    final html = await _get(url);
    final meta = _meta(html);
    final slug = slugFromDetailUrl(key, url);
    final chapters = _chapters(html, slug);
    // Buddy publishes no "Updated" label and no views figure; the
    // last-updated date is the newest chapter's release date.
    final updatedAt = extractUpdatedAt(html, chapters);
    final manga = makeManga(
      source: key,
      sourceUrl: url,
      title: meta.title,
      coverUrl: meta.cover,
      status: meta.status,
      type: meta.type,
      isAdult: true,
      genres: meta.genres,
      latestChapter: chapters.isEmpty ? null : chapters.last.number,
      chapterCount: chapters.length,
      updatedAt: updatedAt,
      lastChapterAt: updatedAt,
      avgRating: meta.ratingAvg,
    );
    return MangaDetail(
      manga: manga,
      genres: meta.genres
          .map(
            (g) => Genre(
              id: 'buddy--${genreSlug(g)}',
              name: g,
              slug: genreSlug(g),
              partition: 'adult',
              isAdult: true,
            ),
          )
          .toList(),
      chapters: chapters,
      author: meta.author,
      synopsis: meta.description,
      ratingAvg: meta.ratingAvg,
      ratingCount: meta.ratingCount,
      altTitles: meta.altTitles,
      artists: meta.artists,
      releaseYear: meta.releaseYear,
    );
  }

  ({
    String title,
    String description,
    String cover,
    String type,
    List<String> genres,
    String status,
    String author,
    List<String> altTitles,
    List<String> artists,
    double? ratingAvg,
    int ratingCount,
    String releaseYear,
  }) _meta(String html) {
    // Title: the page h1 is the clean title ("Fairy Tail 100 Years
    // Quest"). og:title is only a fallback — it reads "Read <T> Manga
    // [Latest Chapters] - ManhwaBuddy.COM", and the old og-only cleaning
    // left a trailing " Manga" on every detail title.
    var title = titleFrom(html);
    if (title.isEmpty) {
      title = cleanTitle(metaContent(html, 'og:title'))
          .replaceAll(RegExp(r'^Read\s+', caseSensitive: false), '')
          .replaceAll(
              RegExp(
                  r'\s*(?:Manga|Manhwa|Manhua)\s*\[Latest Chapters\]\s*\.?COM',
                  caseSensitive: false),
              '')
          .replaceAll(
              RegExp(r'\s*\[Latest Chapters\]', caseSensitive: false), '')
          .replaceAll('.COM', '')
          .replaceAll(RegExp(r'-?\s*ManhwaBuddy', caseSensitive: false), '')
          .replaceAll('|', '')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim()
          .replaceAll(
              RegExp(r'\s+(?:Manga|Manhwa|Manhua)$', caseSensitive: false), '')
          .trim();
    }
    // Description: the page's own SUMMARY section is the real synopsis
    // ("After overcoming the threat of Acnologia..."). og:description
    // is NOT a synopsis on Buddy — it starts with the slash-separated
    // alternative-titles list, which used to be shown as the description.
    var description = descriptionFrom(html);
    if (description.isEmpty) {
      description = metaContent(html, 'og:description');
    }
    final cover = metaContent(html, 'og:image');
    var type = 'Manhwa';
    // Genres: the detail page's own <h5>Genres</h5> block (scoped link
    // list). The old plain-text window matched the NAV genre cloud
    // first ("Martial Arts Ecchi Fantasy Harem ... Smut ...") and only
    // fell through to the real list by luck of the terminator window.
    var genres = <String>[];
    final plain = html
        .replaceAll(
            RegExp(r'<script\b[^>]*>[\s\S]*?</script>', caseSensitive: false),
            ' ')
        .replaceAll(
            RegExp(r'<style\b[^>]*>[\s\S]*?</style>', caseSensitive: false),
            ' ')
        .replaceAll(RegExp(r'<[^>]+>'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ');
    final gblock = RegExp(
      r'<h5>Genres</h5>\s*<div>([\s\S]*?)</div>',
      caseSensitive: false,
    ).firstMatch(html);
    if (gblock != null) {
      for (final gm in RegExp(
        r'<a[^>]*>([^<]+)</a>',
        caseSensitive: false,
      ).allMatches(gblock.group(1)!)) {
        final g = decodeEntities(gm.group(1)!).trim();
        if (g.isNotEmpty) genres.add(g);
      }
    }
    if (genres.isEmpty) {
      final gm = RegExp(
        r'(?:Genres?)\s*[:\-]?\s+(.{1,200}?)\s+'
        r'(?:Type|Release|Status|Author|Artist|Alternative|Bookmark|Share)',
        caseSensitive: false,
      ).firstMatch(plain);
      if (gm != null) {
        for (final part in gm.group(1)!.split(RegExp(r'[/,|]'))) {
          final g = part.trim().replaceAll(RegExp(r'\s+'), ' ');
          if (g.isNotEmpty && g.length < 60) genres.add(g);
        }
      }
    }
    genres = normalizeGenres(genres);
    for (final g in genres) {
      final gl = g.toLowerCase();
      if (gl == 'manga') type = 'Manga';
      if (gl == 'manhua') type = 'Manhua';
    }
    final sm = RegExp(
      r'\bStatus\s*:?\s*(Ongoing|Completed|Complete|Hiatus)\b',
      caseSensitive: false,
    ).firstMatch(plain);
    final status = sm != null
        ? (RegExp(r'complete', caseSensitive: false).hasMatch(sm.group(1)!)
            ? 'Completed'
            : sm.group(1)!)
        : '';
    final author = labelledText(html, 'Author');
    // Verified live 2026-11-08 on the detail page: "Alternative
    // 처제안에/深入小姨子/In My Sister-in-Law", "Author(s) Tio",
    // "Artist(s) JG", "Release 2022", "Status Completed", star-rate
    // "3.34" with "out of 16" votes. No views figure; the bookmark
    // count is not rendered as a number ("Users bookmarked This").
    final rating = extractRating(html);
    return (
      title: title.isEmpty ? 'Untitled' : title,
      description: description,
      cover: cover,
      type: type,
      genres: genres,
      status: status.isEmpty ? 'Ongoing' : status,
      author: author,
      altTitles: altTitlesFrom(html, mainTitle: title),
      artists: artistsFrom(html),
      ratingAvg: rating.avg,
      ratingCount: rating.count,
      releaseYear: releaseYearFrom(html),
    );
  }

  List<Chapter> _chapters(String html, String mangaSlug) {
    final found = <String, Chapter>{};
    final slugLc = mangaSlug.toLowerCase();
    // Anchor-based (not href-only): the link text carries the release
    // date — "Chapter 50 12 Mar 2024" (verified live 2026-11-08).
    final re = RegExp(
      r'''<a[^>]+href=["']([^"']*(?:chapter|ch)-?\d+(?:\.\d+)?[^"']*)["'][^>]*>([\s\S]*?)</a>''',
      caseSensitive: false,
    );
    for (final m in re.allMatches(html)) {
      var link = m.group(1)!;
      if (slugLc.isNotEmpty) {
        final linkLc = link.toLowerCase();
        if (!linkLc.contains('/$slugLc/') && !linkLc.contains('/$slugLc-')) {
          continue;
        }
      }
      if (!RegExp(r'^https?:', caseSensitive: false).hasMatch(link)) {
        link = '$origin/${link.replaceAll(RegExp(r'^/+'), '')}';
      }
      final num = RegExp(
            r'(?:chapter|ch)-?([0-9]+(?:\.[0-9]+)?)',
            caseSensitive: false,
          ).firstMatch(link)?.group(1) ??
          '0';
      final number = normalizeChapterNumber(num);
      if (found.containsKey(number)) continue;
      final linkText = stripTags(m.group(2)!);
      found[number] = Chapter(
        id: link.split('?').first,
        mangaId: '',
        number: number,
        title: 'Chapter $number',
        createdAt: extractDateFromText(linkText),
      );
    }
    final list = found.values.toList()
      ..sort((a, b) => compareChapterNumbers(a.number, b.number));
    return list;
  }

  @override
  // (v1.5.0, Item 6) The chapter page carries ALL page images in one
  // fetch (live 2026-11-11: chapter 1 of "Inside My Sister-in-Law"
  // holds all 68 img-host images as data-src URLs), so a chapter is
  // all-or-nothing: one transient stall/timeout used to fail the whole
  // chapter until the user retried it by hand. Retry the fetch up to
  // 3 times with growing backoff before giving up, so a transient
  // failure heals inside one load.
  Future<List<String>> chapterPages(
    String chapterUrl,
    String mangaUrl,
  ) async {
    String? html;
    for (var attempt = 0; attempt < 3; attempt += 1) {
      try {
        html = await _get(chapterUrl);
        break;
      } catch (_) {
        // Any fetch failure (a stall timeout, a dropped connection, an
        // HTTP error): back off and retry.
        if (attempt == 2) rethrow;
        await politeDelay(1000 * (attempt + 1));
      }
    }
    final pageHtml = html!;
    final ogImage = metaContent(pageHtml, 'og:image').replaceAll(r'\/', '/');
    final all = <String>[];
    final seen = <String>{};
    for (final m in RegExp(
      r'''["'](https?://[^"']+\.(?:jpg|jpeg|png|webp)(?:\?[^"']*)?)["']''',
      caseSensitive: false,
    ).allMatches(pageHtml)) {
      final url = m.group(1)!.replaceAll(r'\/', '/');
      if (ogImage.isNotEmpty && url == ogImage) continue;
      if (RegExp(
              r'logo|banner|avatar|icon|favicon|credit|promo|recruit|join|donate|support|sidebar|thumb|/static/',
              caseSensitive: false)
          .hasMatch(url)) {
        continue;
      }
      if (seen.contains(url)) continue;
      seen.add(url);
      all.add(url);
    }
    // Real Buddy scans always come from img*.manhwabuddy.com; junk
    // (covers, logo, related) lives on the main domain. Prefer img hosts.
    final imgHost = all
        .where((u) =>
            RegExp(r'https?://img\d*\.manhwabuddy\.com', caseSensitive: false)
                .hasMatch(u))
        .toList();
    return imgHost.isNotEmpty ? imgHost : all;
  }
}
