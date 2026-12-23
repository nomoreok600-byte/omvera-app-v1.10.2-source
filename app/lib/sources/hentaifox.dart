// HentaiFox gallery source (adult by construction).
//
// Port of backend/lib/master/extractors.js (extractGalleryDetail with
// siteKey "hentaifox.com") + resolvers.js (resolveGallery). Live-verified
// 2026-11-08:
// - Galleries are /gallery/<id>/; reader pages are /g/<id>/<p>/ (note
//   the different path); page images live on i3.hentaifox.com.
// - The detail page carries a hidden load_pages input with the page
//   count and an i3 cover.jpg.
// - Same ad-cover rejection and plural-"Pages" count rules as nhentai.
import 'common.dart';
import 'manga_source.dart';
import 'source_worker.dart';
import '../html.dart';
import '../models.dart';

class HentaifoxSource extends HttpMangaSource {
  @override
  String get key => 'hentaifox';

  @override
  String get origin => 'https://hentaifox.com';

  @override
  bool get isAdult => true;

  @override
  String get defaultType => 'Gallery';

  @override
  int get id => mangaSourceId(name, lang, versionId);

  @override
  String get name => 'HentaiFox';

  @override
  String get lang => 'en';

  @override
  int get versionId => 1;

  /// Worker client (injectable for tests: point `base` at a fake
  /// host served by MockClient). The Worker returns
  /// parseListItems-equivalent titles; the client applies this
  /// source's _listing post-cleaner (stripTrailingBracketTags),
  /// exactly like the on-phone scrape does.
  final SourceWorkerClient _worker;

  HentaifoxSource({SourceWorkerClient? worker})
      : _worker = worker ??
            const SourceWorkerClient(
              source: 'hentaifox',
              origin: 'https://hentaifox.com',
              cleanTitlePost: stripTrailingBracketTags,
            );

  /// Genres from the last genreList() call (see getFilterList).
  List<Genre> _cachedGenres = const [];

  static final _galleryPath = RegExp(r'^/gallery/\d+/?$');

  /// Listing items with trailing bracketed metadata stripped from
  /// titles ("[English] [Digital] ..."), matching the detail titles.
  List<ListItem> _listing(String html) =>
      parseListItems(html, origin, _galleryPath)
          .map(
            (it) => ListItem(
              url: it.url,
              title: stripTrailingBracketTags(it.title),
              coverUrl: it.coverUrl,
              status: it.status,
              genres: it.genres,
              latestChapter: it.latestChapter,
            ),
          )
          .toList();

  @override
  // Kept as-is in v1.6.0-test: the homepage IS this site's
  // newest-first gallery listing (there is no separate "latest" page;
  // the distinct popular feed is /popular/, already used by
  // popular() below). The homepage order could not be re-verified
  // live from this VM — the adult-domain fetch is blocked by policy —
  // so the 2026-11-08 live verification stands and the user's phone
  // is the final check.
  Future<List<ListItem>> latest({int page = 1}) async {
    // Worker first; any failure falls back to the on-phone scrape.
    final viaWorker = await _worker.fetchLatest(page: page);
    if (viaWorker != null) return viaWorker;
    return _latestScraped(page: page);
  }

  Future<List<ListItem>> _latestScraped({int page = 1}) async {
    final url = page > 1 ? '$origin/page/$page/' : origin;
    final html = await fetchText(url, referer: '$origin/');
    return _listing(html);
  }

  @override
  Future<List<ListItem>> popular() async {
    // Worker first (note: /popular/ is a real 404 on the site — no
    // global popular feed — so the Worker usually answers
    // fetch_ok:false here and the scrape below runs, which falls
    // back to latest(), the existing behaviour). Any Worker failure
    // falls back to the on-phone scrape.
    final viaWorker = await _worker.fetchPopular();
    if (viaWorker != null) return viaWorker;
    return _popularScraped();
  }

