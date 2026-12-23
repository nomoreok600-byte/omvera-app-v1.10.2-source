// MangaTown source (safe).
//
// Port of backend/lib/master/extractors.js (extractMangatownDetail,
// extractMangatownSubpages, extractMangatownPageImage) + resolvers.js
// (resolveMangatown). Live-verified 2026-11-08 (www.mangatown.com —
// the m. subdomain bot-blocks servers):
// - Title ONLY from <title> (og:title is literally "Read Manga Online").
// - Detail pages may carry NO <select> options; chapter subpages are
//   then generated as /2.html, /3.html... sequentially up to 200,
//   ending on a 404 (v1.7.0: the old 3-consecutive-miss stop is
//   gone — a transient miss run mid-chapter truncated the list
//   exactly like the gallery crawl did).
// - Chapter pages inline ALL page images (zjcdn.mangahere.org), so no
//   subpage crawl is needed when the page is complete.
// - Cover imgs carry an onerror placeholder URL — take the FIRST src,
//   never the onerror one (lazy src regex). Prefer a real fmcdn cover;
//   leave the cover empty rather than a generic placeholder.
// - Chapter link text carries upload dates — stripped by
//   cleanChapterTitle.
import 'dart:io';
import 'package:flutter/foundation.dart';

import 'common.dart';
import 'manga_source.dart';
import 'source_worker.dart';
import '../html.dart';
import '../models.dart';

class MangatownSource extends HttpMangaSource {
  @override
  String get key => 'mangatown';

  @override
  String get origin => 'https://www.mangatown.com';

  @override
  bool get isAdult => false;

  @override
  String get defaultType => 'Manga';

  @override
  int get id => mangaSourceId(name, lang, versionId);

  @override
  String get name => 'MangaTown';

  @override
  String get lang => 'en';

  @override
  int get versionId => 1;

  /// Worker client (injectable for tests: point `base` at a fake
  /// host served by MockClient).
  final SourceWorkerClient _worker;

  MangatownSource({SourceWorkerClient? worker})
      : _worker = worker ??
            const SourceWorkerClient(
              source: 'mangatown',
              origin: 'https://www.mangatown.com',
            );

  /// Genres from the last genreList() call (see getFilterList).
  List<Genre> _cachedGenres = const [];

  // Trailing slash is optional: listing pages link detail pages both
  // ways (/manga/<slug>/ on the homepage and /completed/ listing).
  static final _detailPath = RegExp(r'^/manga/[A-Za-z0-9_]+/?$');

  @override
  Future<List<ListItem>> latest({int page = 1}) async {
    // Worker first; any failure falls back to the on-phone scrape.
    final viaWorker = await _worker.fetchLatest(page: page);
    if (viaWorker != null) return viaWorker;
    return _latestScraped(page: page);
  }

  Future<List<ListItem>> _latestScraped({int page = 1}) async {
    // Real latest-updates feed (v1.6.0-test): /latest/ lists by update
    // time, newest first — live-verified 2026-12-01 (page 1 opens
    // "Blue Lock 371 — 40 minute ago", then 2 h, 10 h, 11 h…
    // descending; /latest/2.htm continues the same order). The old
    // code used the homepage (page 1) and /hot/N.htm (page 2+) —
    // the HOT/popular listing — so Home "Latest" showed popular
    // series. Pre-existing defect, not a v1.6.0 regression.
    final url = page > 1 ? '$origin/latest/$page.htm' : '$origin/latest/';
    final html = await fetchText(url, referer: '$origin/');
    return parseListItems(html, origin, _detailPath);
  }

  @override
  Future<List<ListItem>> completed({int page = 1}) async {
    // Dedicated completed listing; paged as /completed/N.htm.
    // Live-verified 2026-11-08. The homepage cards carry no status,
    // so the default filter would find nothing here.
    final url = page > 1 ? '$origin/completed/$page.htm' : '$origin/completed/';
    final html = await fetchText(url, referer: '$origin/');
    return markCompleted(parseListItems(html, origin, _detailPath));
  }

  @override
  Future<List<ListItem>> popular() async {
    // Worker first; any failure falls back to the on-phone scrape.
    final viaWorker = await _worker.fetchPopular();
    if (viaWorker != null) return viaWorker;
    return _popularScraped();
  }

