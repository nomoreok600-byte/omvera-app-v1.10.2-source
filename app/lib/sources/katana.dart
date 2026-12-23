// MangaKatana source (safe).
//
// Port of backend/lib/source.js (extractKatanaMeta, extractKatanaChapters,
// extractKatanaListing, extractKatanaPageImages). Live-verified 2026-11-08:
// /latest, /?search=, detail pages and chapter pages all return 200.
// Chapter images live in a `thzq=[...]` (fallback `ytaw=[...]`) JS array
// of tokenised i1.mangakatana.com URLs — tokens expire within a day, so
// pages are always re-fetched fresh, never cached.
import 'common.dart';
import 'katana_worker.dart';
import 'manga_source.dart';
import '../html.dart';
import '../models.dart';

/// MangaKatana on the Mihon contract (v1.6.0), with the Cloudflare
/// Worker as the fetch layer for listings/search (see
/// katana_worker.dart). Detail, chapters, genre browse and the genre
/// index still scrape on-phone — the Worker has no ops for those.
/// Every Worker call falls back to the existing scraping on any
/// failure, so behaviour is unchanged when the Worker is down.
class KatanaSource extends HttpMangaSource {
  @override
  String get key => 'katana';

  @override
  String get origin => 'https://mangakatana.com';

  @override
  bool get isAdult => false;

  @override
  String get defaultType => 'Manga';

  @override
  int get id => mangaSourceId(name, lang, versionId);

  @override
  String get name => 'MangaKatana';

  @override
  String get lang => 'en';

  @override
  int get versionId => 1;

  /// Worker client (injectable for tests: point `base` at a fake
  /// host served by MockClient).
  final KatanaWorkerClient _worker;

  KatanaSource({KatanaWorkerClient? worker})
      : _worker = worker ?? const KatanaWorkerClient();

  /// Genres from the last genreList() call (see getFilterList).
  List<Genre> _cachedGenres = const [];

  static final _detailPath = RegExp(r'^/manga/[^/]+$');

  @override
  Future<List<ListItem>> latest({int page = 1}) async {
    // Worker first (~7 KB JSON instead of ~128 KB HTML); any
    // failure falls back to the on-phone scrape below.
    final viaWorker = await _worker.fetchLatest(page: page);
    if (viaWorker != null) return viaWorker;
    return _latestScraped(page: page);
  }

  Future<List<ListItem>> _latestScraped({int page = 1}) async {
    final url = page > 1 ? '$origin/latest/page/$page' : '$origin/latest';
    final html = await fetchText(url, referer: '$origin/');
    return _listing(html);
  }

  @override
  Future<List<ListItem>> popular() async {
    final html = await fetchText(origin, referer: '$origin/');
    final items = _listing(html);
    if (items.isNotEmpty) return items;
    return latest();
  }

  @override
  Future<List<ListItem>> completed({int page = 1}) async {
    // No dedicated completed listing: filter the latest listing by
    // the card status carried on ListItem (Katana cards show it).
    final items = await latest(page: page);
    return items.where((it) => it.status.toLowerCase() == 'completed').toList();
  }

  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async {
    // Worker first (~7 KB JSON instead of ~128 KB HTML); any
    // failure falls back to the on-phone scrape below.
    final viaWorker = await _worker.fetchSearch(q, page: page);
    if (viaWorker != null) return viaWorker;
    return _searchScraped(q, page: page);
  }

  Future<List<ListItem>> _searchScraped(String q, {int page = 1}) async {
    final enc = Uri.encodeQueryComponent(q);
    var url = '$origin/?search=$enc&search_by=m_name';
    if (page > 1) url += '&page=$page';
    final html = await fetchText(url, referer: '$origin/');
    return _listing(html);
  }

  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async {
    final slug = genre.trim().toLowerCase();
    final url =
        page > 1 ? '$origin/genre/$slug/page/$page' : '$origin/genre/$slug';
    final html = await fetchText(url, referer: '$origin/');
    return _listing(html);
  }

