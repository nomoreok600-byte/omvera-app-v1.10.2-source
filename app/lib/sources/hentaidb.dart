// HentaiDB gallery source (adult by construction).
//
// Port of backend/lib/master/extractors.js (extractHentaidbList,
// extractHentaidbDetail, extractHentaidbReaderPages). Live-verified
// 2026-11-08 (partially — see note):
// - List: /comics?sort=new, entries /comics/<slug>-n<id>.
// - Detail gives title, cover (own /cm/n<id>/ image), genres and a
//   "N pages" count; the full pages live on detailUrl + "/read",
//   which returns ALL page images in one page (/cm/n<id>/NNN.webp
//   or .jpg). The ?p=N parameter does not change the page.
// - Related comics' covers live under /i/320/... and are excluded by
//   the /cm/n<id>/ filter.
// NOTE: hentaidb is bot-flaky from datacenter IPs — the same detail
// URL returned 200 once and then 403 "Forbidden" on every retry, and
// /read 403'd throughout the probe. The implementation retries once
// after a short delay; on a phone (Cronet) it may behave better.
import 'dart:io';

import 'common.dart';
import 'manga_source.dart';
import 'source_worker.dart';
import '../html.dart';
import '../models.dart';

class HentaidbSource extends HttpMangaSource {
  @override
  String get key => 'hentaidb';

  @override
  String get origin => 'https://hentaidb.xyz';

  @override
  bool get isAdult => true;

  @override
  String get defaultType => 'Gallery';

  @override
  int get id => mangaSourceId(name, lang, versionId);

  @override
  String get name => 'HentaiDB';

  @override
  String get lang => 'en';

  @override
  int get versionId => 1;

  /// Worker client (injectable for tests: point `base` at a fake
  /// host served by MockClient).
  final SourceWorkerClient _worker;

  HentaidbSource({SourceWorkerClient? worker})
      : _worker = worker ??
            const SourceWorkerClient(
              source: 'hentaidb',
              origin: 'https://hentaidb.xyz',
            );

  /// Genres from the last genreList() call (see getFilterList).
  List<Genre> _cachedGenres = const [];

  static final _comicsPath = RegExp(r'^/comics/[A-Za-z0-9-]+-n\d+$');

  Future<String> _get(String url, {String? referer}) async {
    try {
      return await fetchText(url, referer: referer ?? '$origin/');
    } on HttpException {
      // One retry: the site's bot wall trips intermittently.
      await politeDelay(1200);
      return fetchText(url, referer: referer ?? '$origin/');
    }
  }

  @override
  Future<List<ListItem>> latest({int page = 1}) async {
    // Worker first (note: HentaiDB is intermittently
    // Cloudflare-challenged from datacenter IPs, so the Worker
    // often answers fetch_ok:false here and the scrape below runs,
    // which shares the same wall — the user's phone is the proof).
    // Any Worker failure falls back to the on-phone scrape.
    final viaWorker = await _worker.fetchLatest(page: page);
    if (viaWorker != null) return viaWorker;
    return _latestScraped(page: page);
  }

  Future<List<ListItem>> _latestScraped({int page = 1}) async {
    final url = page > 1
        ? '$origin/comics?sort=new&page=$page'
        : '$origin/comics?sort=new';
    final html = await _get(url);
    return parseListItems(html, origin, _comicsPath)
        .where((it) => !it.url.contains('/comics/random'))
        .toList();
  }

  @override
  Future<List<ListItem>> popular() async {
    // Worker first; any failure falls back to the on-phone scrape.
    final viaWorker = await _worker.fetchPopular();
    if (viaWorker != null) return viaWorker;
    return _popularScraped();
  }

