// MangaKatana via the Cloudflare Worker (v1.6.0).
//
// The Worker (https://xcomix-katana-test.nomoreok500.workers.dev,
// deployed by the user 2026-12-01, proof-tested live ~22:53 the same
// day) fetches MangaKatana at datacenter speed, parses with a fast
// string scan, and returns ~7 KB of clean JSON instead of the ~128 KB
// HTML page — ~19x smaller, which matters on the user's ~1 KB/s
// connection. MangaKatana does NOT block Cloudflare IPs (verified
// live: fetch_ok true, source_status 200, parse_ms 0).
//
// Ops used: ?op=latest[&page=N], ?op=search&q=...[&page=N].
// Response shape:
//   {"op":"latest","page":1,"count":20,"fetch_ok":true,
//    "source_status":200,"html_bytes":126283,"json_bytes":6590,
//    "fetch_ms":1305,"parse_ms":0,
//    "items":[{"title","url","cover","latestChapter","status",
//              "updatedAgo","genres"}]}
//
// FALLBACK RULE: any failure — Worker unreachable, non-2xx,
// malformed JSON, fetch_ok false, items missing — returns null and
// the caller falls back to the existing on-phone scraping for that
// call. The Worker must never produce a dead screen: a Worker
// hiccup costs one extra scrape, never a lost listing. A
// fetch_ok:true response with an (even empty) items list is trusted
// as-is: the Worker parsed the live page, so an empty list means
// the page genuinely had no cards.
//
// Mapping parity with the scraper (lib/sources/common.dart
// parseListItems + _cardLatestChapter): titles go through
// cleanTitle, genres through normalizeGenreName (capped at 8,
// 'genre' labels dropped), status through the same
// Completed/Hiatus/Ongoing normalisation, and latestChapter takes
// the MAX number of the comma-separated "372, 373" list — exactly
// what the scraper does for "Update chapter 65.1, 65.2".
import 'dart:convert';

import '../html.dart';
import 'common.dart';

class KatanaWorkerClient {
  static const workerBase =
      'https://xcomix-katana-test.nomoreok500.workers.dev';

  /// Base URL override for tests (a fake host served by MockClient).
  final String base;

  const KatanaWorkerClient({this.base = workerBase});

  /// Latest listing, Worker first. Null on ANY failure — the caller
  /// falls back to on-phone scraping.
  Future<List<ListItem>?> fetchLatest({int page = 1}) async {
    final url =
        page > 1 ? '$base/?op=latest&page=$page' : '$base/?op=latest';
    return _fetch(url);
  }

  /// Title search, Worker first. Null on ANY failure — the caller
  /// falls back to on-phone scraping.
  Future<List<ListItem>?> fetchSearch(String q, {int page = 1}) async {
    final enc = Uri.encodeQueryComponent(q);
    final url = page > 1
        ? '$base/?op=search&q=$enc&page=$page'
        : '$base/?op=search&q=$enc';
    return _fetch(url);
  }

  Future<List<ListItem>?> _fetch(String url) async {
    try {
      // fetchText: streamed + activity-bounded (60 s stall, 15 min
      // total), the same slow-connection behaviour as every other
      // source fetch. The Worker answer is ~7 KB and arrives in
      // seconds; the budgets only bind on a dead connection.
      final text = await fetchText(url);
      final decoded = jsonDecode(text);
      if (decoded is! Map<String, dynamic>) return null;
      return parseWorkerResponse(decoded);
    } catch (_) {
      return null;
    }
  }

  /// Pure mapping from a decoded Worker response to listing items.
  /// Null when the response is not a usable success (fetch_ok false,
  /// items missing/not a list). An empty items list is a valid
  /// (empty) page, not a failure.
  static List<ListItem>? parseWorkerResponse(Map<String, dynamic> json) {
    if (json['fetch_ok'] != true) return null;
    final rawItems = json['items'];
    if (rawItems is! List) return null;
    final out = <ListItem>[];
    final seen = <String>{};
    for (final raw in rawItems) {
      if (raw is! Map<String, dynamic>) continue;
      final title = cleanTitle((raw['title'] as String?)?.trim() ?? '');
      if (title.isEmpty) continue;
      final url = resolveUrl(
          'https://mangakatana.com', (raw['url'] as String?) ?? '');
      if (url.isEmpty) continue;
      if (!seen.add(url)) continue;
      final cover = resolveUrl(
          'https://mangakatana.com', (raw['cover'] as String?) ?? '');
      final status = _normWorkerStatus((raw['status'] as String?) ?? '');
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
  static String _normWorkerStatus(String raw) {
    final s = raw.trim().toLowerCase();
    if (s == 'completed') return 'Completed';
    if (s == 'hiatus') return 'Hiatus';
    return 'Ongoing';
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

  /// Latest chapter from the Worker's "- Update chapter 372, 373"
  /// text: the MAX number of the comma-separated list, normalised
  /// the same way the scraper does ("007" -> "7", "30.5" stays).
  /// Null when the text carries no number.
  static String? _workerLatestChapter(String raw) {
    String? best;
    for (final m
        in RegExp(r'(\d+(?:\.\d+)?)').allMatches(raw)) {
      final n = normalizeChapterNumber(m.group(1)!);
      if (best == null || compareChapterNumbers(n, best) > 0) best = n;
    }
    return best;
  }
}