  Future<List<ListItem>> _popularScraped() async {
    List<ListItem> items = [];
    try {
      final html = await fetchText('$origin/popular/', referer: '$origin/');
      items = _listing(html);
    } catch (_) {
      items = [];
    }
    if (items.isNotEmpty) return items;
    return latest();
  }

  @override
  // Galleries have no status concept: nothing is ever "completed".
  Future<List<ListItem>> completed({int page = 1}) async => <ListItem>[];

  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async {
    // Worker first; any failure falls back to the on-phone scrape.
    final viaWorker = await _worker.fetchSearch(q, page: page);
    if (viaWorker != null) return viaWorker;
    return _searchScraped(q, page: page);
  }

  Future<List<ListItem>> _searchScraped(String q, {int page = 1}) async {
    final enc = Uri.encodeQueryComponent(q);
    var url = '$origin/search/?q=$enc';
    if (page > 1) url += '&page=$page';
    final html = await fetchText(url, referer: '$origin/');
    return _listing(html);
  }

  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async {
    final slug = genre.trim().toLowerCase();
    var url = '$origin/tag/$slug/';
    if (page > 1) url += '?page=$page';
    final html = await fetchText(url, referer: '$origin/');
    return _listing(html);
  }

  @override
  // Live popularity-ranked genre list (v1.5.0, Item 4a): the /tags/
  // index this used to scrape is an alphabetical tag cloud — page 1
  // is sections `#` + `A` of one-gallery handles ("10-rankai",
  // "100mjack", "2ama666"), not genres. The site publishes a ranked
  // index instead: /tags/popular/pag/N/, 50 content tags per page
  // ordered by gallery count (see [verifiedAdultGalleryGenres] in
  // common.dart). [galleryPopularGenreList] scrapes pages 1–2 (the
  // top 100); every slug is a working /tag/<slug>/ filter (see
  // browseGenre). Two small fetches (~25 KB each).
  Future<List<Genre>> genreList() async {
    final out =
        await galleryPopularGenreList(origin: origin, sourceKey: key);
    _cachedGenres = out;
    return out;
  }