  Future<List<ListItem>> _popularScraped() async {
    List<ListItem> items = [];
    try {
      final html = await _get('$origin/comics?sort=popular');
      items = parseListItems(html, origin, _comicsPath);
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
    var url = '$origin/comics?q=$enc';
    if (page > 1) url += '&page=$page';
    final html = await _get(url);
    return parseListItems(html, origin, _comicsPath);
  }

  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async {
    final slug = genre.trim().toLowerCase();
    var url = '$origin/comics?tag=$slug';
    if (page > 1) url += '&page=$page';
    final html = await _get(url);
    return parseListItems(html, origin, _comicsPath);
  }

  @override
  // Genre list (v1.5.0, Item 4a): the /tags index this scrapes is the
  // site's tag index, but it 403s behind the site's intermittent bot
  // wall from this VM (/tags never answered in 6 tries 2026-11-11,
  // while /comics and the homepage answer 200 — on a phone Cronet
  // may behave better). When the scrape yields nothing, fall back to
  // the live-verified adult genre list ([verifiedAdultGalleryGenres]
  // in common.dart) so the source still contributes real genres
  // instead of none: HentaiDB's filter is /comics?tag=<slug> (see
  // browseGenre) and the fallback slugs are the shared taxonomy's
  // top tags. NOTE: HentaiDB's own tag taxonomy could not be verified
  // live (every /tags and detail fetch 403s from this VM) — if its
  // slugs differ, the fallback chips simply return no HentaiDB titles
  // and the other adult sources still fill the grid.
  Future<List<Genre>> genreList() async {
    try {
      final html = await _get('$origin/tags');
      final out = <Genre>[];
      final seen = <String>{};
      for (final l
          in anchorLinks(html, RegExp(r'/tags?/', caseSensitive: false))) {
        final name = cleanGenreName(l.text);
        if (name.isEmpty || seen.contains(name.toLowerCase())) continue;
        if (RegExp(r'^(tags?|genres?)$', caseSensitive: false).hasMatch(name)) {
          continue;
        }
        seen.add(name.toLowerCase());
        final slug = genreSlug(normalizeGenreName(name));
        out.add(
          Genre(
            id: 'hentaidb--$slug',
            name: normalizeGenreName(name),
            slug: slug,
            partition: 'adult',
            isAdult: true,
          ),
        );
        if (out.length >= 500) break;
      }
      if (out.isNotEmpty) {
        _cachedGenres = out;
        return out;
      }
    } catch (_) {
      // Bot wall / offline: fall through to the verified list below.
    }
    final fallback = adultGalleryGenreList(key);
    _cachedGenres = fallback;
    return fallback;
  }

  /// Filters HentaiDB supports: a genre picker built from the last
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

  String? _comicId(String url) {
    final m = RegExp(r'-n(\d+)(?:/|$|\?)').firstMatch(url);
    return m?.group(1);
  }

  @override
  Future<MangaDetail> detail(String detailUrl) async {
    final url = detailUrl.replaceAll(RegExp(r'/$'), '');
    final html = await _get(url);
    final genres = <String>[];
    final seenGenres = <String>{};
    for (final l
        in anchorLinks(html, RegExp(r'genre|tag', caseSensitive: false))) {
      final name = cleanGenreName(l.text);
      if (name.isEmpty) continue;
      // The href pattern also matches the nav "/tags" index link — its
      // text ("Tags") is not a genre.
      if (RegExp(r'^(tags?|genres?)$', caseSensitive: false).hasMatch(name)) {
        continue;
      }
      final key = name.toLowerCase();
      if (seenGenres.contains(key)) continue;
      seenGenres.add(key);
      genres.add(normalizeGenreName(name));
    }
    final imgs = pageImages(
      html,
      excludeRe:
          RegExp(r'logo|loading|avatar|icon|wordmark', caseSensitive: false),
    ).map((u) => resolveUrl(url, u)).toList();
    final comicId = _comicId(url);
    String? ownCover;
    if (comicId != null) {
      for (final u in imgs) {
        if (u.contains('/cm/n$comicId/')) {
          ownCover = u;
          break;
        }
      }
    }
    final pages = galleryPageCount(html);
    final manga = makeManga(
      source: key,
      sourceUrl: url,
      title: titleFrom(html),
      coverUrl: ownCover ?? (imgs.isEmpty ? coverFrom(html) : imgs.first),
      status: 'Completed',
      type: defaultType,
      isAdult: true,
      genres: genres,
      chapterCount: pages,
    );
    return MangaDetail(
      manga: manga,
      genres: genres
          .map(
            (g) => Genre(
              id: 'hentaidb--${genreSlug(g)}',
              name: g,
              slug: genreSlug(g),
              partition: 'adult',
              isAdult: true,
            ),
          )
          .toList(),
      chapters: [
        Chapter(id: url, mangaId: '', number: '1', title: 'Chapter 1'),
      ],
      author: labelledText(html, 'Author'),
      synopsis: metaContent(html, 'og:description'),
      ratingCount: 0,
      // No Alternative / Artist / rating / views / follows / upload-date
      // field was found on HentaiDB detail pages (live probe 2026-11-08);
      // the attempts below return [] so those rows stay hidden.
      altTitles: altTitlesFrom(html, mainTitle: titleFrom(html)),
      artists: artistsFrom(html),
    );
  }

  @override
  // (v1.5.0, Item 6) The /read page carries ALL page images in one
  // fetch, so a chapter is all-or-nothing — and the site's bot wall
  // 403s intermittently (live 2026-11-11: /comics answered 200 once,
  // then detail and /read 403d on every retry from this VM). A single
  // 403 used to fail the whole chapter until the user retried it by
  // hand. Retry the fetch up to 3 times with growing backoff before
  // giving up, so a transient wall trip heals inside one load.
  Future<List<String>> chapterPages(
    String chapterUrl,
    String mangaUrl,
  ) async {
    final detailUrl = (mangaUrl.isNotEmpty ? mangaUrl : chapterUrl)
        .replaceAll(RegExp(r'/$'), '');
    final readerUrl = '$detailUrl/read';
    String? html;
    for (var attempt = 0; attempt < 3; attempt += 1) {
      try {
        html = await _get(readerUrl, referer: detailUrl);
        break;
      } catch (_) {
        // Any fetch failure (HTTP 403 from the bot wall, a stall
        // timeout, a dropped connection): back off and retry.
        if (attempt == 2) rethrow;
        await politeDelay(1500 * (attempt + 1));
      }
    }
    final comicId = _comicId(detailUrl) ?? _comicId(readerUrl);
    if (comicId == null) return [];
    final re = RegExp('/cm/n$comicId/[^"\']+\\.(?:webp|jpe?g|png)');
    final out = <String>[];
    final seen = <String>{};
    for (final m in re.allMatches(html!)) {
      final url = resolveUrl(readerUrl, m.group(0)!);
      if (seen.contains(url)) continue;
      seen.add(url);
      out.add(url);
    }
    return out;
  }
}