  Future<List<ListItem>> _popularScraped() async {
    // The HOT listing — genuinely different from /latest/ above.
    final html = await fetchText('$origin/hot/1.htm', referer: '$origin/');
    return parseListItems(html, origin, _detailPath);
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
    var url = '$origin/search?name=$enc';
    if (page > 1) url += '&page=$page';
    final html = await fetchText(url, referer: '$origin/');
    return parseListItems(html, origin, _detailPath);
  }

  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async {
    final slug = genre.trim().toLowerCase();
    final url = page > 1 ? '$origin/hot/$slug/$page.htm' : '$origin/hot/$slug/';
    final html = await fetchText(url, referer: '$origin/');
    // v1.8.7: NO unfiltered popular() fallback when a genre page
    // comes back empty — that padded genre rails (Trending
    // Romance) with non-genre series. Empty is honest; the
    // catalog fill-up / silent retry handles the rest.
    return parseListItems(html, origin, _detailPath);
  }

  @override
  Future<List<Genre>> genreList() async {
    final html = await fetchText(origin, referer: '$origin/');
    final out = <Genre>[];
    final seen = <String>{};
    for (final m in RegExp(
      r'''<a[^>]+href=["']//www\.mangatown\.com/hot/([^/"']+)/?["'][^>]*>([\s\S]*?)</a>''',
      caseSensitive: false,
    ).allMatches(html)) {
      final slug = m.group(1)!.trim().toLowerCase();
      final name = normalizeGenreName(stripTags(m.group(2)!));
      if (name.isEmpty || slug.isEmpty || seen.contains(slug)) continue;
      seen.add(slug);
      out.add(
        Genre(
          id: 'mangatown--$slug',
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

  /// Filters MangaTown supports: a genre picker built from the last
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
    String ownSlug = '';
    try {
      ownSlug =
          Uri.parse(url).path.split('/').where((p) => p.isNotEmpty).toList()[1];
    } catch (e) { debugPrint('ignored error: $e'); }
    final chapters = <Chapter>[];
    final seen = <String>{};
    for (final l in anchorLinks(html, RegExp(r'/c\d+(\.\d+)?/'))) {
      final num =
          RegExp(r'/c(\d+(?:\.\d+)?)/').firstMatch(l.url)?.group(1) ?? '';
      final chapterUrl = resolveUrl(url, l.url);
      // Chapter URLs carry an optional volume segment
      // (/manga/<slug>/v38/c545/); matching on '/manga/<slug>/c' broke
      // every volume-prefixed title (Fairy Tail listed 0 chapters).
      if (ownSlug.isEmpty || !chapterUrl.contains('/manga/$ownSlug/')) {
        continue;
      }
      final number = normalizeChapterNumber(num);
      if (number.isEmpty || seen.contains(number)) continue;
      seen.add(number);
      chapters.add(
        Chapter(
          id: chapterUrl,
          mangaId: '',
          number: number,
          title: cleanChapterTitle(l.text, number),
          // Chapter link text carries the upload date (stripped by
          // cleanChapterTitle); keep it as the chapter's release date.
          createdAt: extractDateFromText(stripTags(l.text)),
        ),
      );
    }
    chapters.sort((a, b) => compareChapterNumbers(a.number, b.number));
    final fmcdnCovers = pageImages(
      html,
      excludeRe: RegExp(r'logo|loading|avatar|icon', caseSensitive: false),
    )
        .where(
            (u) => RegExp(r'fmcdn|mangahere', caseSensitive: false).hasMatch(u))
        .toList();
    final fmcdnCover = fmcdnCovers.isEmpty ? null : fmcdnCovers.first;
    // Verified live 2026-11-08: "Alternative Name: ワンピース;海贼王;…",
    // "Author(s): ODA Eiichiro", "Artist(s): ODA Eiichiro",
    // "Demographic: Shounen", "Rank: 4th", "Type: Manga".
    // No rating / views / follows figure on the detail page.
    final title = titleFrom(html, titleTagOnly: true);
    final updatedAt = extractUpdatedAt(html, chapters);
    final manga = makeManga(
      source: key,
      sourceUrl: url,
      title: title,
      coverUrl: fmcdnCover != null ? resolveUrl(url, fmcdnCover) : '',
      status: cleanStatus(labelledText(html, 'Status')),
      type: defaultType,
      genres: genres,
      latestChapter: chapters.isEmpty ? null : chapters.last.number,
      chapterCount: chapters.length,
      updatedAt: updatedAt,
      lastChapterAt: updatedAt,
    );
    return MangaDetail(
      manga: manga,
      genres: genres
          .map(
            (g) => Genre(
              id: 'mangatown--${genreSlug(g)}',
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
      ratingCount: 0,
      altTitles: altTitlesFrom(html, mainTitle: title),
      artists: artistsFrom(html),
      demographic: demographicFrom(html),
    );
  }

  @override
  Future<List<String>> chapterPages(
    String chapterUrl,
    String mangaUrl,
  ) async {
    final wwwUrl = chapterUrl.replaceAll(
      RegExp(r'^https?://m\.mangatown\.com', caseSensitive: false),
      'https://www.mangatown.com',
    );
    final html = await fetchText(wwwUrl, referer: '$origin/');
    // www.mangatown.com inlines ALL page images on the chapter page.
    final inline = pageImages(
      html,
      excludeRe:
          RegExp(r'logo|loading|avatar|icon|static', caseSensitive: false),
    )
        .where(
            (u) => RegExp(r'mangahere\.org', caseSensitive: false).hasMatch(u))
        .map((u) => resolveUrl(wwwUrl, u))
        .toList();
    final seen = <String>{};
    final pages = <String>[];
    for (final u in inline) {
      if (seen.contains(u)) continue;
      seen.add(u);
      pages.add(u);
    }
    if (pages.length > 1) return pages;
    // Fallback: crawl subpages like the mobile site.
    var subs = _subpages(html, wwwUrl);
    if (subs.isEmpty) {
      final m = RegExp(r'/c(\d+(?:\.\d+)?)/?$').firstMatch(wwwUrl);
      if (m != null) {
        final base = wwwUrl.replaceAll(RegExp(r'/$'), '');
        subs = [for (var p = 2; p <= 200; p++) '$base/$p.html'];
      }
    }
    // `pages` already holds the inline images found above (0 or 1
    // here — more than 1 returned early). The old `_pageImage`
    // "first" step is a no-op on top of that: it returns the same
    // first mangahere.org image the inline loop already added (or
    // null when there is none), so it is not repeated here.
    // v1.7.0: a miss (fetch failure, no image, or a duplicate of an
    // already-seen image) is recorded and the loop continues — 3
    // misses no longer end the crawl, because a transient miss run
    // mid-chapter truncated the list exactly like the gallery crawl
    // did (same pattern as the reader's growing total). Only a 404
    // ends the loop early (the subpage really doesn't exist) or the
    // list running out. Missed subpages are re-fetched sequentially
    // afterwards (repair pass, up to 3 attempts with growing
    // backoff); a re-fetch that returns a duplicate is stable, not
    // transient, so it is not retried. Pages are rebuilt in subpage
    // order at the end so a healed page lands in its true position.
    final resolved = <int, String>{};
    final missed = <int>[];
    for (var i = 0; i < subs.length; i++) {
      final sub = subs[i];
      await politeDelay(400);
      try {
        final sh = await fetchText(sub, referer: '$origin/');
        final img = _pageImage(sh, sub);
        if (img != null && !seen.contains(img)) {
          resolved[i] = img;
          seen.add(img);
        } else {
          missed.add(i);
        }
      } on HttpException catch (e) {
        if (e.message.contains('404')) break; // really past the end.
        missed.add(i);
      } catch (_) {
        missed.add(i);
      }
    }
    for (final i in missed) {
      final sub = subs[i];
      for (var attempt = 0; attempt < 3; attempt += 1) {
        if (attempt > 0) await politeDelay(800 * attempt);
        try {
          final sh = await fetchText(sub, referer: '$origin/');
          final img = _pageImage(sh, sub);
          if (img == null) continue; // still imageless: retry.
          if (seen.contains(img)) break; // duplicate: stable, stop.
          resolved[i] = img;
          seen.add(img);
          break;
        } on HttpException catch (e) {
          if (e.message.contains('404')) break;
        } catch (_) {
          // Transient: retry until attempts run out.
        }
      }
    }
    final out = <String>[...pages];
    for (var i = 0; i < subs.length; i++) {
      final img = resolved[i];
      if (img != null) out.add(img);
    }
    return out;
  }

  /// Subpage URLs (/cNNN/<p>.html) from the page <select>, in order.
  List<String> _subpages(String html, String chapterUrl) {
    final m = RegExp(r'/c(\d+(?:\.\d+)?)/').firstMatch(chapterUrl);
    if (m == null) return [];
    final subs = <({int page, String url})>[];
    for (final opt in RegExp(
      r'''<option[^>]+value=["']([^"']+)["'][^>]*>''',
      caseSensitive: false,
    ).allMatches(html)) {
      final url = resolveUrl(chapterUrl, opt.group(1)!);
      final pm = RegExp(r'/c\d+(?:\.\d+)?/(\d+)\.html$').firstMatch(url);
      if (pm != null) subs.add((page: int.parse(pm.group(1)!), url: url));
    }
    subs.sort((a, b) => a.page.compareTo(b.page));
    return subs.map((s) => s.url).toList();
  }

  String? _pageImage(String html, String pageUrl) {
    final imgs = pageImages(
      html,
      excludeRe:
          RegExp(r'logo|loading|avatar|icon|static', caseSensitive: false),
    )
        .where(
            (u) => RegExp(r'mangahere\.org', caseSensitive: false).hasMatch(u))
        .toList();
    return imgs.isEmpty ? null : resolveUrl(pageUrl, imgs.first);
  }
}
