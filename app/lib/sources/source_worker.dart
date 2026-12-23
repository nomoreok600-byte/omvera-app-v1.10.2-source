// The multi-source Cloudflare Worker client (v1.7.0).
//
// The Worker (https://xcomix-sources.nomoreok500.workers.dev, deployed
// by the user from his phone — see ~/workspace/xcomix-sources-worker/)
// fetches the 7 remaining sources at datacenter speed, parses with a
// fast string scan, and returns a few KB of clean JSON instead of a
// ~100-400 KB HTML page — the same idea as the Katana Worker, for
// Manganato, ManhuaHot, MangaTown, nhentai, HentaiFox, HentaiDB and
// Buddy. Katana keeps its own proven Worker/client untouched.
//
// Ops used: ?source=<key>&op=latest[&page=N],
// ?source=<key>&op=popular, ?source=<key>&op=search&q=...[&page=N].
// Response shape (same as the Katana Worker, plus `source`):
//   {"op","source","page","count","fetch_ok":true,"source_status":200,
//    "html_bytes":...,"json_bytes":...,"fetch_ms":...,"parse_ms":...,
//    "items":[{"title","url","cover","latestChapter","status",
//              "updatedAgo","genres"}]}
//
// The Worker's parser is a JS mirror of the app's own parseListItems
// (lib/sources/common.dart), so Worker items and scraped items are
// interchangeable; the normalisation below is the same code the
// Katana client applies (cleanTitle, status, genres, latest chapter),
// plus each source's _listing post-cleaner (nhentai cleanGalleryTitle,
// HentaiFox stripTrailingBracketTags) — see [cleanTitlePost].
//
// FALLBACK RULE: any failure — Worker not deployed yet, unreachable,
// non-2xx, malformed JSON, fetch_ok false, items missing — returns
// null and the caller falls back to the existing on-phone scraping
// for that call. The Worker must never produce a dead screen. A
// fetch_ok:true response with an (even empty) items list is trusted
// as-is: the Worker parsed the live page, so an empty list means the
// page genuinely had no cards (e.g. a search with no matches).
import 'dart:convert';

import '../html.dart';
import 'common.dart';

class SourceWorkerClient {
  static const workerBase = 'https://xcomix-sources.nomoreok500.workers.dev';

  /// Base URL override for tests (a fake host served by MockClient).
  final String base;

  /// Source key sent as ?source= ('manganato', 'manhuahot',
  /// 'mangatown', 'nhentai-to', 'hentaifox', 'hentaidb', 'buddy').
  final String source;

  /// Site origin, for resolving relative URLs in the response.
  final String origin;

  /// Per-source title post-cleaner, mirroring the source's _listing
  /// (nhentai: cleanGalleryTitle, HentaiFox: stripTrailingBracketTags,
  /// everything else: identity).
  final String Function(String) cleanTitlePost;

  const SourceWorkerClient({
    required this.source,
    required this.origin,
    this.base = workerBase,
    this.cleanTitlePost = _identityTitle,
  });

  static String _identityTitle(String t) => t;

  /// Latest listing, Worker first. Null on ANY failure — the caller
  /// falls back to on-phone scraping.
  Future<List<ListItem>?> fetchLatest({int page = 1}) async {
    final url = page > 1
        ? '$base/?source=$source&op=latest&page=$page'
        : '$base/?source=$source&op=latest';
    return _fetch(url);
  }

  /// Popular listing, Worker first. Null on ANY failure — the caller
  /// falls back to on-phone scraping.
  Future<List<ListItem>?> fetchPopular() async {
    return _fetch('$base/?source=$source&op=popular');
  }

  /// Title search, Worker first. Null on ANY failure — the caller
  /// falls back to on-phone scraping.
  Future<List<ListItem>?> fetchSearch(String q, {int page = 1}) async {
    final enc = Uri.encodeQueryComponent(q);
    final url = page > 1
        ? '$base/?source=$source&op=search&q=$enc&page=$page'
        : '$base/?source=$source&op=search&q=$enc';
    return _fetch(url);
  }