  /// Filters HentaiFox supports: a genre picker built from the last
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
    return _detailFromHtml(html, url);
  }

  MangaDetail _detailFromHtml(String html, String detailUrl) {
    final tags = <String>[];
    final seenTags = <String>{};
    for (final l in anchorLinks(html, RegExp(r'/tag/', caseSensitive: false))) {
      final name = cleanGenreName(l.text);
      if (name.isEmpty ||
          RegExp(r'^tags?$', caseSensitive: false).hasMatch(name)) {
        continue;
      }
      final key = name.toLowerCase();
      if (seenTags.contains(key)) continue;
      seenTags.add(key);
      tags.add(normalizeGenreName(name));
    }
    final pages = galleryPageCount(html) ??
        int.tryParse(
          firstGroup(
            html,
            RegExp(
              r'''load_pages["'][^>]*value=["'](\d+)["']''',
              caseSensitive: false,
            ),
          ),
        );
    final rawCover = coverFrom(html);
    final cleanCover = isAdUrl(rawCover) ? '' : rawCover;
    String cover = cleanCover;
    if (cover.isEmpty) {
      final galleryImgs = pageImages(
        html,
        excludeRe:
            RegExp(r'logo|loading|widget|avatar|icon', caseSensitive: false),
      ).where((u) => !isAdUrl(u)).toList();
      String? galleryCover;
      for (final u in galleryImgs) {
        if (RegExp(r'cover\.(?:jpg|webp|png)$', caseSensitive: false)
            .hasMatch(u.split('?').first)) {
          galleryCover = u;
          break;
        }
      }
      galleryCover ??= galleryImgs.isEmpty ? null : galleryImgs.first;
      if (galleryCover != null) cover = resolveUrl(detailUrl, galleryCover);
    }
    // Verified live 2026-11-08: "Pages: 16 Posted: 19 years ago" and
    // "Favorite (7)". No rating / views figure on the page. Artists
    // are /artist/<slug>/ links when the gallery lists any.
    final postedRaw = firstGroup(
      html,
      RegExp(r'Posted:\s*([^<]{1,40})', caseSensitive: false),
    );
    final postedAt = postedRaw.isEmpty ? null : parseHumanDateToIso(postedRaw);
    final manga = makeManga(
      source: key,
      sourceUrl: detailUrl,
      title: stripTrailingBracketTags(titleFrom(html)),
      coverUrl: cover,
      status: 'Completed',
      type: defaultType,
      isAdult: true,
      genres: tags,
      chapterCount: pages,
      updatedAt: postedAt,
      lastChapterAt: postedAt,
      followsCount: extractFollows(html),
    );
    return MangaDetail(
      manga: manga,
      genres: tags
          .map(
            (g) => Genre(
              id: 'hentaifox--${genreSlug(g)}',
              name: g,
              slug: genreSlug(g),
              partition: 'adult',
              isAdult: true,
            ),
          )
          .toList(),
      chapters: [
        Chapter(
          id: detailUrl,
          mangaId: '',
          number: '1',
          title: 'Chapter 1',
          createdAt: postedAt,
        ),
      ],
      author: '',
      synopsis: metaContent(html, 'og:description'),
      ratingCount: 0,
      artists: artistsFrom(html),
    );
  }

  @override
  Future<List<String>> chapterPages(
    String chapterUrl,
    String mangaUrl,
  ) async {
    final galleryId =
        RegExp(r'/(?:g|gallery)/(\d+)').firstMatch(chapterUrl)?.group(1) ??
            RegExp(r'/(?:g|gallery)/(\d+)').firstMatch(mangaUrl)?.group(1) ??
            '';
    if (galleryId.isEmpty) return [];
    int? knownPages;
    final detailUrl = mangaUrl.isNotEmpty ? mangaUrl : chapterUrl;
    try {
      final detailHtml = await fetchText(detailUrl, referer: '$origin/');
      knownPages = galleryPageCount(detailHtml) ??
          int.tryParse(
            firstGroup(
              detailHtml,
              RegExp(
                r'''load_pages["'][^>]*value=["'](\d+)["']''',
                caseSensitive: false,
              ),
            ),
          );
    } catch (_) {
      // Fall back to crawl-until-empty.
    }
    return crawlGalleryReader(
      origin: origin,
      galleryId: galleryId,
      referer: detailUrl,
      knownPages: knownPages,
    );
  }

  @override
  Future<List<String>> chapterPagesStreaming(
    String chapterUrl,
    String mangaUrl, {
    void Function(int page, String url)? onPage,
    void Function(List<String> urls)? onComplete,
    Map<int, String>? alreadyKnown,
  }) {
    // Streaming (v1.7.1): NO detail fetch for the count — same
    // reasoning as nhentai (a ~2 min fetch before page 1, often
    // failing, for a count the unknown-count end rules make
    // redundant). HentaiFox reader pages are 17 KB (URL at ~10 KB),
    // so a 30-page chapter is ~8.5 min — right at the old 10-min
    // edge; streaming opens it on page 1 instead.
    final galleryId =
        RegExp(r'/(?:g|gallery)/(\d+)').firstMatch(chapterUrl)?.group(1) ??
            RegExp(r'/(?:g|gallery)/(\d+)').firstMatch(mangaUrl)?.group(1) ??
            '';
    if (galleryId.isEmpty) {
      onComplete?.call(const []);
      return Future.value(const []);
    }
    final detailUrl = mangaUrl.isNotEmpty ? mangaUrl : chapterUrl;
    return streamGalleryReader(
      origin: origin,
      galleryId: galleryId,
      referer: detailUrl,
      alreadyKnown: alreadyKnown,
      onPage: onPage,
      onComplete: onComplete,
    );
  }
}
