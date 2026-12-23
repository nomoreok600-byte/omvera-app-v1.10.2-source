// nhentai.to gallery source (adult by construction).
//
// Port of backend/lib/master/extractors.js (extractGalleryDetail,
// extractGalleryReaderPageImage) + resolvers.js (resolveGallery).
// Live-verified 2026-11-08:
// - Galleries are /g/<id>/; reader pages are /g/<id>/<p>/; page images
//   live on supercdn.site with Referer https://nhentai.to/.
// - The detail page embeds the page count ("pages": N in JSON, plus a
//   "Pages:" label) and a cover.webp; og:image is absent.
// - Gallery detail gives cover + page count; page URLs are read from
//   reader-page HTML (never guessed from the gallery id — the internal
//   image id differs).
// - Ad covers are rejected (URLs matching /ads/, .mp4, adtng.com,
//   adservice, doubleclick, googlesyndication).
// - "Pages" count regex requires the PLURAL — singular "Page 1"
//   pagination labels must never be read as a count of 1.
import 'common.dart';
import 'manga_source.dart';
import 'source_worker.dart';
import '../html.dart';
import '../models.dart';

/// Page count from the detail page's "Pages:" tag container.
///
/// Live shape (2026-12-03): `Pages:` is followed by markup, then
/// `<span class="name">50</span>` — the number is NOT adjacent to
/// the label, so neither [galleryPageCount] (`N pages` / `pages: N`)
/// nor the `"pages": N` JSON fallback sees it, and the crawl ran
/// with a null count (unknown-count rules) even though the page
/// states the total. A known count lets the crawl end crisply at the
/// true end and enables the known-count completion probe. Returns
/// null when the container shape is absent (callers fall back to the
/// existing parsers / unknown-count crawl). Pure — unit-tested.
int? nhentaiGalleryPageCount(String html) {
  final m = RegExp(
    r'Pages:[\s\S]{0,400}?<span class="name">(\d+)</span>',
    caseSensitive: false,
  ).firstMatch(html);
  if (m == null) return null;
  return int.tryParse(m.group(1)!);
}

class NhentaiSource extends HttpMangaSource {
  @override
  String get key => 'nhentai-to';

  @override
  String get origin => 'https://nhentai.to';

  @override
  bool get isAdult => true;

  @override
  String get defaultType => 'Gallery';

  @override
  int get id => mangaSourceId(name, lang, versionId);

  @override
  String get name => 'nhentai';

  @override
  String get lang => 'en';

  @override
  int get versionId => 1;

  /// Worker client (injectable for tests: point `base` at a fake
  /// host served by MockClient). The Worker returns
  /// parseListItems-equivalent titles; the client applies this
  /// source's _listing post-cleaner (cleanGalleryTitle), exactly
  /// like the on-phone scrape does.
  final SourceWorkerClient _worker;

  NhentaiSource({SourceWorkerClient? worker})
      : _worker = worker ??
            const SourceWorkerClient(
              source: 'nhentai-to',
              origin: 'https://nhentai.to',
              cleanTitlePost: cleanGalleryTitle,
            );

  /// Genres from the last genreList() call (see getFilterList).
  List<Genre> _cachedGenres = const [];

  static final _galleryPath = RegExp(r'^/g/\d+/?$');

  /// Listing items with gallery display titles: the listing caption is
  /// the raw h1 ("JP title | EN title [English] [Digital] ..."); the
  /// cleaned title is what the detail page shows, so list and detail
  /// agree (and _detailByTitle exact-match works on both).
  List<ListItem> _listing(String html) =>
      parseListItems(html, origin, _galleryPath)
          .map(
            (it) => ListItem(
              url: it.url,
              title: cleanGalleryTitle(it.title),
              coverUrl: it.coverUrl,
              status: it.status,
              genres: it.genres,
              latestChapter: it.latestChapter,
            ),
          )
          .toList();

  @override
  Future<List<ListItem>> latest({int page = 1}) async {
    // Worker first; any failure falls back to the on-phone scrape.
    final viaWorker = await _worker.fetchLatest(page: page);
    if (viaWorker != null) return viaWorker;
    return _latestScraped(page: page);
  }