  Future<List<ListItem>?> _fetch(String url) async {
    try {
      // fetchText: streamed + activity-bounded (60 s stall, 15 min
      // total), the same slow-connection behaviour as every other
      // source fetch. The Worker answer is a few KB and arrives in
      // seconds; the budgets only bind on a dead connection.
      final text = await fetchText(url);
      final decoded = jsonDecode(text);
      if (decoded is! Map<String, dynamic>) return null;
      return parseWorkerResponse(
        decoded,
        origin: origin,
        cleanTitlePost: cleanTitlePost,
        source: source,
      );
    } catch (_) {
      return null;
    }
  }

  /// Pure mapping from a decoded Worker response to listing items.
  /// Null when the response is not a usable success (fetch_ok false,
  /// items missing/not a list). An empty items list is a valid
  /// (empty) page, not a failure.
  static List<ListItem>? parseWorkerResponse(
    Map<String, dynamic> json, {
    required String origin,
    String Function(String) cleanTitlePost = _identityTitle,
    String source = '',
  }) {
    if (json['fetch_ok'] != true) return null;
    final rawItems = json['items'];
    if (rawItems is! List) return null;
    final out = <ListItem>[];
    final seen = <String>{};
    for (final raw in rawItems) {
      if (raw is! Map<String, dynamic>) continue;
      final title =
          cleanTitlePost(cleanTitle((raw['title'] as String?)?.trim() ?? ''));
      if (title.isEmpty) continue;
      final url = resolveUrl(origin, (raw['url'] as String?) ?? '');
      if (url.isEmpty) continue;
      if (!seen.add(url)) continue;
      final cover = resolveUrl(origin, (raw['cover'] as String?) ?? '');
      final status =
          _normWorkerStatus((raw['status'] as String?) ?? '', source);
      final genres = _workerGenres(raw['genres']);
      final latestChapter =
          _workerLatestChapter((raw['latestChapter'] as String?) ?? '');
      out.add(ListItem(
        url: url,
        title: title,
        coverUrl: cover,
        status: status,
        genres: genres,
        latestChapter: latestChapter,
      ));
    }
    return out;
  }

  /// Same normalisation as _normCardStatus in common.dart:
  /// Completed / Hiatus / everything-else-Ongoing.
  static String _normWorkerStatus(String raw, String source) {
    final s = raw.trim().toLowerCase();
    if (s == 'completed') return 'Completed';
    if (s == 'hiatus') return 'Hiatus';
    if (s == 'ongoing' &&
        source == 'mangatown') {
      // These sources' cards carry explicit status (worker==scrape
      // parity, v1.7.0 contract tests).
      return 'Ongoing';
    }
    // v1.8.7: elsewhere worker 'Ongoing' is its unknown-default,
    // matching the on-phone parser's '' — never a fake status.
    return '';
  }

  /// Same rules as parseListItems: per-genre normalizeGenreName,
  /// drop empties / 'genre' labels / over-long names, dedupe,
  /// cap at 8.
  static List<String> _workerGenres(dynamic raw) {
    if (raw is! List) return const [];
    final genres = <String>[];
    final seen = <String>{};
    for (final g in raw) {
      if (g is! String) continue;
      final name = normalizeGenreName(g.trim());
      if (name.isEmpty || name.length > 30) continue;
      final lower = name.toLowerCase();
      if (lower == 'genre' || lower == 'genres' || lower == 'all genres') {
        continue;
      }
      if (seen.add(lower)) genres.add(name);
      if (genres.length >= 8) break;
    }
    return genres;
  }

  /// Latest chapter from the Worker's chapter text: the MAX number
  /// in it, normalised the same way the scraper does ("007" -> "7",
  /// "30.5" stays). Null when the text carries no number. The Worker
  /// already returns the scraper's number for Manganato ("74") and ''
  /// for the other sources; this keeps the mapping identical to the
  /// Katana client's.
  static String? _workerLatestChapter(String raw) {
    String? best;
    for (final m in RegExp(r'(\d+(?:\.\d+)?)').allMatches(raw)) {
      final n = normalizeChapterNumber(m.group(1)!);
      if (best == null || compareChapterNumbers(n, best) > 0) best = n;
    }
    return best;
  }
}