  @override
  Future<List<Genre>> genreList() async {
    final html = await fetchText(origin, referer: '$origin/');
    final out = <Genre>[];
    final seen = <String>{};
    for (final m in RegExp(
      r'''<a[^>]+href=["']https?://(?:www\.)?mangakatana\.com/genre/([^"']+)["'][^>]*>([\s\S]*?)</a>''',
      caseSensitive: false,
    ).allMatches(html)) {
      final slug = m.group(1)!.trim().toLowerCase();
      final name = normalizeGenreName(stripTags(m.group(2)!));
      if (name.isEmpty || slug.isEmpty || seen.contains(slug)) continue;
      seen.add(slug);
      out.add(
        Genre(
          id: 'katana--$slug',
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

  /// Filters Katana supports: a genre picker built from the last
  /// genreList() call (Mihon sources build getFilterList() from
  /// their genre index the same way). 'All' until the index has
  /// been fetched once. The app's filter sheet is still the
  /// hardcoded one — generic rendering of these filters is future
  /// work — so today this is only read by getSearchManga and tests.
  @override
  List<SourceFilter> getFilterList() => [
        FilterSelect<String>(
          'Genre',
          ['All', ..._cachedGenres.map((g) => g.name)],
        ),
      ];

  @override
  Future<MangasPage> getSearchManga(
      int page, String query, List<SourceFilter> filters) async {
    // A selected genre routes to that genre's listing: the site's
    // search has no genre parameter, so the genre wins over the
    // query when one is picked.
    for (final f in filters) {
      if (f is FilterSelect<String> &&
          f.name == 'Genre' &&
          f.selectedIndex > 0) {
        Genre? genre;
        for (final g in _cachedGenres) {
          if (g.name == f.selected) genre = g;
        }
        if (genre != null) {
          final items = await browseGenre(genre.slug, page: page);
          return MangasPage(items: items, hasNextPage: items.isNotEmpty);
        }
      }
    }
    return super.getSearchManga(page, query, filters);
  }

  List<ListItem> _listing(String html) {
    // /latest rows link the title and each chapter (/manga/<slug>/cNNN);
    // only bare /manga/<slug> links are titles.
    final items = parseListItems(html, origin, _detailPath);
    return items;
  }

  @override
  Future<MangaDetail> detail(String detailUrl) async {
    final canonical = _canonical(detailUrl);
    final url = canonical ?? detailUrl;
    final html = await fetchText(url, referer: '$origin/');
    final meta = _meta(html);
    final slug = slugFromDetailUrl(key, url);
    final chapters = _chapters(html, slug);
    // "Update at: Mar-06-2020" lives in the meta block; fall back to the
    // newest chapter's date when the block is missing.
    final updatedAt = meta.updatedAt ?? extractUpdatedAt(html, chapters);
    final manga = makeManga(
      source: key,
      sourceUrl: url,
      title: meta.title,
      coverUrl: meta.cover,
      status: meta.status,
      type: meta.type,
      genres: meta.genres,
      latestChapter: chapters.isEmpty ? null : chapters.last.number,
      chapterCount: chapters.length,
      updatedAt: updatedAt,
      lastChapterAt: updatedAt,
    );
    return MangaDetail(
      manga: manga,
      genres: meta.genres
          .map(
            (g) => Genre(
              id: 'katana--${genreSlug(g)}',
              name: g,
              slug: genreSlug(g),
              partition: 'safe',
              isAdult: false,
            ),
          )
          .toList(),
      chapters: chapters,
      author: meta.author,
      synopsis: meta.description,
      ratingCount: 0,
      altTitles: meta.altTitles,
    );
  }

  String? _canonical(String url) {
    final m = RegExp(
      'mangakatana\\.com/manga/([^/?#"\' ]+)',
      caseSensitive: false,
    ).firstMatch(url);
    if (m == null) return null;
    return '$origin/manga/${m.group(1)}';
  }

  ({
    String title,
    String description,
    String cover,
    String author,
    String status,
    String type,
    List<String> genres,
    List<String> altTitles,
    String? updatedAt,
  }) _meta(String html) {
    String tagText(RegExp re) {
      final m = re.firstMatch(html);
      return m == null ? '' : decodeEntities(m.group(1)!).trim();
    }

    final title = tagText(
      RegExp(r'<h1[^>]*class="heading"[^>]*>([\s\S]*?)</h1>',
          caseSensitive: false),
    ).isNotEmpty
        ? tagText(
            RegExp(r'<h1[^>]*class="heading"[^>]*>([\s\S]*?)</h1>',
                caseSensitive: false),
          )
        : (tagText(RegExp(r'<h1[^>]*>([\s\S]*?)</h1>', caseSensitive: false))
                .isNotEmpty
            ? tagText(RegExp(r'<h1[^>]*>([\s\S]*?)</h1>', caseSensitive: false))
            : cleanTitle(metaContent(html, 'og:title')));
    var description = metaContent(html, 'og:description');
    description = description
        .replaceAll(RegExp(r'^\s*Summary\s*:\s*', caseSensitive: false), '')
        .trim();
    // Cover: the <img> inside <div class="cover">. Read it through
    // imgUrlFromTag (data-src -> lazy-src -> src): Katana serves
    // lazy-src covers on its homepage/search pages (live 2026-11-10),
    // and a src-only read would take a placeholder src when a tag
    // carries both. Falls back to og:image when the div has no
    // usable image (same as before).
    final coverTag = RegExp(
      r'<div class="cover">[\s\S]{0,600}?<img[^>]*>',
      caseSensitive: false,
    ).firstMatch(html);
    final cover = coverTag != null
        ? (imgUrlFromTag(coverTag.group(0)!) ?? metaContent(html, 'og:image'))
        : metaContent(html, 'og:image');
    final alt = tagText(
      RegExp(r'<div class="alt_name">([\s\S]*?)</div>', caseSensitive: false),
    );
    final author = tagText(
      RegExp(r'class="author"[^>]*>([^<]+)</a>', caseSensitive: false),
    ).isNotEmpty
        ? tagText(
            RegExp(r'class="author"[^>]*>([^<]+)</a>', caseSensitive: false))
        : 'Unknown';
    final statusRaw = tagText(
      RegExp(r'class="[^"]*\bstatus\b[^"]*"[^>]*>([^<]+)<',
          caseSensitive: false),
    ).trim();
    final status = RegExp(
      r'^(Ongoing|Completed|Complete|Hiatus|Dropped|On[\s-]?hold|Paused|Cancelled|Canceled)$',
      caseSensitive: false,
    ).hasMatch(statusRaw)
        ? statusRaw
        : 'Ongoing';
    final genres = <String>[];
    final gblock = RegExp(
      r'<div class="genres">([\s\S]*?)</div>',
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
    final cleanGenres = normalizeGenres(genres);
    var type = 'Manga';
    for (final g in cleanGenres) {
      final gl = g.toLowerCase();
      if (gl == 'manhwa' || gl == 'webtoon') type = 'Manhwa';
      if (gl == 'manhua') type = 'Manhua';
    }
    // Meta block: "Status: Completed Latest chapter(s): Chapter 300
    // Update at: Mar-06-2020" — the date sits in the sibling
    // <div class="... value updateAt"> (verified live 2026-11-08).
    final updatedRaw = firstGroup(
      html,
      RegExp(r'updateAt">([^<]{1,40})<', caseSensitive: false),
    ).isNotEmpty
        ? firstGroup(
            html,
            RegExp(r'updateAt">([^<]{1,40})<', caseSensitive: false),
          )
        : firstGroup(
            html,
            RegExp(r'Update at:\s*(?:<[^>]+>\s*)*([^<]{1,40})',
                caseSensitive: false),
          );
    final titleForAlt = title.isEmpty && alt.isNotEmpty
        ? alt
        : (title.isEmpty ? 'Untitled' : title);
    return (
      title: titleForAlt,
      description: description,
      cover: cover,
      author: author,
      status: RegExp(r'complete', caseSensitive: false).hasMatch(status)
          ? 'Completed'
          : 'Ongoing',
      type: type,
      genres: cleanGenres,
      altTitles: splitAltTitles(alt)
          .where((t) => t.toLowerCase() != titleForAlt.toLowerCase())
          .toList(),
      updatedAt: updatedRaw.isEmpty ? null : parseHumanDateToIso(updatedRaw),
    );
  }

  List<Chapter> _chapters(String html, String mangaSlug) {
    final wanted = mangaSlug.toLowerCase();
    final found = <String, Chapter>{};
    final re = RegExp(
      r'''<a[^>]+href="(https?://(?:www\.)?mangakatana\.com/manga/[^"]+/c[^"]+)"[^>]*>([\s\S]*?)</a>''',
      caseSensitive: false,
    );
    for (final m in re.allMatches(html)) {
      final url = m.group(1)!.split('?').first;
      if (wanted.isNotEmpty) {
        final linkSlug = RegExp(r'/manga/([^/]+)/', caseSensitive: false)
                .firstMatch(url)
                ?.group(1) ??
            '';
        if (linkSlug.toLowerCase() != wanted) continue;
      }
      final text = decodeEntities(m.group(2)!)
          .replaceAll(RegExp(r'<[^>]+>'), ' ')
          .trim();
      final num = RegExp(r'([0-9]+(?:\.[0-9]+)?)').firstMatch(text)?.group(1) ??
          RegExp(r'/c([0-9]+(?:\.[0-9]+)?)', caseSensitive: false)
              .firstMatch(url)
              ?.group(1) ??
          '0';
      final number = normalizeChapterNumber(num);
      if (found.containsKey(number)) continue;
      // Chapter date sits in the plain text right after the link:
      // "Chapter 300: ... (Final) Mar-06-2020 Chapter 299: ..." — the
      // window is capped so the next chapter's title cannot leak in.
      final afterEnd = m.end + 80 > html.length ? html.length : m.end + 80;
      final afterText = stripTags(html.substring(m.end, afterEnd));
      found[number] = Chapter(
        id: url,
        mangaId: '',
        number: number,
        title:
            text.isEmpty ? 'Chapter $number' : cleanChapterTitle(text, number),
        createdAt: extractDateFromText(afterText),
      );
    }
    final list = found.values.toList()
      ..sort((a, b) => compareChapterNumbers(a.number, b.number));
    return list;
  }

  @override
  Future<List<String>> chapterPages(
    String chapterUrl,
    String mangaUrl,
  ) async {
    final html = await fetchText(chapterUrl,
        referer: mangaUrl.isNotEmpty ? mangaUrl : '$origin/');
    final arr = RegExp(r'var\s+thzq\s*=\s*\[([\s\S]*?)\]', caseSensitive: false)
            .firstMatch(html)
            ?.group(1) ??
        RegExp(r'var\s+ytaw\s*=\s*\[([\s\S]*?)\]', caseSensitive: false)
            .firstMatch(html)
            ?.group(1) ??
        '';
    if (arr.isNotEmpty) {
      final out = <String>[];
      final seen = <String>{};
      for (final m
          in RegExp(r'''['"](https?://[^'"]+)['"]''').allMatches(arr)) {
        final url = m.group(1)!.replaceAll(r'\/', '/');
        if (seen.contains(url)) continue;
        seen.add(url);
        out.add(url);
      }
      if (out.isNotEmpty) return out;
    }
    // Fallback: generic page images, excluding the series cover (og:image)
    // and UI art.
    final ogImage = metaContent(html, 'og:image').replaceAll(r'\/', '/');
    final out = <String>[];
    final seen = <String>{};
    for (final m in RegExp(
      r'''["'](https?://[^"']+\.(?:jpg|jpeg|png|webp)(?:\?[^"']*)?)["']''',
      caseSensitive: false,
    ).allMatches(html)) {
      final url = m.group(1)!.replaceAll(r'\/', '/');
      if (ogImage.isNotEmpty && url == ogImage) continue;
      if (RegExp(
              r'logo|banner|avatar|icon|favicon|credit|promo|recruit|join|donate|support|sidebar|thumb|/static/',
              caseSensitive: false)
          .hasMatch(url)) continue;
      if (seen.contains(url)) continue;
      seen.add(url);
      out.add(url);
    }
    return out;
  }
}