  Future<List<ListItem>> _latestScraped({int page = 1}) async {
    final url = page > 1
        ? '$origin/language/english/?page=$page'
        : '$origin/language/english/';
    final html = await fetchText(url, referer: '$origin/');
    return _listing(html);
  }

  @override
  Future<List<ListItem>> popular() async {
    // Worker first; any failure falls back to the on-phone scrape.
    final viaWorker = await _worker.fetchPopular();
    if (viaWorker != null) return viaWorker;
    return _popularScraped();
  }

  Future<List<ListItem>> _popularScraped() async {
    final html = await fetchText('$origin/popular/', referer: '$origin/');
    final items = _listing(html);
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
  // Verified genre list (v1.5.0, Item 4a): the /tags/ index this used
  // to scrape is an alphabetical tag cloud — page 1 is sections `#`
  // + `A` of mostly one-gallery artist handles ("0 Shift",
  // "0.72mm Gatling-Hou", "04matsuko"), not genres — and nhentai.to
  // publishes NO ranked genre source (no /tags/popular, no sort, no
  // API; /tags/ is 66 alphabetical pages, ~4.5 MB). So nhentai
  // returns the live-verified snapshot in [verifiedAdultGalleryGenres]
  // (common.dart): the shared taxonomy's top-100 by gallery count,
  // each slug verified 2026-11-11 to return a full results page on
  // nhentai.to. No network call.
  Future<List<Genre>> genreList() async {
    final out = adultGalleryGenreList(key);
    _cachedGenres = out;
    return out;
  }

  /// Filters nhentai supports: a genre picker built from the last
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
          firstGroup(html, RegExp(r'"pages"\s*:\s*(\d+)')),
        ) ??
        nhentaiGalleryPageCount(html);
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
    // Verified live 2026-11-08: "Pages: 16 Uploaded: 13/05/2020 01:50
    // AM" and "Favorite (36)". No rating / views figure on the page.
    // Artists are /artist/<slug>/ links when the gallery has any
    // (this gallery had none — artistsFrom returns [] then).
    final uploadedIso = firstGroup(
      html,
      RegExp(r'Uploaded:[\s\S]{0,200}?datetime="([^"]+)"',
          caseSensitive: false),
    );
    final uploadedRaw = uploadedIso.isNotEmpty
        ? uploadedIso
        : firstGroup(
            html,
            RegExp(r'Uploaded:\s*(?:<[^>]+>\s*)*([^<]{1,40})',
                caseSensitive: false),
          );
    final uploadedAt =
        uploadedRaw.isEmpty ? null : parseHumanDateToIso(uploadedRaw);
    // The h1 is "JP title | EN title [English] [DNTA] [Digital]" — the
    // cleaned English title is the display title (same rule as listings).
    final title = cleanGalleryTitle(titleFrom(html));
    final manga = makeManga(
      source: key,
      sourceUrl: detailUrl,
      title: title,
      coverUrl: cover,
      status: 'Completed',
      type: defaultType,
      isAdult: true,
      genres: tags,
      chapterCount: pages,
      updatedAt: uploadedAt,
      lastChapterAt: uploadedAt,
      followsCount: extractFollows(html),
    );
    return MangaDetail(
      manga: manga,
      genres: tags
          .map(
            (g) => Genre(
              id: 'nhentai-to--${genreSlug(g)}',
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
          createdAt: uploadedAt,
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
            firstGroup(detailHtml, RegExp(r'"pages"\s*:\s*(\d+)')),
          ) ??
          nhentaiGalleryPageCount(detailHtml);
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
    // Streaming (v1.7.1): NO detail fetch for the count. The count
    // costs a 126 KB fetch (~2 min at the user's ~1 KB/s) BEFORE
    // page 1 can even start, and it often fails anyway — and its
    // only job is bounding the crawl, which the unknown-count end
    // rules (3 failures / 404 / 5-probe) already do. The reader
    // shows a growing "Loaded X / Y" instead of an upfront total.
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
