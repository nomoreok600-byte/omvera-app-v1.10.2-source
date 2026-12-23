// Shared HTTP + HTML-extraction layer for the direct-source fetchers.
//
// Ports the backend's extractor/resolver logic
// (backend/lib/master/extractors.js, resolvers.js, source.js,
// lib/genres.js) to Dart. Every source file in lib/sources/ builds on
// this: one Cronet client, one desktop User-Agent, one per-host Referer
// table (mirroring lib/image_scraper.dart), and the shared title /
// genre / chapter-number cleaning rules.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cronet_http/cronet_http.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../html.dart';
import '../models.dart';

/// Desktop Chrome UA — identical to what the image scraper sends.
const String sourceUserAgent =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36';

/// Adult-gate cookies (ManhwaBuddy) so 18+ pages return real content.
const String adultCookies =
    'wpmanga-adult=1; wpmanga-adault=1; mature_warning_accept=yes; '
    'content_safe=1';

/// Referer to send for [url]'s host. Mirrors the table in
/// lib/image_scraper.dart (_refererForHost) + backend resolvers.js.
String refererForUrl(String url) {
  String host = '';
  try {
    host = Uri.parse(url).host.toLowerCase();
  } catch (e) { debugPrint('ignored error: $e'); }
  // storage.waitst.com = Manganato's new thumb host (2026-11-09, live
  // curl): same hotlink rule as 2xstorage — Referer must be exactly
  // https://www.manganato.gg/ (own-host Referer -> 403).
  if (host.contains('2xstorage') ||
      host.contains('waitst') ||
      host == 'www.manganato.gg') {
    return 'https://www.manganato.gg/';
  }
  if (host.contains('manhuahot')) return 'https://manhuahot.com/';
  if (host.contains('mangahere') ||
      host.contains('mangatown') ||
      host.contains('fmcdn') ||
      host.contains('zjcdn')) {
    return 'https://www.mangatown.com/';
  }
  if (host.contains('supercdn')) return 'https://nhentai.to/';
  if (host.contains('hentaifox')) return 'https://hentaifox.com/';
  if (host.contains('nhentaimg') || host == 'nhentai.xxx') {
    return 'https://nhentai.xxx/';
  }
  if (host == 'nhentai.to') return 'https://nhentai.to/';
  if (host.contains('hentaicdn')) return 'https://hentai2read.com/';
  if (host.contains('hentaidb') || host.contains('rapidfire')) {
    return 'https://hentaidb.xyz/';
  }
  if (host.contains('mangakatana')) return 'https://mangakatana.com/';
  if (host.contains('manhwabuddy')) return 'https://manhwabuddy.com/';
  if (host.isEmpty) return 'https://www.mangakatana.com/';
  return 'https://$host/';
}

http.Client? _sharedClient;

/// Shared Cronet client (browser TLS fingerprint), falling back to the
/// plain dart:io client when Cronet cannot initialise (e.g. flutter test
/// on a desktop VM, where Cronet is unavailable).
http.Client get sourceHttpClient {
  final existing = _sharedClient;
  if (existing != null) return existing;
  try {
    final engine = CronetEngine.build(
      cacheMode: CacheMode.memory,
      cacheMaxSize: 2 * 1024 * 1024,
      userAgent: sourceUserAgent,
      enableBrotli: true,
    );
    _sharedClient = CronetClient.fromCronetEngine(engine, closeEngine: true);
  } catch (_) {
    _sharedClient = http.Client();
  }
  return _sharedClient!;
}

/// Test hook: replace the HTTP client (normally Cronet) with a fake.
/// Set back to null to restore the real client. Mirrors
/// `ImageScraper.testClient` in lib/image_scraper.dart.
@visibleForTesting
set testSourceHttpClient(http.Client? client) => _sharedClient = client;

/// Connect + response-headers budget for [fetchText] (v1.4.8 — same
/// shape as the image fetcher's v1.4.4 budgets in
/// lib/image_scraper.dart). Headers are ~0.5 KB and arrive in well
/// under a second once the TCP connection is up; 30 s is already
/// generous for a server that is alive at all. A dead server fails
/// here instead of burning the attempt on the body timers below.
@visibleForTesting
Duration fetchTextConnectTimeout = const Duration(seconds: 30);

/// Total backstop for one [fetchText] call (v1.4.8). Only ever binds
/// while bytes ARE flowing — a stalled stream is caught by the
/// [fetchText] stall budget first. 15 minutes covers the reported
/// case many times over (a 62 KB chapter page needs ~69 s at
/// 0.9 KB/s, ~3.5 minutes at 0.3 KB/s; even a 300 KB listing at
/// 0.9 KB/s needs only ~5.5 minutes), while a truly dead connection
/// still errors instead of hanging forever.
@visibleForTesting
Duration fetchTextTotalTimeout = const Duration(minutes: 15);

/// GET [url] as text. Throws [HttpException] with the status on non-2xx.
/// Follows redirects (the http client does this by default).
///
/// STREAMED + ACTIVITY-BOUNDED (v1.4.8): the old version did one
/// `get()` with a single 40 s timeout on the WHOLE body, so a chapter
/// page could never load on the user's ~1 KB/s connection — Katana
/// chapter HTML is 62 KB and needs ~69 s at 0.9 KB/s, so a slow-but-
/// alive load was killed even while bytes were flowing, and "Retry"
/// just failed the same way again. The deadline now applies to
/// INACTIVITY, not to total time, following the shape v1.4.4
/// established for image fetching in lib/image_scraper.dart:
/// - connect + headers: [fetchTextConnectTimeout] (30 s).
/// - body stall: [timeout] (60 s with zero bytes). Bytes keep
///   arriving -> the download keeps going, however slow.
/// - one call: [fetchTextTotalTimeout] (15 min). Only binds while
///   bytes flow; a truly dead connection still errors instead of
///   hanging forever.
/// [timeout] keeps its name and position so every caller compiles
/// unchanged — only its meaning changed, from total time to stall
/// budget. No caller passes it today (all call sites use the
/// default), and the body is decoded exactly the way
/// `http.Response.body` decodes it (see [_decodeBody]), so no
/// caller sees a different string.
Future<String> fetchText(
  String url, {
  String? referer,
  String? cookie,
  Duration timeout = const Duration(seconds: 60),
}) async {
  final uri = Uri.parse(url);
  final headers = <String, String>{
    'User-Agent': sourceUserAgent,
    'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,'
        'image/webp,*/*;q=0.8',
    'Accept-Language': 'en-US,en;q=0.9',
    'Referer': referer ?? refererForUrl(url),
  };
  if (cookie != null && cookie.isNotEmpty) headers['Cookie'] = cookie;
  final request = http.Request('GET', uri)..headers.addAll(headers);
  final streamed =
      await sourceHttpClient.send(request).timeout(fetchTextConnectTimeout);
  if (streamed.statusCode < 200 || streamed.statusCode >= 300) {
    throw HttpException('HTTP ${streamed.statusCode} for $url', uri: uri);
  }
  final started = DateTime.now();
  final bytes = <int>[];
  await for (final chunk in streamed.stream.timeout(timeout)) {
    if (DateTime.now().difference(started) > fetchTextTotalTimeout) {
      throw TimeoutException(
          'fetchText exceeded $fetchTextTotalTimeout for $url',
          fetchTextTotalTimeout);
    }
    bytes.addAll(chunk);
  }
  return _decodeBody(bytes, streamed.headers);
}

/// Decode a response body exactly the way `http.Response.body` does:
/// the charset from the Content-Type header when present (utf8 for
/// application/json with no charset), latin1 otherwise. fetchText
/// used to return `res.body` off a `client.get()`, so the decoding
/// must not change with the switch to a streamed fetch.
String _decodeBody(List<int> bytes, Map<String, String> headers) {
  String? contentType;
  for (final entry in headers.entries) {
    if (entry.key.toLowerCase() == 'content-type') {
      contentType = entry.value;
      break;
    }
  }
  var charset = '';
  var isJson = false;
  if (contentType != null) {
    final parts = contentType.split(';');
    isJson = parts.first.trim().toLowerCase() == 'application/json';
    for (final part in parts.skip(1)) {
      final kv = part.split('=');
      if (kv.length == 2 && kv.first.trim().toLowerCase() == 'charset') {
        charset = kv.last.trim().replaceAll('"', '');
      }
    }
  }
  if (charset.isNotEmpty) {
    return (Encoding.getByName(charset) ?? latin1).decode(bytes);
  }
  return (isJson ? utf8 : latin1).decode(bytes);
}

/// GET [url] and decode the body as JSON. Throws on non-2xx / bad JSON.
Future<Map<String, dynamic>> fetchJson(
  String url, {
  String? referer,
  Duration timeout = const Duration(seconds: 40),
}) async {
  final text = await fetchText(url, referer: referer, timeout: timeout);
  final decoded = jsonDecode(text);
  if (decoded is Map<String, dynamic>) return decoded;
  throw FormatException('Expected a JSON object from $url');
}

/// Polite delay between paginated / sequential requests.
Future<void> politeDelay([int ms = 400]) =>
    Future<void>.delayed(Duration(milliseconds: ms));

// ---------------------------------------------------------------------------
// Title / genre / chapter cleaning (port of extractors.js + genres.js)
// ---------------------------------------------------------------------------

const _genericTitles = {
  'read manga online',
  'read manga',
  'manga online',
  'read manhwa online',
  'read manhua online',
  'manga',
  'manhwa',
  'manhua',
  'home',
  'homepage',
};

const _siteBrands = [
  'manganato',
  'manhuahot',
  'mangatown',
  'mangakatana',
  'manhwabuddy',
  'nhentai',
  'hentaifox',
  'hentai2read',
  'hentaidb',
  'mangahere',
];

/// Strip site brands / SEO junk from a raw title. Returns '' when the
/// result is a generic string (e.g. MangaTown's og:title).
///
/// Gallery titles carry bracketed metadata tags, not title words:
/// "[English] [Digital] [Decensored]" are stripped from the END of a
/// title (nhentai / HentaiFox display titles), so a gallery is listed
/// under its real title instead of its tag tail.
String stripTrailingBracketTags(String raw) {
  final t = raw.trim();
  if (t.isEmpty) return '';
  final stripped = t.replaceAll(RegExp(r'(\s*\[[^\]]*\])+$'), '').trim();
  return stripped.isEmpty ? t : stripped;
}

/// Display title for an nhentai.to gallery. The page h1 is
/// "JP title | EN title [English] [Digital] ..." — the English title
/// after the last ' | ' is the title readers recognise, with the
/// trailing bracketed metadata stripped. Without a ' | ', the h1 is
/// used as-is (minus trailing bracket tags).
String cleanGalleryTitle(String raw) {
  var t = raw.trim();
  if (t.contains('|')) {
    final after = t.split('|').last.trim();
    if (after.isNotEmpty) t = after;
  }
  return stripTrailingBracketTags(t);
}

String cleanTitle(String raw) {
  var t = decodeEntities(raw).replaceAll(RegExp(r'\s+'), ' ').trim();
  if (t.isEmpty) return '';
  if (_genericTitles.contains(t.toLowerCase())) return '';
  // MangaTown <title> form: "Read <T> Manga - Read <T> Online at ...".
  final readForm =
      RegExp(r'^Read\s+(.+?)\s+Manga\s*-', caseSensitive: false).firstMatch(t);
  if (readForm != null) t = readForm.group(1)!.trim();
  // Cut a trailing " | Brand" suffix (brand = short, few words).
  final pipe = t.split('|');
  if (pipe.length > 1) {
    final suffix = pipe.last.trim();
    if (suffix.isNotEmpty && suffix.split(RegExp(r'\s+')).length <= 2) {
      t = pipe.sublist(0, pipe.length - 1).join('|').trim();
    }
  }
  // Cut " - Read <T> ... Online Free" SEO middles.
  t = t.replaceAll(
    RegExp(r'\s+-\s+Read\s+.+?\s+Online\s+Free$', caseSensitive: false),
    '',
  );
  // Cut a trailing " - Brand" suffix for known brands.
  for (final b in _siteBrands) {
    t = t.replaceAll(
      RegExp('\\s+-\\s+$b(\\.com)?\$', caseSensitive: false),
      '',
    );
  }
  // Cut trailing " Manga Free" / " Manga Online Free" / " Manga Online".
  t = t.replaceAll(
    RegExp(r'\s+Manga\s+(Free|Online(\s+Free)?)$', caseSensitive: false),
    '',
  );
  t = t.replaceAll(RegExp(r'\s+-\s+Read\s+.+$', caseSensitive: false), '');
  t = t.trim();
  if (_genericTitles.contains(t.toLowerCase())) return '';
  return t;
}

/// Visible page heading first (cleanest on most sites), then og:title,
/// then <title> — each cleaned. When [titleTagOnly] is true (MangaTown:
/// og:title is literally "Read Manga Online"), only <title> is used.
String titleFrom(String html, {bool titleTagOnly = false}) {
  if (!titleTagOnly) {
    final h1 = RegExp(
      r'<h1[^>]*>([\s\S]*?)</h1>',
      caseSensitive: false,
    ).firstMatch(html);
    if (h1 != null) {
      final t = cleanTitle(h1.group(1)!);
      if (t.isNotEmpty) return t;
    }
    final og = cleanTitle(metaContent(html, 'og:title'));
    if (og.isNotEmpty) return og;
  }
  final tm = RegExp(
    r'<title[^>]*>([\s\S]*?)</title>',
    caseSensitive: false,
  ).firstMatch(html);
  return tm != null ? cleanTitle(tm.group(1)!) : '';
}

String coverFrom(String html) => metaContent(html, 'og:image');

/// Largest cover variant for a listing cover URL, for the home hero
/// banner (v1.4.8). The hero shows one cover ~358dp wide, so the
/// ~200-280px listing thumbnails the catalog returns are upscaled
/// ~3.5x in physical pixels and look blurry — the user asked why the
/// slider shows low-quality thumbnails "in anywhere".
///
/// Verified live 2026-11-10 (actual files downloaded + measured):
/// - ManhuaHot: the listing serves WordPress `-<w>x<h>` thumbs
///   (110x150 / 175x238); the full original exists at the same path
///   with the suffix stripped (pic_001.jpg measured 720x1346, and
///   the detail page's og:image IS that full file, 800px wide).
///   Stripping the suffix returns the full-size cover.
/// - HentaiFox: the listing serves `/thumb.jpg` (250x333); the same
///   gallery dir holds `/cover.jpg` (350x467). Swapping the filename
///   returns the larger cover.
/// - Everything else passes through UNCHANGED: the listing cover
///   already IS the largest available file — Manganato's thumb IS
///   its og:image (280x400), Katana's detail cover is the same file
///   as its listing cover (230x361), MangaTown's fmcdn ocover is
///   200x286, Buddy's uploads cover is 249x350. No larger variant
///   exists on those hosts, so no URL swap can help them — the hero
///   instead stops stretching them full-bleed (see home.dart
///   _heroSlide: blurred backdrop + portrait cover at near-native
///   size). Never returns a data: URI or an empty string for a
///   non-empty input; unknown hosts pass through untouched.
String heroCoverUrl(String url) {
  if (url.isEmpty) return url;
  Uri uri;
  try {
    uri = Uri.parse(url);
  } catch (_) {
    return url;
  }
  final host = uri.host.toLowerCase();
  // ManhuaHot: strip the WordPress size suffix ("-175x238",
  // "-110x150", "-350x476") to recover the full-size original.
  if (host.contains('manhuahot')) {
    final path = uri.path;
    final stripped =
        path.replaceFirst(RegExp(r'-\d+x\d+(?=\.[A-Za-z0-9]+$)'), '');
    if (stripped != path) return uri.replace(path: stripped).toString();
    return url;
  }
  // HentaiFox: /<id>/thumb.<ext> -> /<id>/cover.<ext>.
  if (host.contains('hentaifox')) {
    final path = uri.path;
    if (RegExp(r'/thumb\.(jpe?g|png|webp|avif)$', caseSensitive: false)
        .hasMatch(path)) {
      return uri
          .replace(
              path: path.replaceFirst(
                  RegExp(r'/thumb\.', caseSensitive: false), '/cover.'))
          .toString();
    }
    return url;
  }
  return url;
}

const _typeWords = {
  'manga',
  'manhua',
  'manhwa',
  'webtoon',
  'webtoons',
  'comic',
  'comics',
};

/// Strip count badges ("Ahegao 20282", "Action 27K", "Big Breasts
/// (62632)"), drop pure numbers and format words. "18+" survives.
String cleanGenreName(String raw) {
  var name = raw.trim().replaceAll(RegExp(r'\s+'), ' ');
  if (name.isEmpty) return '';
  name = name.replaceAll(RegExp(r'\s*\(\d[\d,]*\)$'), '');
  name = name.replaceAll(RegExp(r'\s+\d[\d,]*(?:\.\d+)?\s*[KM]?$'), '').trim();
  if (name.isEmpty) return '';
  if (RegExp(r'^\d+$').hasMatch(name)) return '';
  if (_typeWords.contains(name.toLowerCase())) return '';
  return name;
}

const _genreNameVariants = {
  'sci fi': 'Sci-Fi',
  'sci-fi': 'Sci-Fi',
  'scifi': 'Sci-Fi',
  '4 koma': '4-Koma',
  '4koma': '4-Koma',
  'slice of life': 'Slice of Life',
  'school life': 'School Life',
  'martial arts': 'Martial Arts',
  'shounen ai': 'Shounen Ai',
  'shoujo ai': 'Shoujo Ai',
  'super power': 'Super Power',
  'girl love': 'Girl Love',
  'boy love': 'Boy Love',
};

/// Canonical display form for one genre name.
String normalizeGenreName(String raw) {
  final cleaned =
      raw.trim().replaceAll('_', ' ').replaceAll(RegExp(r'\s+'), ' ');
  if (cleaned.isEmpty) return '';
  final variant = _genreNameVariants[cleaned.toLowerCase()];
  if (variant != null) return variant;
  return cleaned
      .split(' ')
      .map(
        (w) => w
            .split('-')
            .map((p) => p.isEmpty ? p : p[0].toUpperCase() + p.substring(1))
            .join('-'),
      )
      .join(' ');
}

String genreSlug(String name) => name
    .toLowerCase()
    .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
    .replaceAll(RegExp(r'^-+|-+$'), '');

/// "001" and "1" are the same chapter; "00" and "0" are the same chapter.
String normalizeChapterNumber(String raw) {
  final n = raw.trim();
  if (RegExp(r'^\d+$').hasMatch(n)) return '${int.parse(n)}';
  final dm = RegExp(r'^0*(\d+)\.(\d+)$').firstMatch(n);
  if (dm != null) {
    // Trim trailing zeros (v1.8.2): 30.50 and 30.5 are one chapter.
    final frac = dm.group(2)!.replaceAll(RegExp(r'0+$'), '');
    return frac.isEmpty ? dm.group(1)! : '${dm.group(1)}.$frac';
  }
  return n;
}

/// Chapter number parsed from a chapter id (v1.5.2, moved to common
/// in v1.7.4 so the home, detail and reader screens share one
/// parser). Covers every id shape the app meets: Manganato
/// `.../chapter-12`, `.5` chapters as `chapter-30-5`, ManhuaHot
/// `/chap-156/` and `/chap-71-5/` (71.5), Katana `/c300`, `ch-12` —
/// and a bare number (`12345`) is a legacy database key from the old
/// backend, not a chapter number, and must never be shown as one.
/// '' when the id carries no number — callers fall back to the
/// generic label.
///
/// The `/cNNN` form is anchored to the LAST path segment: a manga
/// slug can itself look like `c123`, and only the trailing segment
/// is the chapter marker.
String chapterNumberFromId(String id) {
  // Dashed .5 form first: `chapter-30-5` is chapter 30.5, and the
  // plain `chapter-` pattern below would otherwise read it as 30.
  final dash = RegExp(r'chapter-(\d+)-(\d+)(?:[/?#]|$)', caseSensitive: false)
      .firstMatch(id);
  if (dash != null) {
    return normalizeChapterNumber('${dash.group(1)}.${dash.group(2)}');
  }
  // Same dash form for ManhuaHot ids: `chap-71-5` is chapter 71.5
  // (v1.7.5 — detail() now stores "71.5", and without this the
  // home/detail/reader screens re-derived "71" from the id, so the
  // .5 chapter displayed as a duplicate of chapter 71).
  final chapDash = RegExp(r'chap-(\d+)-(\d+)(?:[/?#]|$)', caseSensitive: false)
      .firstMatch(id);
  if (chapDash != null) {
    return normalizeChapterNumber('${chapDash.group(1)}.${chapDash.group(2)}');
  }
  for (final re in [
    RegExp(r'chapter-?(\d+(?:\.\d+)?)', caseSensitive: false),
    RegExp(r'chap-?(\d+(?:\.\d+)?)', caseSensitive: false),
    RegExp(r'\bch-?(\d+(?:\.\d+)?)', caseSensitive: false),
  ]) {
    final m = re.firstMatch(id);
    if (m != null) return normalizeChapterNumber(m.group(1)!);
  }
  final c = RegExp(r'/c(\d+(?:\.\d+)?)(?:/)?(?:[?#]|$)', caseSensitive: false)
      .firstMatch(id);
  if (c != null) return normalizeChapterNumber(c.group(1)!);
  return '';
}

/// Strip upload dates from chapter link text; a bare "C.NNN" becomes
/// "Chapter NNN".
String cleanChapterTitle(String text, String number) {
  var t = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  t = t.replaceAll(
    RegExp(
      r'\s+(Today|Yesterday|Jan(?:uary)?|Feb(?:ruary)?|Mar(?:ch)?|Apr(?:il)?'
      r'|May|Jun(?:e)?|Jul(?:y)?|Aug(?:ust)?|Sep(?:t(?:ember)?)?|Oct(?:ober)?'
      r'|Nov(?:ember)?|Dec(?:ember)?)\b.*$',
      caseSensitive: false,
    ),
    '',
  );
  t = t.replaceAll(RegExp(r'\s+\d{1,2},\s*\d{4}.*$'), '').trim();
  final bare = RegExp(r'^C\.?\s*([\d.]+)$', caseSensitive: false).firstMatch(t);
  if (bare != null) {
    return 'Chapter ${normalizeChapterNumber(bare.group(1)!)}';
  }
  if (t.isEmpty) return 'Chapter ${normalizeChapterNumber(number)}';
  return t.length > 120 ? t.substring(0, 120) : t;
}

String cleanStatus(String raw) {
  final s = raw.trim().replaceAll(RegExp(r'\s+'), ' ');
  // Prefix match, not exact match: labelledText can return the status
  // plus the next label's first word ("Completed Last" from MangaNato's
  // "Status: Completed / Last updated: ...", "Completed Rank: 2th" from
  // MangaTown's "Status: Completed / Rank: 2th"). The status word itself
  // is always first.
  if (RegExp(r'^completed?', caseSensitive: false).hasMatch(s)) {
    return 'Completed';
  }
  if (RegExp(r'^ongoing', caseSensitive: false).hasMatch(s)) {
    return 'Ongoing';
  }
  if (RegExp(r'^hiatus', caseSensitive: false).hasMatch(s)) return 'Hiatus';
  if (RegExp(r'^dropped', caseSensitive: false).hasMatch(s)) return 'Dropped';
  if (RegExp(r'^on[\s-]?hold', caseSensitive: false).hasMatch(s)) {
    return 'On Hold';
  }
  if (RegExp(r'^paused', caseSensitive: false).hasMatch(s)) return 'Paused';
  if (RegExp(r'^cancelled', caseSensitive: false).hasMatch(s)) {
    return 'Cancelled';
  }
  // Unknown stays unknown (v1.8.7): defaulting to 'Ongoing' made
  // status filtering dishonest — a dedicated completed listing's
  // cards (no per-card status) looked explicitly ongoing, and
  // markCompleted then blindly retagged everything, including
  // genuinely ongoing series when a listing ignored its filter.
  return '';
}

const _genreTaxonomy = [
  'martial arts',
  'slice of life',
  'science fiction',
  'sci-fi',
  'action',
  'adventure',
  'comedy',
  'drama',
  'fantasy',
  'horror',
  'romance',
  'mystery',
  'thriller',
  'supernatural',
  'psychological',
  'historical',
  'school life',
  'sports',
  'tragedy',
  'seinen',
  'shoujo',
  'shounen',
  'josei',
  'ecchi',
  'smut',
  'mature',
  'adult',
  'hentai',
  'erotica',
  'yaoi',
  'yuri',
  'mecha',
  'music',
  'game',
  'demons',
  'magic',
  'vampire',
  'military',
  'police',
  'samurai',
  'super power',
  'space',
  'parody',
  'doujinshi',
];

/// Genres from the de-tagged detail text, scoped to the window between a
/// "Genres" label and the next section label. Link-based extraction
/// over-collects (site nav/footer genre clouds), so the window +
/// taxonomy segmentation is used instead.
List<String> genresFromText(String html) {
  final plain = html
      .replaceAll(
          RegExp(r'<script\b[^>]*>[\s\S]*?</script>', caseSensitive: false),
          ' ')
      .replaceAll(
          RegExp(r'<style\b[^>]*>[\s\S]*?</style>', caseSensitive: false), ' ')
      .replaceAll(RegExp(r'<[^>]+>'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ');
  final m = RegExp(
    r'(?:Genres?)(?:\(s\))?\s*[:\-]?\s+(.{1,300}?)\s+'
    r'(?:Type|Release|Status|Author|Artist|Alternative|Bookmark|Share|'
    r'Rating|Views|Updated|Chapters?|Tags?|Demographic|Summary)\b',
    caseSensitive: false,
  ).firstMatch(plain);
  if (m == null) return [];
  final blob = m.group(1)!;
  final parts = blob
      .split(RegExp(r'[/,|]'))
      .map((p) => p.trim())
      .where((p) => p.isNotEmpty)
      .toList();
  if (parts.length > 1) {
    final out = <String>{};
    for (final p in parts) {
      final name = cleanGenreName(p);
      if (name.isEmpty) continue;
      out.add(normalizeGenreName(name));
    }
    return out.toList();
  }
  final tax = [..._genreTaxonomy]..sort((a, b) => b.length.compareTo(a.length));
  final found = <String>[];
  var rest = blob.toLowerCase();
  var i = 0;
  while (i < rest.length) {
    while (i < rest.length && !RegExp(r'[a-z]').hasMatch(rest[i])) {
      i += 1;
    }
    String? matched;
    for (final t in tax) {
      if (rest.startsWith(t, i)) {
        matched = t;
        break;
      }
    }
    if (matched != null) {
      found.add(normalizeGenreName(matched));
      i += matched.length;
    } else {
      final w = RegExp(r'^[a-z]+').firstMatch(rest.substring(i));
      i += w != null ? w.group(0)!.length : 1;
    }
  }
  return found.toSet().toList();
}

/// Text after a "Label:" marker on a detail page, read from de-tagged
/// text only (never raw HTML, where attribute names and comment-plugin
/// markup leak in). Returns '' when absent or junk.
String labelledText(String html, String label) {
  final plain = html
      .replaceAll(
          RegExp(r'<script\b[^>]*>[\s\S]*?</script>', caseSensitive: false),
          ' ')
      .replaceAll(
          RegExp(r'<style\b[^>]*>[\s\S]*?</style>', caseSensitive: false), ' ')
      .replaceAll(RegExp(r'<[^>]+>'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ');
  final labelPat =
      label == 'Author' ? r'Author(?:\(s\))?' : '$label(?:\\(s\\))?';
  const nextLabel =
      r'Genres?|Type|Release|Status|Authors?|Artist|Alternative|Bookmark|'
      r'Share|Rating|Views|Last\s+updated|Updated|Rank|Chapters?|Tags?|'
      r'Demographic|Summary|Description|Synopsis|Language';
  final re = RegExp(
    '\\b$labelPat\\s*:?\\s*([\\s\\S]{1,80}?)\\s*(?:\\b(?:$nextLabel)\\b|\$)',
    caseSensitive: false,
  );
  final m = re.firstMatch(plain);
  if (m == null) return '';
  final value = decodeEntities(m.group(1)!).trim();
  if (value.isEmpty) return '';
  if (RegExp(r'^[.#-]').hasMatch(value)) return '';
  if (value.contains('{') ||
      value.contains('}') ||
      value.contains('"') ||
      value.contains('=') ||
      value.contains('>')) {
    return '';
  }
  if (RegExp(r':\s*#[0-9a-f]{3,8}', caseSensitive: false).hasMatch(value)) {
    return '';
  }
  if (RegExp(r'^\(s\):?$', caseSensitive: false).hasMatch(value)) return '';
  if (RegExp(r'\bwpd[-_]?com', caseSensitive: false).hasMatch(value) ||
      RegExp(r'\bwpd[-_]?comment', caseSensitive: false).hasMatch(value)) {
    return '';
  }
  if (RegExp(r'\bcomments?\b', caseSensitive: false).hasMatch(value)) {
    return '';
  }
  return value;
}

/// Synopsis: MangaTown's full summary in <span id="show"> first, then the
/// window between a Summary/Synopsis heading and the next metadata label,
/// then og:description.
String descriptionFrom(String html) {
  final show = RegExp(
    r'<span id="show"[^>]*>([\s\S]*?)</span>',
    caseSensitive: false,
  ).firstMatch(html);
  if (show != null) {
    final t = decodeEntities(show.group(1)!.replaceAll(RegExp(r'<[^>]+>'), ' '))
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim()
        .replaceAll(RegExp(r'\s*HIDE\s*$', caseSensitive: false), '')
        .trim();
    if (t.length >= 30) return t.length > 2000 ? t.substring(0, 2000) : t;
  }
  final plain = html
      .replaceAll(
          RegExp(r'<script\b[^>]*>[\s\S]*?</script>', caseSensitive: false),
          ' ')
      .replaceAll(
          RegExp(r'<style\b[^>]*>[\s\S]*?</style>', caseSensitive: false), ' ')
      .replaceAll(RegExp(r'<[^>]+>'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ');
  final win = RegExp(
    r'(?:Summary|Synopsis|Description)\s*:?\s*([\s\S]{30,4000}?)\s+'
    r'(?:Status|Authors?|Artist|Genres?|Type|Chapters?|Alternative|Updated|'
    r'Rating|Share|Views|Release|Language|Demographic|Bookmark)\b',
    caseSensitive: false,
  ).firstMatch(plain);
  if (win != null) {
    final body = decodeEntities(win.group(1)!).trim();
    if (body.isNotEmpty) return body;
  }
  return metaContent(html, 'og:description')
      .replaceAll(
        RegExp(r'^\s*(Summary|Synopsis|Description)\s*:\s*',
            caseSensitive: false),
        '',
      )
      .trim();
}

/// Image URLs from a page: data-src first (lazy pages), then lazy-src
/// (MangaKatana's lazy attribute — live 2026-11-10: the homepage and
/// search pages serve 35/73 and 35/41 covers as `lazy-src` only), then
/// src.
/// NOTE: the src regex is LAZY ([^>]+?) — a greedy match captures the
/// onerror placeholder URL instead of the real src on Mangatown covers.
/// It also matches inside `lazy-src="..."` (the `[^>]+?` span eats the
/// `lazy-` prefix), which is why lazy-src covers resolved at all
/// before this change — but only by accident, and a tag carrying BOTH
/// a placeholder src and a real lazy-src would have returned the
/// placeholder. The explicit lazy-src pass below makes the priority
/// real: lazy URL first, src last.
List<String> pageImages(
  String html, {
  RegExp? excludeRe,
}) {
  final exclude = excludeRe ??
      RegExp(r'logo|loading|widget|avatar|icon', caseSensitive: false);
  final urls = <String>[];
  final seen = <String>{};
  void push(String u) {
    final url = u.trim();
    if (url.isEmpty || exclude.hasMatch(url)) return;
    if (seen.contains(url)) return;
    seen.add(url);
    urls.add(url);
  }

  for (final m in RegExp(r'''data-src=["']([^"']+)["']''', caseSensitive: false)
      .allMatches(html)) {
    push(m.group(1)!);
  }
  for (final m in RegExp(r'''lazy-src=["']([^"']+)["']''', caseSensitive: false)
      .allMatches(html)) {
    push(m.group(1)!);
  }
  for (final m
      in RegExp(r'''<img[^>]+?src=["']([^"']+)["']''', caseSensitive: false)
          .allMatches(html)) {
    push(m.group(1)!);
  }
  return urls;
}

/// All <a href> links whose href matches [hrefRe], in document order,
/// deduped by url. Hrefs are returned as found (relative or absolute).
/// [text] is the link's VISIBLE text (tags stripped): gallery tag links
/// carry `<span class="name">big breasts</span><span
/// class="count">245470</span>` inside the anchor, and returning that raw
/// HTML as the "genre name" produced garbage genres.
List<({String url, String text})> anchorLinks(String html, RegExp hrefRe) {
  final out = <({String url, String text})>[];
  final seen = <String>{};
  final re = RegExp(
    r'''<a[^>]+href=["']([^"']+)["'][^>]*>([\s\S]*?)</a>''',
    caseSensitive: false,
  );
  for (final m in re.allMatches(html)) {
    final url = m.group(1)!.trim();
    if (!hrefRe.hasMatch(url)) continue;
    if (seen.contains(url)) continue;
    seen.add(url);
    out.add((url: url, text: stripTags(m.group(2)!)));
  }
  return out;
}

/// All <a> links whose URL path matches [pathRe], as absolute URLs.
List<({String url, String text})> anchorLinksByPath(
  String html,
  String origin,
  RegExp pathRe,
) {
  final out = <({String url, String text})>[];
  final seen = <String>{};
  final re = RegExp(
    r'''<a[^>]+href=["']([^"']+)["'][^>]*>([\s\S]*?)</a>''',
    caseSensitive: false,
  );
  for (final m in re.allMatches(html)) {
    String pathname;
    try {
      pathname = Uri.parse(resolveUrl(origin, m.group(1)!)).path;
    } catch (_) {
      continue;
    }
    if (!pathRe.hasMatch(pathname)) continue;
    final url = resolveUrl(origin, m.group(1)!);
    if (seen.contains(url)) continue;
    seen.add(url);
    out.add((url: url, text: stripTags(m.group(2)!)));
  }
  return out;
}

// ---------------------------------------------------------------------------
// Manga construction + list-item parsing
// ---------------------------------------------------------------------------

/// Slug part of a detail URL (last meaningful path segment).
String slugFromDetailUrl(String source, String detailUrl) {
  try {
    final parts = Uri.parse(detailUrl)
        .path
        .split('/')
        .where((p) => p.isNotEmpty)
        .toList();
    if (source == 'manganato' ||
        source == 'manhuahot' ||
        source == 'mangatown') {
      return parts.length >= 2 ? parts[1] : (parts.isEmpty ? '' : parts.last);
    }
    if (source == 'nhentai-to' || source == 'hentaifox') {
      final m = RegExp(r'/(?:g|gallery)/(\d+)').firstMatch(detailUrl);
      if (m != null) return 'g-${m.group(1)}';
    }
    if (source == 'hentaidb') {
      return parts.isEmpty ? '' : parts.last;
    }
    if (source.startsWith('fwn-') ||
        source == 'novelfull' ||
        source == 'novelweb') {
      // Novel detail URLs: /{slug}.html, /free-novel/{slug},
      // /novel/{slug}, /{slug} — slug is the last segment sans .html.
      return parts.isEmpty
          ? ''
          : parts.last.replaceAll(RegExp(r'\.html$'), '');
    }
    return parts.isEmpty ? '' : parts.last;
  } catch (_) {
    return '';
  }
}

/// Build a [Manga] for a detail page. `source` is the source key
/// ('katana', 'buddy', 'manganato', 'manhuahot', 'mangatown',
/// 'nhentai-to', 'hentaifox', 'hentaidb').
Manga makeManga({
  required String source,
  required String sourceUrl,
  required String title,
  String coverUrl = '',
  String status = '',
  String type = 'Manga',
  bool isAdult = false,
  List<String> genres = const [],
  String? latestChapter,
  int? chapterCount,
  String? updatedAt,
  String? lastChapterAt,
  int views = 0,
  double? avgRating,
  int? followsCount,
}) {
  final slug = slugFromDetailUrl(source, sourceUrl);
  return Manga(
    id: '$source--$slug',
    slug: slug,
    title: title.isEmpty ? 'Untitled' : title,
    coverUrl: coverUrl,
    status: status,
    type: type,
    isAdult: isAdult,
    latestChapter: latestChapter,
    chapterCount: chapterCount,
    updatedAt: updatedAt,
    lastChapterAt: lastChapterAt,
    views: views,
    avgRating: avgRating,
    followsCount: followsCount,
    source: source,
    sourceUrl: sourceUrl,
    genres: genres,
  );
}

/// One entry parsed from a listing page (latest / popular / search).
/// [status] / [genres] are filled from the card body when the listing
/// shows them (Katana cards do); otherwise status stays '' (unknown,
/// v1.8.7 — never a fake 'Ongoing') and genres [].
/// [latestChapter] is the latest chapter number as shown on the
/// listing card (e.g. '42'), null when the listing doesn't publish
/// one — only Katana (/latest rows link /cNNN chapter URLs; live
/// 2026-11-11: "Update chapter 140") and Manganato (cards show
/// "Chapter N" right after the title; live 2026-11-11: "Chapter 195")
/// publish it, so other sources stay null and their cards keep
/// showing the status text.
class ListItem {
  final String url;
  final String title;
  final String coverUrl;
  final String status;
  final List<String> genres;
  final String? latestChapter;
  const ListItem({
    required this.url,
    required this.title,
    this.coverUrl = '',
    this.status = '',
    this.genres = const [],
    this.latestChapter,
  });
}

final _imgSrcRe = RegExp(
  r'''<img[^>]+?src=["']([^"']+)["']''',
  caseSensitive: false,
);
final _imgLazySrcRe = RegExp(
  r'''lazy-src=["']([^"']+)["']''',
  caseSensitive: false,
);
final _imgAltRe = RegExp(
  r'''<img[^>]+?alt=["']([^"']+)["']''',
  caseSensitive: false,
);
final _junkImgRe = RegExp(r'logo|loading|widget|avatar|icon|static|default_',
    caseSensitive: false);
final _imgTagRe = RegExp(r'<img[^>]*>', caseSensitive: false);
final _imgDataSrcRe = RegExp(
  r'''data-src=["']([^"']+)["']''',
  caseSensitive: false,
);

/// Real image URL from one <img> tag.
///
/// Lazy-loaded listings carry the real URL in data-src (HentaiFox,
/// live 2026-11-09) or `lazy-src` (MangaKatana, live 2026-11-10: the
/// homepage serves 35/73 covers and search pages 35/41 as
/// `lazy-src`-only) and a `data:image/svg+xml,...` placeholder — or
/// no src at all — in src. The old src-only read stored the
/// placeholder as the cover, and the image loader cannot fetch a
/// data: URI, so EVERY such cover showed the fallback tile (the
/// HentaiFox "Summer Slurp" case in v1.4.7). Prefer data-src, then
/// lazy-src, then src; never return a data: URI.
///
/// NOTE: the src regex below would ALSO match inside `lazy-src="..."`
/// (its lazy `[^>]+?` span eats the `lazy-` prefix), so lazy-src
/// covers happened to resolve before the explicit step existed — but
/// a tag carrying BOTH a placeholder src and a real lazy-src returned
/// the placeholder. The explicit lazy-src step makes the priority
/// real instead of accidental. Public so detail parsers (Katana's
/// cover div) share the exact same priority instead of re-implementing
/// a src-only read.
String? imgUrlFromTag(String imgTag) {
  for (final re in [_imgDataSrcRe, _imgLazySrcRe]) {
    final lazy = re.firstMatch(imgTag);
    if (lazy != null) {
      final u = lazy.group(1)!.trim();
      if (u.isNotEmpty && !u.toLowerCase().startsWith('data:')) return u;
    }
  }
  final src = _imgSrcRe.firstMatch(imgTag);
  if (src != null) {
    final u = src.group(1)!.trim();
    if (u.isNotEmpty && !u.toLowerCase().startsWith('data:')) return u;
  }
  return null;
}

/// Image URLs from the <img> tags in [html], in document order, with
/// junk images dropped. One URL per tag: a lazy tag yields its data-src,
/// never its placeholder src.
List<String> _imgUrls(String html) {
  final urls = <String>[];
  for (final m in _imgTagRe.allMatches(html)) {
    final u = imgUrlFromTag(m.group(0)!);
    if (u != null && !_junkImgRe.hasMatch(u)) urls.add(u);
  }
  return urls;
}

/// A cover <img> alt that is a placeholder, not a title: MangaKatana
/// covers use the literal alt "[Cover]"; filenames / URLs are not
/// titles either. Such an alt must never become the listing title.
bool _isPlaceholderAlt(String alt) {
  final a = alt.trim().toLowerCase();
  if (a.isEmpty) return true;
  const placeholders = {
    '[cover]',
    'cover',
    'cover image',
    'manga cover',
    'thumbnail',
    'poster',
    'image',
    'photo',
  };
  if (placeholders.contains(a)) return true;
  if (a.startsWith('http://') || a.startsWith('https://')) return true;
  if (RegExp(r'\.(jpe?g|png|webp|gif|avif)$').hasMatch(a)) return true;
  return false;
}

/// Status word inside a listing card body (Katana shows it per card).
/// First match wins; normalised to 'Completed' / 'Ongoing' / 'Hiatus'.
final _cardStatusRe = RegExp(
  r'\b(completed|ongoing|hiatus)\b',
  caseSensitive: false,
);

/// Genre links inside a listing card body (Katana links each genre).
final _cardGenreLinkRe = RegExp(
  r'''<a[^>]+href=[\"'][^\"']*genre[^\"']*[\"'][^>]*>([\s\S]*?)</a>''',
  caseSensitive: false,
);

String _normCardStatus(String raw) {
  final s = raw.trim().toLowerCase();
  if (s == 'completed') return 'Completed';
  if (s == 'hiatus') return 'Hiatus';
  return 'Ongoing';
}

/// Latest chapter number from a listing card body, or null.
///
/// ONLY the two shapes verified against real listing HTML are read
/// (v1.5.2 sequenced, item 1) — everything else stays null, and the
/// card keeps showing the status text:
///
/// - Katana (mangakatana.com): /latest rows link each new chapter as
///   `/manga/<slug>/cNNN` (katana.dart's _listing comment; the
///   detail parser reads the same shape). A row can list several new
///   chapters ("Update chapter 65.1, 65.2", live 2026-11-11), in
///   ascending order, so the LATEST is the highest number, not the
///   first — take the max. When no chapter href is present, fall
///   back to the "Update chapter N" text in the same window, again
///   taking the max of the comma-separated list.
/// - Manganato (manganato.gg): each card links its latest chapter
///   right after the title ("Chapter 195", "Chapter 7.1", live
///   2026-11-11), so the FIRST "Chapter N" in the window is the
///   card's own — a synopsis further down can mention chapters, but
///   never before the chapter link.
///
/// [window] is the raw HTML just after the title anchor, capped by
/// the caller so a neighbouring card's chapter cannot bleed in.
/// Numbers are normalised ("007" -> "7", "30.5" stays "30.5") via
/// [normalizeChapterNumber], the same normaliser the detail parsers
/// use — so a listing number and a detail number for the same
/// chapter always compare equal.
String? _cardLatestChapter(String window, String origin) {
  final host = Uri.tryParse(origin)?.host.toLowerCase() ?? '';
  if (host.contains('mangakatana.com')) {
    String? best;
    for (final m in RegExp(r'/c(\d+(?:\.\d+)?)', caseSensitive: false)
        .allMatches(window)) {
      final n = normalizeChapterNumber(m.group(1)!);
      if (best == null || compareChapterNumbers(n, best) > 0) best = n;
    }
    if (best != null) return best;
    // "Update chapter 65.1, 65.2" — the number list after the word
    // "chapter" is comma-separated; take the max of the whole list.
    final text = RegExp(r'chapter\s+([\d.,\s]+)', caseSensitive: false)
        .firstMatch(stripTags(window));
    if (text != null) {
      for (final m in RegExp(r'(\d+(?:\.\d+)?)').allMatches(text.group(1)!)) {
        final n = normalizeChapterNumber(m.group(1)!);
        if (best == null || compareChapterNumbers(n, best) > 0) best = n;
      }
    }
    return best;
  }
  if (host.contains('manganato.gg')) {
    final m = RegExp(r'chapter\s+(\d+(?:\.\d+)?)', caseSensitive: false)
        .firstMatch(stripTags(window));
    if (m != null) return normalizeChapterNumber(m.group(1)!);
    return null;
  }
  return null;
}

/// Re-tag listing items as Completed. Used by sources whose dedicated
/// completed listing page itself carries no per-card status: only
/// items with UNKNOWN status ('') are retagged. An item whose card
/// explicitly says Ongoing/Hiatus/etc. keeps its real status
/// (v1.8.7) — if the listing ignored its completed filter and
/// served the latest archive, those ongoing series must not be
/// relabelled Completed; the catalog's completed filter drops them
/// and backfills from deeper pages. Latest chapter carried through.
List<ListItem> markCompleted(List<ListItem> items) => items
    .map(
      (it) => it.status.isNotEmpty
          ? it
          : ListItem(
              url: it.url,
              title: it.title,
              coverUrl: it.coverUrl,
              status: 'Completed',
              genres: it.genres,
              latestChapter: it.latestChapter,
            ),
    )
    .toList();

String? _coverNear(String html, int anchorStart, int anchorEnd) {
  // 1. An image inside the anchor itself (Katana cover <picture>).
  final inner = html.substring(anchorStart, anchorEnd);
  final inImgs = _imgUrls(inner);
  if (inImgs.isNotEmpty) return inImgs.first;
  // 2. Nearest image BEFORE the anchor (MangaNato carousel, Buddy cards).
  final beforeStart = anchorStart - 2000 < 0 ? 0 : anchorStart - 2000;
  final before = html.substring(beforeStart, anchorStart);
  final beforeImgs = _imgUrls(before);
  if (beforeImgs.isNotEmpty) return beforeImgs.last;
  // 3. First image AFTER the anchor.
  final afterEnd =
      anchorEnd + 2000 > html.length ? html.length : anchorEnd + 2000;
  final after = html.substring(anchorEnd, afterEnd);
  final afterImgs = _imgUrls(after);
  if (afterImgs.isNotEmpty) return afterImgs.first;
  return null;
}

/// Parse listing entries: every anchor whose path matches [detailPath]
/// becomes one [ListItem] with title (anchor text, else nearby img alt)
/// and cover (nearest image around the anchor).
///
/// COVER RULE (v1.4.3, duplicate-cover fix): an <img> wrapped by an
/// anchor to a title's own detail URL IS that title's cover and wins
/// over the positional [_coverNear] heuristic. MangaTown's homepage
/// banner lists the title link BEFORE the cover image, so _coverNear's
/// "nearest image BEFORE the anchor" step returned the PREVIOUS
/// slide's image for every banner title after the first — Golden
/// Kamui showed Koi wa Amaagari's pink umbrella cover and Cardcaptor
/// Sakura showed Golden Kamui's blue soldier cover (user screenshot
/// 2026-11-09). The same-URL anchor is exact, not positional, so it
/// cannot cross a card boundary; _coverNear stays the fallback for
/// listings whose cover is not wrapped in a same-URL anchor.
List<ListItem> parseListItems(
  String html,
  String origin,
  RegExp detailPath,
) {
  final items = <ListItem>[];
  final seen = <String>{};
  final re = RegExp(
    r'''<a[^>]+href=["']([^"']+)["'][^>]*>([\s\S]*?)</a>''',
    caseSensitive: false,
  );
  final anchors = re.allMatches(html).toList();
  // Pre-pass: cover image wrapped by an anchor to the title's own URL.
  final coverByUrl = <String, String>{};
  for (final m in anchors) {
    final rawHref = m.group(1)!.trim();
    String pathname;
    try {
      pathname = Uri.parse(resolveUrl(origin, rawHref)).path;
    } catch (_) {
      continue;
    }
    if (!detailPath.hasMatch(pathname)) continue;
    final inImgs = _imgUrls(m.group(2)!);
    if (inImgs.isNotEmpty) {
      coverByUrl.putIfAbsent(resolveUrl(origin, rawHref), () => inImgs.first);
    }
  }
  // Indexed loop (not for-in): the chapter window below needs the
  // NEXT anchor — the card ends where the next card's anchor begins.
  for (var ai = 0; ai < anchors.length; ai++) {
    final m = anchors[ai];
    final rawHref = m.group(1)!.trim();
    String pathname;
    try {
      pathname = Uri.parse(resolveUrl(origin, rawHref)).path;
    } catch (_) {
      continue;
    }
    if (!detailPath.hasMatch(pathname)) continue;
    final url = resolveUrl(origin, rawHref);
    if (seen.contains(url)) continue;
    seen.add(url);
    // Title, in order of trust:
    // 1. the anchor's own visible text (the real title on every source);
    // 2. the same URL linked again nearby with real text — Katana and
    //    HentaiFox cards link the COVER first (an anchor wrapping only
    //    an <img>) and the title second, under the identical URL;
    // 3. a nearby <img> alt attribute, ONLY when it looks like a title.
    //    Never trust the alt first: MangaKatana covers carry the literal
    //    alt "[Cover]", which used to become the title of EVERY Katana
    //    listing item (Fairy Tail listed as "[Cover]", unfindable by
    //    exact title, and _detailByTitle then fell through to the first
    //    search hit — which could be an adult gallery of the same name).
    var title = cleanTitle(stripTags(m.group(2)!));
    if (title.isEmpty) {
      final after = html.substring(
        m.end,
        m.end + 1200 > html.length ? html.length : m.end + 1200,
      );
      final again = RegExp(
        '<a[^>]+href=["\']${RegExp.escape(rawHref)}["\'][^>]*>([\\s\\S]*?)</a>',
        caseSensitive: false,
      ).firstMatch(after);
      if (again != null) title = cleanTitle(stripTags(again.group(1)!));
    }
    if (title.isEmpty) {
      final alt = _imgAltRe.firstMatch(m.group(2)!);
      if (alt != null) {
        final altTitle = cleanTitle(alt.group(1)!);
        if (!_isPlaceholderAlt(altTitle)) title = altTitle;
      }
    }
    if (title.isEmpty) continue;
    // Same-URL wrapped cover first (exact); _coverNear is the fallback.
    final cover = coverByUrl[url] ?? _coverNear(html, m.start, m.end);
    // Status + genres from the card body after the anchor (Katana
    // cards carry both; most other listings carry neither, in which
    // case the defaults stand). Window is capped so a neighbouring
    // card's meta cannot bleed in.
    var status = '';
    var genres = <String>[];
    final cardEnd = m.end + 1800 > html.length ? html.length : m.end + 1800;
    final card = html.substring(m.end, cardEnd);
    final statusMatch = _cardStatusRe.firstMatch(card);
    if (statusMatch != null) status = _normCardStatus(statusMatch.group(1)!);
    final seenGenres = <String>{};
    for (final g in _cardGenreLinkRe.allMatches(card)) {
      final name = normalizeGenreName(stripTags(g.group(1)!));
      if (name.isEmpty || name.length > 30) continue;
      final lower = name.toLowerCase();
      if (lower == 'genre' || lower == 'genres' || lower == 'all genres') {
        continue;
      }
      if (seenGenres.add(lower)) genres.add(name);
      if (genres.length >= 8) break;
    }
    // Latest chapter, from the card body (Katana / Manganato only —
    // see _cardLatestChapter). The window ends at the NEXT card's
    // first anchor (a different detail URL — same-URL title anchors
    // and chapter links are skipped), so a neighbouring card's
    // chapter can never bleed in when this card publishes none; it
    // is also capped at 1000 chars. Without the cap a compact row
    // could hand its neighbour's higher chapter number to this
    // title (a ch-48 title showing "Ch. 300" from the next row).
    var chapterEnd = m.end + 1000 > html.length ? html.length : m.end + 1000;
    for (var j = ai + 1; j < anchors.length; j++) {
      String nextPath;
      try {
        nextPath =
            Uri.parse(resolveUrl(origin, anchors[j].group(1)!.trim())).path;
      } catch (_) {
        continue;
      }
      if (!detailPath.hasMatch(nextPath)) continue;
      if (resolveUrl(origin, anchors[j].group(1)!.trim()) == url) continue;
      if (anchors[j].start < chapterEnd) chapterEnd = anchors[j].start;
      break;
    }
    final latestChapter =
        _cardLatestChapter(html.substring(m.end, chapterEnd), origin);
    items.add(
      ListItem(
        url: url,
        title: title,
        coverUrl: cover != null ? resolveUrl(origin, cover) : '',
        status: status,
        genres: genres,
        latestChapter: latestChapter,
      ),
    );
  }
  return items;
}

// ---------------------------------------------------------------------------
// Source interface
// ---------------------------------------------------------------------------

/// One source site. Implementations live in lib/sources/<source>.dart.
/// Adult is decided by SOURCE ONLY: the four adult sources
/// (nhentai-to, hentaifox, hentaidb, buddy) are adult by construction;
/// the four safe sources never return adult titles.
abstract class SourceClient {
  /// Source key: 'katana', 'buddy', 'manganato', 'manhuahot', 'mangatown',
  /// 'nhentai-to', 'hentaifox', 'hentaidb'.
  String get key;

  String get origin;

  bool get isAdult;

  /// Default type label for titles from this source.
  String get defaultType;

  /// Detail-page URLs on a "latest updates" listing. [page] is 1-based.
  Future<List<ListItem>> latest({int page = 1});

  /// Detail-page URLs on the source's popular / hot listing.
  Future<List<ListItem>> popular();

  /// Detail-page URLs for COMPLETED titles only. [page] is 1-based.
  /// Default: filter the latest listing by the card status carried on
  /// [ListItem] (works where listings show it, e.g. Katana). Sources
  /// with a dedicated completed listing override this.
  Future<List<ListItem>> completed({int page = 1}) async {
    final items = await latest(page: page);
    return items.where((it) => it.status.toLowerCase() == 'completed').toList();
  }

  /// Detail-page URLs for a search. [page] is 1-based.
  Future<List<ListItem>> search(String q, {int page = 1});

  /// Detail-page URLs for a genre/tag listing. [page] is 1-based.
  /// [genre] is the source's own genre slug (e.g. 'action').
  Future<List<ListItem>> browseGenre(String genre, {int page = 1});

  /// The source's genre/tag index.
  Future<List<Genre>> genreList();

  /// Full detail (metadata + chapter list) for a detail-page URL.
  Future<MangaDetail> detail(String detailUrl);

  /// Ordered page-image URLs for a chapter. [chapterUrl] is the chapter
  /// page URL (Chapter.id); [mangaUrl] is the title's detail URL, used
  /// by gallery sources to re-read the page count.
  Future<List<String>> chapterPages(String chapterUrl, String mangaUrl);
}

/// Detect the source key from a detail/chapter URL, or '' when unknown.
String detectSourceKey(String url) {
  final u = url.toLowerCase();
  if (u.contains('mangakatana.com')) return 'katana';
  if (u.contains('manhwabuddy.com')) return 'buddy';
  if (u.contains('manganato.gg')) return 'manganato';
  if (u.contains('manhuahot.com')) return 'manhuahot';
  if (u.contains('mangatown.com')) return 'mangatown';
  if (u.contains('nhentai.to')) return 'nhentai-to';
  if (u.contains('hentaifox.com')) return 'hentaifox';
  if (u.contains('hentaidb.xyz')) return 'hentaidb';
  if (u.contains('freewebnovel.net')) return 'fwn-net';
  if (u.contains('freewebnovel.org')) return 'fwn-org';
  if (u.contains('freewebnovel.com')) return 'fwn-com';
  if (u.contains('novelfull.net')) return 'novelfull';
  if (u.contains('novelweb.in')) return 'novelweb';
  return '';
}

const _canonicalGenres = [
  'Action',
  'Adult',
  'Adventure',
  'Artbook',
  'Award Winning',
  'Boy Love',
  'Comedy',
  'Cooking',
  'Doujinshi',
  'Drama',
  'Ecchi',
  'Erotica',
  'Fantasy',
  'Gender Bender',
  'Girl Love',
  'Gore',
  'Harem',
  'Hentai',
  'Historical',
  'Horror',
  'Isekai',
  'Josei',
  'Loli',
  'Manhua',
  'Manhwa',
  'Martial Arts',
  'Mature',
  'Mecha',
  'Medical',
  'Music',
  'Mystery',
  'One Shot',
  'Overpowered MC',
  'Psychological',
  'Reincarnation',
  'Romance',
  'School Life',
  'Sci-Fi',
  'Seinen',
  'Sexual Violence',
  'Shota',
  'Shoujo',
  'Shoujo Ai',
  'Shounen',
  'Shounen Ai',
  'Slice of Life',
  'Smut',
  'Sports',
  'Super Power',
  'Supernatural',
  'Survival',
  'Thriller',
  'Time Travel',
  'Tragedy',
  'Uncensored',
  'Webtoon',
  'Yaoi',
  'Yuri',
  '4-Koma',
];

/// Segment raw genre strings against the canonical atom list (Buddy
/// renders genres as one space-separated blob, e.g. "Action Drama
/// Horror Smut"). Port of backend/lib/genres.js.
List<String> normalizeGenres(List<String> list) {
  final byLower = {for (final g in _canonicalGenres) g.toLowerCase(): g};
  final atoms = [..._canonicalGenres]..sort((a, b) {
      final byWords = b.split(' ').length.compareTo(a.split(' ').length);
      return byWords != 0 ? byWords : b.length.compareTo(a.length);
    });
  final out = <String>[];
  final seen = <String>{};
  for (final raw in list) {
    final cleaned = raw.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (cleaned.isEmpty) continue;
    final exact = byLower[cleaned.toLowerCase()];
    final segmented = <String>[];
    if (exact != null) {
      segmented.add(exact);
    } else {
      final tokens = cleaned.split(' ');
      final residue = <String>[];
      var i = 0;
      while (i < tokens.length) {
        String? matched;
        for (final atom in atoms) {
          final words = atom.split(' ').length;
          if (i + words > tokens.length) continue;
          if (tokens.sublist(i, i + words).join(' ').toLowerCase() ==
              atom.toLowerCase()) {
            matched = atom;
            i += words;
            break;
          }
        }
        if (matched != null) {
          segmented.add(matched);
        } else {
          residue.add(tokens[i]);
          i += 1;
        }
      }
      if (segmented.isEmpty) segmented.add(cleaned);
      final kept = residue.where(
        (t) => !{'type', 'genre', 'genres'}.contains(t.toLowerCase()),
      );
      if (kept.isNotEmpty) segmented.add(kept.join(' '));
    }
    for (final g in segmented) {
      final name = cleanGenreName(g);
      if (name.isEmpty) continue;
      final key = name.toLowerCase();
      if (seen.contains(key)) continue;
      seen.add(key);
      out.add(normalizeGenreName(name));
    }
  }
  return out;
}

/// Genuine adult content tags, popularity-ranked — v1.5.0, Item 4a.
///
/// v1.4.9 replaced the adult genre list with 24 hand-picked tags after
/// the /tags/ index proved to be an ALPHABETICAL tag cloud, not a
/// genre list — page 1 alone is sections `#` + `A` (nhentai: 116 tags,
/// median gallery count 1, max 652; HentaiFox: 51 tags, same shape),
/// so the chips the user saw were one-gallery artist handles and
/// one-off tags ("0 Shift", "0.72mm Gatling-Hou", "04matsuko" — the
/// first three alphabetically after "All"), never real genres. The
/// full index has thousands of such tags and no popularity ordering,
/// so scraping it can never yield a genre list. The user then
/// reported the 24 were far too few and mixed up.
///
/// WHERE THE REAL LIST LIVES (verified live 2026-11-11, curl with
/// each site's own Referer + desktop UA):
/// - HentaiFox publishes a POPULARITY-ranked tag index,
///   /tags/popular/pag/N/ — 50 tags per page, ordered by gallery
///   count (page 1: ~13k–63k galleries per tag; page 2: ~3.4k–7.9k).
///   Those are the site's real genres: content tags only, no artists
///   / parodies / characters / groups / languages (those live on
///   their own indexes). HentaiFox's genreList() scrapes pages 1–2
///   live ([galleryPopularGenreList]).
/// - nhentai.to has NO ranked genre source: /tags/ is 66 alphabetical
///   pages (~4.5 MB) with no popularity ordering, and there is no
///   /tags/popular, no sort parameter and no tags API (all 404).
///   Scraping all 66 pages cannot fit the 15 s genre timeout and
///   would cost ~4.5 MB on the user's ~1 KB/s connection. So nhentai
///   uses this SNAPSHOT of the same shared tag taxonomy: the HentaiFox
///   top-100 above, with every slug verified live on nhentai.to
///   (/tag/<slug>/ returns 200 + a full results page, 24 galleries).
///   98 of 100 verified; `lolicon` and `schoolgirl` 404 on nhentai.to
///   and are left OUT (nhentai uses `schoolgirl-uniform`). Re-verify
///   by re-running the HentaiFox popular scrape + the /tag/ checks if
///   the list ever looks stale.
/// - HentaiDB's /tags index 403s from this VM (intermittent bot wall:
///   /comics and the homepage answer 200, /tags never answered in 6
///   tries 2026-11-11), so its genreList() keeps its /tags scrape and
///   falls back to this list when the scrape yields nothing. Its own
///   tag taxonomy could not be verified live — see hentaidb.dart.
/// - Buddy keeps its scraped /genre/ list (23 real genres).
///
/// NOTE on the contents: this is the sites' own popularity ranking,
/// not a hand-picked subset — it includes tags some readers find
/// strong (`rape`, `incest`, `shotacon`, `bestiality`, ...). They are
/// genuine filter tags returning full results on both sites; dropping
/// any of them is a product decision for the user, not a data fix.
/// browseGenre() on both gallery sources is `/tag/<slug>/`, so every
/// slug here is a working filter.
const verifiedAdultGalleryGenres = <({String slug, String name})>[
  (slug: 'big-breasts', name: 'Big Breasts'),
  (slug: 'sole-female', name: 'Sole Female'),
  (slug: 'sole-male', name: 'Sole Male'),
  (slug: 'nakadashi', name: 'Nakadashi'),
  (slug: 'anal', name: 'Anal'),
  (slug: 'blowjob', name: 'Blowjob'),
  (slug: 'group', name: 'Group'),
  (slug: 'stockings', name: 'Stockings'),
  (slug: 'full-color', name: 'Full Color'),
  (slug: 'rape', name: 'Rape'),
  (slug: 'schoolgirl-uniform', name: 'Schoolgirl Uniform'),
  (slug: 'ahegao', name: 'Ahegao'),
  (slug: 'glasses', name: 'Glasses'),
  (slug: 'multi-work-series', name: 'Multi-Work Series'),
  (slug: 'shotacon', name: 'Shotacon'),
  (slug: 'incest', name: 'Incest'),
  (slug: 'x-ray', name: 'X-Ray'),
  (slug: 'milf', name: 'Milf'),
  (slug: 'yaoi', name: 'Yaoi'),
  (slug: 'mosaic-censorship', name: 'Mosaic Censorship'),
  (slug: 'defloration', name: 'Defloration'),
  (slug: 'bondage', name: 'Bondage'),
  (slug: 'males-only', name: 'Males Only'),
  (slug: 'big-penis', name: 'Big Penis'),
  (slug: 'paizuri', name: 'Paizuri'),
  (slug: 'femdom', name: 'Femdom'),
  (slug: 'dark-skin', name: 'Dark Skin'),
  (slug: 'netorare', name: 'Netorare'),
  (slug: 'uncensored', name: 'Uncensored'),
  (slug: 'impregnation', name: 'Impregnation'),
  (slug: 'double-penetration', name: 'Double Penetration'),
  (slug: 'sex-toys', name: 'Sex Toys'),
  (slug: 'rough-translation', name: 'Rough Translation'),
  (slug: 'hairy', name: 'Hairy'),
  (slug: 'big-ass', name: 'Big Ass'),
  (slug: 'cheating', name: 'Cheating'),
  (slug: 'ffm-threesome', name: 'Ffm Threesome'),
  (slug: 'mind-break', name: 'Mind Break'),
  (slug: 'futanari', name: 'Futanari'),
  (slug: 'sweating', name: 'Sweating'),
  (slug: 'twintails', name: 'Twintails'),
  (slug: 'collar', name: 'Collar'),
  (slug: 'muscle', name: 'Muscle'),
  (slug: 'dilf', name: 'Dilf'),
  (slug: 'ponytail', name: 'Ponytail'),
  (slug: 'kissing', name: 'Kissing'),
  (slug: 'yuri', name: 'Yuri'),
  (slug: 'swimsuit', name: 'Swimsuit'),
  (slug: 'sister', name: 'Sister'),
  (slug: 'full-censorship', name: 'Full Censorship'),
  (slug: 'bbm', name: 'Bbm'),
  (slug: 'masturbation', name: 'Masturbation'),
  (slug: 'mind-control', name: 'Mind Control'),
  (slug: 'kemonomimi', name: 'Kemonomimi'),
  (slug: 'exhibitionism', name: 'Exhibitionism'),
  (slug: 'anal-intercourse', name: 'Anal Intercourse'),
  (slug: 'schoolboy-uniform', name: 'Schoolboy Uniform'),
  (slug: 'bikini', name: 'Bikini'),
  (slug: 'huge-breasts', name: 'Huge Breasts'),
  (slug: 'mother', name: 'Mother'),
  (slug: 'tomgirl', name: 'Tomgirl'),
  (slug: 'crossdressing', name: 'Crossdressing'),
  (slug: 'story-arc', name: 'Story Arc'),
  (slug: 'teacher', name: 'Teacher'),
  (slug: 'pantyhose', name: 'Pantyhose'),
  (slug: 'unusual-pupils', name: 'Unusual Pupils'),
  (slug: 'mmf-threesome', name: 'Mmf Threesome'),
  (slug: 'handjob', name: 'Handjob'),
  (slug: 'lactation', name: 'Lactation'),
  (slug: 'fingering', name: 'Fingering'),
  (slug: 'tentacles', name: 'Tentacles'),
  (slug: 'females-only', name: 'Females Only'),
  (slug: 'cunnilingus', name: 'Cunnilingus'),
  (slug: 'condom', name: 'Condom'),
  (slug: 'urination', name: 'Urination'),
  (slug: 'harem', name: 'Harem'),
  (slug: 'pregnant', name: 'Pregnant'),
  (slug: 'drugs', name: 'Drugs'),
  (slug: 'virginity', name: 'Virginity'),
  (slug: 'prostitution', name: 'Prostitution'),
  (slug: 'beauty-mark', name: 'Beauty Mark'),
  (slug: 'lingerie', name: 'Lingerie'),
  (slug: 'small-breasts', name: 'Small Breasts'),
  (slug: 'tankoubon', name: 'Tankoubon'),
  (slug: 'gloves', name: 'Gloves'),
  (slug: 'big-areolae', name: 'Big Areolae'),
  (slug: 'filming', name: 'Filming'),
  (slug: 'blackmail', name: 'Blackmail'),
  (slug: 'horns', name: 'Horns'),
  (slug: 'maid', name: 'Maid'),
  (slug: 'stomach-deformation', name: 'Stomach Deformation'),
  (slug: 'bbw', name: 'Bbw'),
  (slug: 'rimjob', name: 'Rimjob'),
  (slug: 'demon-girl', name: 'Demon Girl'),
  (slug: 'squirting', name: 'Squirting'),
  (slug: 'footjob', name: 'Footjob'),
  (slug: 'bukkake', name: 'Bukkake'),
  (slug: 'deepthroat', name: 'Deepthroat'),
];

/// [Genre] objects for [verifiedAdultGalleryGenres], namespaced to
/// one gallery source ([sourceKey] is 'nhentai-to', 'hentaifox' or
/// 'hentaidb'). No network: the list is the live-verified snapshot
/// (see [verifiedAdultGalleryGenres]).
List<Genre> adultGalleryGenreList(String sourceKey) =>
    verifiedAdultGalleryGenres
        .map(
          (g) => Genre(
            id: '$sourceKey--${g.slug}',
            name: g.name,
            slug: g.slug,
            partition: 'adult',
            isAdult: true,
          ),
        )
        .toList();

/// Parse ONE HentaiFox /tags/popular/ page into (slug, name) pairs in
/// page order (page order IS gallery-count order — the page is the
/// site's popularity ranking). Pure and unit-testable.
///
/// Each tag anchor carries `<h3 class="list_tag">name</h3>
/// <span class="badge">count</span>`; some names carry an alias after
/// " | " (`kemonomimi | animal ears`) — the part before the pipe is
/// the tag name. The count badge is stripped by [cleanGenreName].
/// Only /tag/ links are read: the popular index lists content tags
/// only (artists / parodies / characters / groups / languages live on
/// their own indexes and never appear here). List anchors use
/// RELATIVE hrefs (`/tag/<slug>/`); the page header also carries an
/// ABSOLUTE nav link (`https://hentaifox.com/tag/comic/`, "Hentai
/// Comics") which is not part of the ranking and is skipped.
List<({String slug, String name})> parseGalleryPopularTags(String html) {
  final out = <({String slug, String name})>[];
  final seen = <String>{};
  for (final l in anchorLinks(
    html,
    RegExp(r'/tag/[^/]+/?$', caseSensitive: false),
  )) {
    // Relative hrefs only: the header nav link to /tag/comic/
    // ("Hentai Comics") is absolute and is not a ranked list tag.
    if (!l.url.startsWith('/tag/')) continue;
    final m = RegExp(r'/tag/([^/]+)/?$').firstMatch(l.url);
    if (m == null) continue;
    final slug = m.group(1)!.trim().toLowerCase();
    if (slug.isEmpty || seen.contains(slug)) continue;
    // Name before any " | alias" part, count already stripped by
    // cleanGenreName; normalise the case the same way every other
    // genre name in the app is normalised.
    final rawName = cleanGenreName(l.text.split('|').first);
    final name = normalizeGenreName(rawName);
    if (name.isEmpty) continue;
    seen.add(slug);
    out.add((slug: slug, name: name));
  }
  return out;
}

/// Live genre list for a gallery source whose site publishes a
/// popularity-ranked tag index at /tags/popular/pag/N/ (HentaiFox —
/// see [verifiedAdultGalleryGenres] for the verification). Fetches
/// [pages] index pages sequentially (2 × ~25 KB — cheap even on a
/// slow connection) and returns the tags in count order, deduped by
/// slug. A later page failing returns the earlier pages' tags instead
/// of throwing (a partial real list beats no list); the first page
/// failing throws and the caller fail-skips the source.
Future<List<Genre>> galleryPopularGenreList({
  required String origin,
  required String sourceKey,
  int pages = 2,
}) async {
  final out = <Genre>[];
  final seen = <String>{};
  for (var p = 1; p <= pages; p++) {
    String html;
    try {
      html = await fetchText(
        '$origin/tags/popular/pag/$p/',
        referer: '$origin/',
      );
    } catch (_) {
      if (p == 1) rethrow;
      break;
    }
    for (final g in parseGalleryPopularTags(html)) {
      if (seen.contains(g.slug)) continue;
      seen.add(g.slug);
      out.add(
        Genre(
          id: '$sourceKey--${g.slug}',
          name: g.name,
          slug: g.slug,
          partition: 'adult',
          isAdult: true,
        ),
      );
    }
    if (p < pages) await politeDelay();
  }
  return out;
}

/// Numeric chapter-number comparison ("2" < "10", "1198" > "1197").
int compareChapterNumbers(String a, String b) {
  final fa = double.tryParse(a) ?? 0;
  final fb = double.tryParse(b) ?? 0;
  return fa.compareTo(fb);
}

// ---------------------------------------------------------------------------
// Gallery sites (nhentai-to / hentaifox): one title + one chapter.
// ---------------------------------------------------------------------------

/// A URL is an ad, not a gallery image: ad paths, video files and
/// ad-network domains.
bool isAdUrl(String url) {
  if (url.isEmpty) return true;
  return RegExp(r'/ads/', caseSensitive: false).hasMatch(url) ||
      RegExp(r'\.(mp4|webm)($|\?)', caseSensitive: false).hasMatch(url) ||
      RegExp(r'adtng\.com|adservice|doubleclick|googlesyndication',
              caseSensitive: false)
          .hasMatch(url);
}

/// Full image on ONE gallery reader page. Thumbs (*t.jpg, cover.jpg)
/// and UI images are excluded; prefers the image whose filename stem
/// equals the page number.
String? extractGalleryReaderPageImage(String html, String readerUrl) {
  final imgs = pageImages(
    html,
    excludeRe: RegExp(r'logo|loading|widget|avatar|icon|cover\.jpg|t\.jpg$',
        caseSensitive: false),
  )
      .where((u) =>
          RegExp(r'\.(jpe?g|webp|png)$', caseSensitive: false)
              .hasMatch(u.split('?').first) &&
          !isAdUrl(u))
      .toList();
  if (imgs.isEmpty) return null;
  final pageNum = RegExp(r'/(\d+)/?(?:\?|#|$)').firstMatch(readerUrl)?.group(1);
  if (pageNum != null) {
    for (final u in imgs) {
      if (RegExp('/$pageNum\\.(?:jpe?g|webp|png)\$', caseSensitive: false)
          .hasMatch(u.split('?').first)) {
        return resolveUrl(readerUrl, u);
      }
    }
  }
  return resolveUrl(readerUrl, imgs.first);
}

/// Crawl /g/<id>/<p>/ reader pages in order until a page has no image
/// or 404s. [knownPages] is a HINT only, never a hard cap (a mis-parsed
/// count once truncated whole galleries to one page); the crawl always
/// runs until it ends, bounded by a floor of 400 pages.
///
/// SPEED (v1.3.2): reader pages are fetched in parallel batches of 8
/// instead of one-by-one — a 23-page gallery took ~25s sequential
/// (~1.1s/page with the polite delay), ~14s in batches of 5, ~8s in
/// batches of 8. Pages are still APPENDED in order, and the crawl still
/// stops at the first page that 404s or has no image (later pages in
/// the same batch are discarded).
///
/// REPAIR PASS (v1.5.0, Item 6): the old crawl SILENTLY SKIPPED any
/// page whose fetch failed transiently (a 429, a stall timeout, a
/// dropped connection) and ENDED the crawl at the first page whose
/// HTML carried no image — so on the user's ~1 KB/s connection a
/// gallery routinely came back with only a few pages, and only a
/// manual retry (which re-rolled the same lottery) ever showed them
/// all. Live probe 2026-11-11 (this VM, fast connection): 21/21
/// nhentai reader pages and 30/30 HentaiFox reader pages return 200
/// with their image in parallel batches of 8, three rounds running —
/// the hosts do NOT throttle parallel batches. The failure is the
/// slow pipe: a 66 KB reader page needs ~70 s at 0.9 KB/s, and eight
/// such streams sharing the pipe stall individual streams past
/// [fetchText]'s 60 s stall budget, so pages die one by one. The
/// crawl now heals itself instead of returning short:
/// - a failed fetch no longer drops the page: its number is recorded
///   and the crawl continues past it;
/// - a page with no image no longer ends the crawl while
///   [knownPages] says pages remain (it is recorded as failed and the
///   crawl continues) — EXCEPT after 3 consecutive such pages, which
///   means [knownPages] was mis-parsed high (nhentai serves a 200
///   reader shell with an empty image container for ANY page number
///   past the true end, so an unbounded "keep going" would crawl to
///   [maxPages]);
/// - after the crawl, every recorded failed page is re-fetched
///   SEQUENTIALLY (one stream gets the whole pipe, so bytes keep
///   flowing instead of stalling) with up to 3 attempts and growing
///   backoff, and recovered pages are slotted back into order. Only
///   a page that still fails after the repair pass is dropped.
///
/// COUNT-FIRST (v1.6.2): the repair pass could only heal pages the
/// crawl had already attempted — it could never discover pages past
/// the crawl's stopping point. When [knownPages] was null (the
/// detail fetch that produces the count fails often on a slow pipe),
/// the FIRST imageless page ended the crawl, so one transient shell
/// truncated the whole chapter and each manual refresh re-rolled
/// the same lottery — the reader's total grew 3 -> 4 -> 5 -> 6
/// (user video 2026-12-02). Three changes: within the known count
/// (or when the count is unknown) only 3 CONSECUTIVE imageless
/// pages end the crawl — past-the-end shells come in a run, a single
/// imageless page mid-gallery is transient — while ONE imageless
/// page past the known count still ends it at once (the count
/// already says the gallery ended); the batch that trips the end is
/// still fully processed instead of discarding its already-fetched
/// pages. When the count IS known and the list is still short after
/// repair, a bounded completion probe walks the missing pages in
/// order until the list is complete, a 404 proves the count was
/// high, or 3 consecutive probe failures say the host is down.
/// A 404 still ends the crawl at once (the gallery really ends
/// there).
///
/// UNKNOWN-COUNT PROBE (v1.7.0): v1.6.2 still had a hole — with a
/// null count the 3-in-a-row end above stopped the crawl mid-gallery
/// and the probe above never ran (it requires a known count), so the
/// reader's total kept growing a few pages per refresh (user report
/// 2026-12-02 ~07:49: opens with 4-5 pages, images missing
/// mid-chapter, each refresh adds a bit, never completes). Now, when
/// the count is unknown, the crawl end is only a pause: after the
/// repair pass, a second probe walks forward from the highest
/// resolved page + 1 until 5 consecutive probe failures or a 404.
/// A resolved page resets the failure counter, so a mid-gallery
/// shell run is walked straight through to the true end; a real end
/// costs at most 5 extra fetches.
Future<List<String>> crawlGalleryReader({
  required String origin,
  required String galleryId,
  required String referer,
  int? knownPages,
}) async {
  const batchSize = 8;
  // Consecutive imageless pages that end the crawl even inside
  // [knownPages]: past-the-end reader shells are imageless, so a
  // wrong-high count must not crawl to [maxPages].
  const maxConsecutiveImageless = 3;
  // Repair attempts per failed page (each attempt is itself a
  // [_fetchGalleryReaderPage] call, which retries once internally).
  const repairAttempts = 3;
  final byPage = <int, String>{};
  final failed = <int>{};
  final maxPages = knownPages != null && knownPages > 0
      ? (knownPages > 400 ? knownPages : 400)
      : 400;
  var consecutiveImageless = 0;
  for (var start = 1; start <= maxPages; start += batchSize) {
    final batch = <int>[];
    for (var p = start; p < start + batchSize && p <= maxPages; p++) {
      batch.add(p);
    }
    final fetched = await Future.wait(
      batch.map((p) => _fetchGalleryReaderPage(origin, galleryId, p, referer)),
    );
    var ended = false;
    for (var i = 0; i < fetched.length; i++) {
      final page = batch[i];
      final (html: rh, ended: pageEnded) = fetched[i];
      if (pageEnded) {
        // 404: the gallery ends here. Later pages in the batch are
        // discarded.
        ended = true;
        break;
      }
      if (rh == null) {
        // Transient failure after retries: record it for the repair
        // pass and keep going — never silently drop the page.
        failed.add(page);
        consecutiveImageless = 0;
        continue;
      }
      final img = extractGalleryReaderPageImage(
        rh,
        '$origin/g/$galleryId/$page/',
      );
      if (img == null) {
        // No image in the HTML. Past the true end, reader shells are
        // imageless — but a single imageless page mid-gallery is a
        // transient failure to repair, not the end. Two rules, by
        // position:
        // - PAST THE KNOWN END (page > knownPages): one imageless
        //   page is enough — the count already says the gallery
        //   ended, and the shell confirms it. (v1.6.2 fix for the
        //   fix: a uniform 3-in-a-row rule alone let the crawl run
        //   all 50 batches to 400 when pages past the end never
        //   returned imageless shells — the v150 transient-500s
        //   test timed out at 30 s.)
        // - WITHIN THE COUNT, or count unknown: only 3 CONSECUTIVE
        //   imageless pages end the crawl (v1.6.2 video fix: the
        //   old first-imageless-ends-it rule truncated a chapter
        //   on one transient shell whenever the detail fetch had
        //   failed and the count was null).
        // When the run trips the end, the rest of THIS batch is
        // still processed below (its pages were already fetched) —
        // only the next batch is skipped.
        failed.add(page);
        if (knownPages != null && page > knownPages) {
          ended = true;
        } else {
          consecutiveImageless += 1;
          if (consecutiveImageless >= maxConsecutiveImageless) {
            ended = true;
          }
        }
        continue;
      }
      consecutiveImageless = 0;
      byPage[page] = img;
    }
    if (ended) break;
    if (start + batchSize <= maxPages) await politeDelay(150);
  }
  // Repair pass: re-fetch every failed page sequentially (one stream
  // gets the whole pipe on a slow connection) with growing backoff.
  // The imageless page that ended the crawl is in [failed] too: if it
  // was transient it heals here; if it was past the true end it
  // re-fetches imageless and stays dropped. A 404 page never lands in
  // [failed], so the pass never re-fetches a page known not to exist.
  // The pass is bounded by [repairAttempts] per page.
  final toRepair = failed.toList()..sort();
  for (final page in toRepair) {
    for (var attempt = 0; attempt < repairAttempts; attempt += 1) {
      if (attempt > 0) await politeDelay(800 * attempt);
      final (html: rh, ended: pageEnded) =
          await _fetchGalleryReaderPage(origin, galleryId, page, referer);
      if (pageEnded) break; // 404: the page really doesn't exist.
      if (rh == null) continue;
      final img = extractGalleryReaderPageImage(
        rh,
        '$origin/g/$galleryId/$page/',
      );
      if (img != null) {
        byPage[page] = img;
        break;
      }
    }
  }
  // Completion probe (v1.6.2): the crawl can still end short of a
  // KNOWN total when a transient imageless run trips the 3-in-a-row
  // rule mid-gallery and the repair pass cannot heal those pages —
  // the pages past the run were never attempted, so the list would
  // come back short and only a manual refresh would discover more.
  // When the true total is known, probe the missing pages in order,
  // sequentially, until the list is complete, a 404 proves the count
  // was high, or 3 consecutive probe failures say the host is down.
  // Bounded by the known count itself — it can never run away.
  if (knownPages != null && knownPages > 0) {
    var consecutiveProbeFailures = 0;
    for (var page = 1; page <= knownPages; page++) {
      if (byPage.containsKey(page)) continue;
      final (html: rh, ended: pageEnded) =
          await _fetchGalleryReaderPage(origin, galleryId, page, referer);
      if (pageEnded) break; // 404: the count was high; stop.
      var probeOk = false;
      if (rh != null) {
        final img = extractGalleryReaderPageImage(
          rh,
          '$origin/g/$galleryId/$page/',
        );
        if (img != null) {
          byPage[page] = img;
          probeOk = true;
        }
      }
      if (probeOk) {
        consecutiveProbeFailures = 0;
      } else {
        consecutiveProbeFailures += 1;
        if (consecutiveProbeFailures >= maxConsecutiveImageless) break;
      }
    }
  }
  // Unknown-count probe (v1.7.0): when the count is unknown, the
  // 3-imageless-run end above is only a pause, not a verdict — a
  // transient shell run mid-gallery looks exactly like the true end.
  // This was the hole that made the reader's total grow 4 -> 5 -> 6
  // on every refresh even after v1.6.2: the detail fetch that
  // produces the count fails often on a slow pipe, so knownPages is
  // null, the crawl stopped at the run, and the repair pass could
  // only heal pages already attempted — pages past the run were
  // never attempted. After the repair pass, probe forward from the
  // highest resolved page + 1, sequentially, until 5 consecutive
  // probe failures (fetch null or imageless) or a 404. A resolved
  // page resets the failure counter and extends the frontier, so a
  // mid-gallery run is walked straight through to the true end; a
  // real end costs at most 5 extra fetches. Bounded by the 400 cap.
  // (When the count IS known the probe above runs instead, and the
  // 3-in-a-row end still protects a wrong-high count from crawling
  // to 400 — see the v150 test.)
  if (knownPages == null) {
    const maxConsecutiveProbeFailures = 5;
    var consecutiveProbeFailures = 0;
    var page =
        byPage.isEmpty ? 1 : byPage.keys.reduce((a, b) => a > b ? a : b) + 1;
    while (page <= 400) {
      final (html: rh, ended: pageEnded) =
          await _fetchGalleryReaderPage(origin, galleryId, page, referer);
      if (pageEnded) break; // 404: the gallery really ends here.
      var probeOk = false;
      if (rh != null) {
        final img = extractGalleryReaderPageImage(
          rh,
          '$origin/g/$galleryId/$page/',
        );
        if (img != null) {
          byPage[page] = img;
          probeOk = true;
        }
      }
      if (probeOk) {
        consecutiveProbeFailures = 0;
      } else {
        consecutiveProbeFailures += 1;
        if (consecutiveProbeFailures >= maxConsecutiveProbeFailures) break;
      }
      page += 1;
    }
  }
  final ordered = byPage.keys.toList()..sort();
  return [for (final p in ordered) byPage[p]!];
}

/// Sequential streaming gallery crawl (v1.7.1) — the reader fix for
/// "chapter stuck loading forever" on nhentai / HentaiFox.
///
/// The problem (user 2026-12-02 ~09:09, on v1.7.0): the reader
/// blocks on the FULL page list before showing anything, under a
/// 10-min deadline, and a timeout discards ALL progress. A gallery
/// chapter needs ONE 80 KB HTML reader page per gallery page to
/// learn ONE image URL (nhentai: URL at byte 46,630 of 79,975; each
/// reader page holds only its own URL), so a 21-page gallery is
/// ~1.7 MB ≈ 28 min at the user's ~1 KB/s — never inside 10 min.
/// Batches of 8 share the pipe, so parallelism adds no throughput.
///
/// This crawl fixes the scheduling, not the pipe:
/// - SEQUENTIAL, in order: one stream gets the whole pipe, and
///   page 1 resolves first — which is what streaming needs.
/// - STREAMING: every resolved page is reported through [onPage]
///   the moment it resolves, so the reader opens on page 1 and
///   appends as the crawl continues. [onComplete] fires once with
///   the final ordered list.
/// - RESUMABLE: [alreadyKnown] maps page numbers to URLs from an
///   earlier attempt (the reader persists them). Those pages are
///   reported through [onPage] without a fetch and never re-fetched;
///   only gaps and pages past the known frontier are fetched.
/// - Same end rules as [crawlGalleryReader] (v150/v162/v170
///   guarantees preserved): a 404 ends the crawl at once; 3
///   consecutive failures (fetch null or imageless) pause the
///   forward walk — the repair pass then re-fetches every failed
///   page sequentially (3 attempts, growing backoff), and the
///   completion probe walks forward from the highest resolved page
///   (unknown count: until 5 consecutive probe failures or a 404;
///   known count: the missing pages up to the count, 3 failures
///   break). A wrong-high count can never crawl to 400: one
///   imageless page past a known count ends the walk, and the
///   hard cap is 400 pages either way. A failed page is a hole in
///   the list, never a truncation — the reader renders holes as
///   loading slots in their true positions and fills them when the
///   repair/probe heals them. The FINAL list is DENSE (v1.7.5):
///   every page up to the highest page proven to exist is present,
///   with '' for a page the crawl could not resolve — so the reader
///   never renumbers the pages after a hole, and a hole that survives
///   the crawl stays addressable (a retryable failed slot) instead of
///   silently vanishing with the chapter renumbered around it. Pages
///   past the highest resolved page are never included: they were
///   never proven to exist (a 404 / 5 consecutive probe failures
///   said the gallery ended there), so they are not phantom holes.
Future<List<String>> streamGalleryReader({
  required String origin,
  required String galleryId,
  required String referer,
  int? knownPages,
  Map<int, String>? alreadyKnown,
  void Function(int page, String url)? onPage,
  void Function(List<String> urls)? onComplete,
}) async {
  // Consecutive failed pages that pause the forward walk (same
  // 3-in-a-row rule as the batched crawl).
  const maxConsecutiveFailures = 3;
  // Repair attempts per failed page (each attempt is itself a
  // [_fetchGalleryReaderPage] call, which retries once internally).
  const repairAttempts = 3;
  final byPage = <int, String>{};
  final failed = <int>{};
  final maxPages = knownPages != null && knownPages > 0
      ? (knownPages > 400 ? knownPages : 400)
      : 400;
  // Pages an earlier attempt already resolved: report them at once
  // (in order, no fetch) and never re-fetch them.
  if (alreadyKnown != null) {
    final known = alreadyKnown.keys.toList()..sort();
    for (final page in known) {
      final url = alreadyKnown[page]!;
      if (url.isEmpty || page < 1 || page > maxPages) continue;
      byPage[page] = url;
      onPage?.call(page, url);
    }
  }
  var consecutiveFailures = 0;
  var ended = false;
  for (var page = 1; page <= maxPages && !ended; page++) {
    if (byPage.containsKey(page)) {
      consecutiveFailures = 0;
      continue;
    }
    if (page > 1) await politeDelay(150);
    final (html: rh, ended: pageEnded) =
        await _fetchGalleryReaderPage(origin, galleryId, page, referer);
    if (pageEnded) break; // 404: the gallery really ends here.
    if (rh == null) {
      // Transient failure after retries: record it for the repair
      // pass and keep going — never silently drop the page.
      failed.add(page);
      consecutiveFailures += 1;
      if (consecutiveFailures >= maxConsecutiveFailures) ended = true;
      continue;
    }
    final img = extractGalleryReaderPageImage(
      rh,
      '$origin/g/$galleryId/$page/',
    );
    if (img == null) {
      // No image in the HTML. Past the true end, reader shells are
      // imageless — but a single imageless page mid-gallery is a
      // transient failure to repair, not the end. Same two rules
      // as the batched crawl: past a KNOWN count one imageless page
      // ends the walk; otherwise only 3 consecutive failures do.
      failed.add(page);
      consecutiveFailures += 1;
      if (knownPages != null && page > knownPages) {
        ended = true;
      } else if (consecutiveFailures >= maxConsecutiveFailures) {
        ended = true;
      }
      continue;
    }
    consecutiveFailures = 0;
    byPage[page] = img;
    onPage?.call(page, img);
  }
  // Repair pass: re-fetch every failed page sequentially (one stream
  // gets the whole pipe on a slow connection) with growing backoff.
  // A healed page is reported through [onPage] at once, so the
  // reader fills its hole in place. A 404 page never lands in
  // [failed], so the pass never re-fetches a page known not to exist.
  final toRepair = failed.toList()..sort();
  for (final page in toRepair) {
    for (var attempt = 0; attempt < repairAttempts; attempt += 1) {
      if (attempt > 0) await politeDelay(800 * attempt);
      final (html: rh, ended: pageEnded) =
          await _fetchGalleryReaderPage(origin, galleryId, page, referer);
      if (pageEnded) break; // 404: the page really doesn't exist.
      if (rh == null) continue;
      final img = extractGalleryReaderPageImage(
        rh,
        '$origin/g/$galleryId/$page/',
      );
      if (img != null) {
        byPage[page] = img;
        onPage?.call(page, img);
        break;
      }
    }
  }
  // Completion probes (same as the batched crawl): the forward walk
  // can still end short of the true total when a transient failure
  // run trips the 3-in-a-row rule mid-gallery — pages past the run
  // were never attempted. When the count is known, probe the missing
  // pages in order until the list is complete, a 404 proves the
  // count was high, or 3 consecutive probe failures say the host is
  // down. When the count is unknown, probe forward from the highest
  // resolved page + 1 until 5 consecutive probe failures or a 404.
  // A resolved page resets the failure counter, so a mid-gallery
  // failure run is walked straight through to the true end.
  if (knownPages != null && knownPages > 0) {
    var consecutiveProbeFailures = 0;
    for (var page = 1; page <= knownPages; page++) {
      if (byPage.containsKey(page)) continue;
      final (html: rh, ended: pageEnded) =
          await _fetchGalleryReaderPage(origin, galleryId, page, referer);
      if (pageEnded) break; // 404: the count was high; stop.
      var probeOk = false;
      if (rh != null) {
        final img = extractGalleryReaderPageImage(
          rh,
          '$origin/g/$galleryId/$page/',
        );
        if (img != null) {
          byPage[page] = img;
          onPage?.call(page, img);
          probeOk = true;
        }
      }
      if (probeOk) {
        consecutiveProbeFailures = 0;
      } else {
        consecutiveProbeFailures += 1;
        if (consecutiveProbeFailures >= maxConsecutiveFailures) break;
      }
    }
  } else {
    const maxConsecutiveProbeFailures = 5;
    var consecutiveProbeFailures = 0;
    var page =
        byPage.isEmpty ? 1 : byPage.keys.reduce((a, b) => a > b ? a : b) + 1;
    while (page <= 400) {
      final (html: rh, ended: pageEnded) =
          await _fetchGalleryReaderPage(origin, galleryId, page, referer);
      if (pageEnded) break; // 404: the gallery really ends here.
      var probeOk = false;
      if (rh != null) {
        final img = extractGalleryReaderPageImage(
          rh,
          '$origin/g/$galleryId/$page/',
        );
        if (img != null) {
          byPage[page] = img;
          onPage?.call(page, img);
          probeOk = true;
        }
      }
      if (probeOk) {
        consecutiveProbeFailures = 0;
      } else {
        consecutiveProbeFailures += 1;
        if (consecutiveProbeFailures >= maxConsecutiveProbeFailures) break;
      }
      page += 1;
    }
  }
  // DENSE final list (v1.7.5): positions preserved — a page the
  // crawl could not resolve stays as '' at its true index instead
  // of being dropped, so the reader never renumbers the pages after
  // it. The length is the highest page proven to exist (a page in
  // [failed] past that point was never proven to exist — the probe
  // said the gallery ended there — so it is not a phantom hole).
  final maxPage =
      byPage.isEmpty ? 0 : byPage.keys.reduce((a, b) => a > b ? a : b);
  final urls = <String>[
    for (var p = 1; p <= maxPage; p++) byPage[p] ?? '',
  ];
  onComplete?.call(urls);
  return urls;
}

/// Fetch one gallery reader page (/g/<id>/<p>/). Returns
/// `(html, ended)`: `ended` is true only on a 404 (the gallery really
/// ends here); `html` is null with `ended` false when the fetch failed
/// twice for another reason (the caller records the page for the
/// repair pass instead of dropping it).
Future<({String? html, bool ended})> _fetchGalleryReaderPage(
    String origin, String galleryId, int page, String referer) async {
  final readerUrl = '$origin/g/$galleryId/$page/';
  for (var attempt = 0; attempt < 2; attempt += 1) {
    try {
      return (html: await fetchText(readerUrl, referer: referer), ended: false);
    } on HttpException catch (e) {
      if (e.message.contains('404')) return (html: null, ended: true);
      if (attempt == 0) await politeDelay(600);
    } catch (_) {
      // Timeout / socket / client errors (a stalled stream on a slow
      // connection throws TimeoutException, not HttpException): retry
      // once, then report null so the caller records the page for the
      // repair pass instead of killing the whole crawl. A single
      // stalled page must never fail the chapter.
      if (attempt == 0) await politeDelay(600);
    }
  }
  return (html: null, ended: false);
}

/// "N pages" count from a gallery detail page. Both alternatives require
/// plural "Pages" — singular "Page 1" pagination labels must never be
/// read as a count of 1.
int? galleryPageCount(String html) {
  final m = RegExp(r'(\d+)\s+pages', caseSensitive: false).firstMatch(html) ??
      RegExp(r'pages\s*[:\-]?\s+(\d+)', caseSensitive: false).firstMatch(html);
  if (m == null) return null;
  return int.tryParse(m.group(1)!);
}

// ---------------------------------------------------------------------------
// "Show everything" extraction (XCOMIX v1.3.0 detail screen).
// Every helper below was verified against a live detail page 2026-11-08
// (see the per-source notes); each returns null / [] when the source
// does not publish the field, so the detail screen hides that row.
// ---------------------------------------------------------------------------

const _monthNames = {
  'jan': 1,
  'january': 1,
  'feb': 2,
  'february': 2,
  'mar': 3,
  'march': 3,
  'apr': 4,
  'april': 4,
  'may': 5,
  'jun': 6,
  'june': 6,
  'jul': 7,
  'july': 7,
  'aug': 8,
  'august': 8,
  'sep': 9,
  'sept': 9,
  'september': 9,
  'oct': 10,
  'october': 10,
  'nov': 11,
  'november': 11,
  'dec': 12,
  'december': 12,
};

String _isoDate(int y, int m, int d) =>
    '${y.toString().padLeft(4, '0')}-${m.toString().padLeft(2, '0')}-${d.toString().padLeft(2, '0')}';

bool _validDate(int y, int m, int d) =>
    y >= 1900 && y <= 2100 && m >= 1 && m <= 12 && d >= 1 && d <= 31;

/// Parse one human date into ISO `yyyy-MM-dd`, or null when unparseable.
/// Handles every format the sources actually emit (verified 2026-11-08):
/// ISO `2026-11-08T11:20:46Z` (MangaNato API `updated_at`),
/// `Nov-08-2026` / `Mar-06-2020` (MangaNato "Last updated", Katana
/// "Update at"), `12 Mar 2024` (Buddy chapter dates),
/// `April 6, 2026` / `March 20, 2026` (ManhuaHot chapter dates),
/// `13/05/2020` (nhentai.to "Uploaded", DD/MM/YYYY),
/// `19 years ago` / `3 days ago` (HentaiFox "Posted"),
/// `Today` / `Yesterday`.
String? parseHumanDateToIso(String raw) {
  final t = raw.trim();
  if (t.isEmpty) return null;
  final now = DateTime.now();
  final low = t.toLowerCase();
  if (low == 'today') return _isoDate(now.year, now.month, now.day);
  if (low == 'yesterday') {
    final y = now.subtract(const Duration(days: 1));
    return _isoDate(y.year, y.month, y.day);
  }
  // Relative: "19 years ago", "3 days ago", "5 months ago".
  final rel = RegExp(r'(\d+)\s+(year|month|week|day)s?\s+ago').firstMatch(low);
  if (rel != null) {
    final n = int.tryParse(rel.group(1)!) ?? 0;
    final unit = rel.group(2)!;
    final d = unit == 'year'
        ? DateTime(now.year - n, now.month, now.day)
        : unit == 'month'
            ? DateTime(now.year, now.month - n, now.day)
            : now.subtract(Duration(days: unit == 'week' ? n * 7 : n));
    return _isoDate(d.year, d.month, d.day);
  }
  // ISO / epoch: DateTime.tryParse covers yyyy-MM-dd and full ISO.
  final iso = DateTime.tryParse(t);
  if (iso != null) return _isoDate(iso.year, iso.month, iso.day);
  // Pure epoch (seconds or milliseconds).
  if (RegExp(r'^\d{10}$').hasMatch(t)) {
    final d = DateTime.fromMillisecondsSinceEpoch(int.parse(t) * 1000);
    return _isoDate(d.year, d.month, d.day);
  }
  if (RegExp(r'^\d{13}$').hasMatch(t)) {
    final d = DateTime.fromMillisecondsSinceEpoch(int.parse(t));
    return _isoDate(d.year, d.month, d.day);
  }
  const mon = r'(Jan(?:uary)?|Feb(?:ruary)?|Mar(?:ch)?|Apr(?:il)?|May|'
      r'Jun(?:e)?|Jul(?:y)?|Aug(?:ust)?|Sep(?:t(?:ember)?)?|Oct(?:ober)?|'
      r'Nov(?:ember)?|Dec(?:ember)?)';
  // "Nov-08-2026" / "Mar-06-2020" / "Nov 08, 2026" / "April 6, 2026".
  var m = RegExp('$mon[\\s\\-]+(\\d{1,2})(?:st|nd|rd|th)?,?\\s+(\\d{4})',
          caseSensitive: false)
      .firstMatch(t);
  if (m != null) {
    final mo = _monthNames[m.group(1)!.toLowerCase()]!;
    final d = int.tryParse(m.group(2)!) ?? 0;
    final y = int.tryParse(m.group(3)!) ?? 0;
    if (_validDate(y, mo, d)) return _isoDate(y, mo, d);
  }
  // "12 Mar 2024" / "6 April 2026".
  m = RegExp('(\\d{1,2})(?:st|nd|rd|th)?\\s+$mon\\s+(\\d{4})',
          caseSensitive: false)
      .firstMatch(t);
  if (m != null) {
    final mo = _monthNames[m.group(2)!.toLowerCase()]!;
    final d = int.tryParse(m.group(1)!) ?? 0;
    final y = int.tryParse(m.group(3)!) ?? 0;
    if (_validDate(y, mo, d)) return _isoDate(y, mo, d);
  }
  // Slash dates: "13/05/2020" (DD/MM, first > 12 proves it) or
  // "11/08/2026" (MM/DD, US sites). Also "2026/11/08".
  m = RegExp(r'(\d{4})/(\d{1,2})/(\d{1,2})').firstMatch(t);
  if (m != null) {
    final y = int.tryParse(m.group(1)!) ?? 0;
    final mo = int.tryParse(m.group(2)!) ?? 0;
    final d = int.tryParse(m.group(3)!) ?? 0;
    if (_validDate(y, mo, d)) return _isoDate(y, mo, d);
  }
  m = RegExp(r'(\d{1,2})/(\d{1,2})/(\d{4})').firstMatch(t);
  if (m != null) {
    final a = int.tryParse(m.group(1)!) ?? 0;
    final b = int.tryParse(m.group(2)!) ?? 0;
    final y = int.tryParse(m.group(3)!) ?? 0;
    // First > 12 must be the day (DD/MM); otherwise assume MM/DD.
    final mo = a > 12 ? b : a;
    final d = a > 12 ? a : b;
    if (_validDate(y, mo, d)) return _isoDate(y, mo, d);
  }
  // "2026.11.08" / "2026-11-08" without time (tryParse already tried,
  // this is a fallback for dotted forms).
  m = RegExp(r'(\d{4})\.(\d{1,2})\.(\d{1,2})').firstMatch(t);
  if (m != null) {
    final y = int.tryParse(m.group(1)!) ?? 0;
    final mo = int.tryParse(m.group(2)!) ?? 0;
    final d = int.tryParse(m.group(3)!) ?? 0;
    if (_validDate(y, mo, d)) return _isoDate(y, mo, d);
  }
  return null;
}

/// First date-like substring inside [text], parsed to ISO, or null.
/// Searches the whole string (callers pass a short window around a
/// chapter link / label so a stray date elsewhere cannot leak in).
String? extractDateFromText(String text) {
  final t = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (t.isEmpty) return null;
  const mon = r'(?:Jan(?:uary)?|Feb(?:ruary)?|Mar(?:ch)?|Apr(?:il)?|May|'
      r'Jun(?:e)?|Jul(?:y)?|Aug(?:ust)?|Sep(?:t(?:ember)?)?|Oct(?:ober)?|'
      r'Nov(?:ember)?|Dec(?:ember)?)';
  final patterns = [
    RegExp('$mon[\\s\\-]+\\d{1,2}(?:st|nd|rd|th)?,?\\s+\\d{4}',
        caseSensitive: false),
    RegExp('\\d{1,2}(?:st|nd|rd|th)?\\s+$mon\\s+\\d{4}', caseSensitive: false),
    RegExp(r'\d{4}-\d{1,2}-\d{1,2}(?:[T ]\d{2}:\d{2}(:\d{2})?)?'),
    RegExp(r'\d{4}/\d{1,2}/\d{1,2}'),
    RegExp(r'\d{1,2}/\d{1,2}/\d{4}'),
    RegExp(r'\b(?:Today|Yesterday)\b', caseSensitive: false),
    RegExp(r'\d+\s+(?:years?|months?|weeks?|days?)\s+ago',
        caseSensitive: false),
  ];
  for (final p in patterns) {
    final m = p.firstMatch(t);
    if (m != null) {
      final parsed = parseHumanDateToIso(m.group(0)!);
      if (parsed != null) return parsed;
    }
  }
  return null;
}

/// Date attached to one chapter: first inside the chapter link's own
/// text (Buddy "Chapter 50 12 Mar 2024", MangaTown link text), then in
/// the text immediately after the link (Katana "Mar-06-2020",
/// ManhuaHot "April 6, 2026" in the release-date span).
String? extractChapterDate(String anchorText, String followingText) {
  final fromAnchor = extractDateFromText(anchorText);
  if (fromAnchor != null) return fromAnchor;
  // Only the first ~120 chars after the link belong to this chapter;
  // beyond that is the next chapter's link.
  final window = followingText.length > 120
      ? followingText.substring(0, 120)
      : followingText;
  return extractDateFromText(window);
}

/// "Last updated" date from a detail page: tries each label in order
/// against the de-tagged text, then falls back to the newest chapter's
/// date. MangaNato: "Last updated: Nov-08-2026 11:20:46 AM".
/// Katana: "Update at: Mar-06-2020".
String? extractUpdatedAt(String html, List<Chapter> chapters) {
  final plain = html
      .replaceAll(
          RegExp(r'<script\b[^>]*>[\s\S]*?</script>', caseSensitive: false),
          ' ')
      .replaceAll(
          RegExp(r'<style\b[^>]*>[\s\S]*?</style>', caseSensitive: false), ' ')
      .replaceAll(RegExp(r'<[^>]+>'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ');
  for (final label in [
    'Last updated',
    'Update at',
    'Updated',
    'Latest update',
  ]) {
    final i = plain.toLowerCase().indexOf(label.toLowerCase());
    if (i < 0) continue;
    final windowEnd = i + label.length + 80 > plain.length
        ? plain.length
        : i + label.length + 80;
    final parsed =
        extractDateFromText(plain.substring(i + label.length, windowEnd));
    if (parsed != null) return parsed;
  }
  // Fallback: newest chapter's release date.
  for (var i = chapters.length - 1; i >= 0; i--) {
    final c = chapters[i].createdAt;
    if (c != null && c.isNotEmpty) return parseHumanDateToIso(c) ?? c;
  }
  return null;
}

/// "1.5K" / "276.2K" / "302,103" -> 1500 / 276200 / 302103.
int? parseCountNumber(String raw) {
  var t = raw.trim().replaceAll(',', '').replaceAll(' ', '');
  if (t.isEmpty) return null;
  var mult = 1;
  if (t.endsWith('K') || t.endsWith('k')) {
    mult = 1000;
    t = t.substring(0, t.length - 1);
  } else if (t.endsWith('M') || t.endsWith('m')) {
    mult = 1000000;
    t = t.substring(0, t.length - 1);
  }
  final v = double.tryParse(t);
  if (v == null) return null;
  return (v * mult).round();
}

/// Total views where the source publishes them. MangaNato detail:
/// "View: 302,103". ManhuaHot summary: "it has 276.2K monthly views"
/// (monthly, not all-time — the only views figure the site shows).
int? extractViews(String html) {
  final plain = html
      .replaceAll(
          RegExp(r'<script\b[^>]*>[\s\S]*?</script>', caseSensitive: false),
          ' ')
      .replaceAll(
          RegExp(r'<style\b[^>]*>[\s\S]*?</style>', caseSensitive: false), ' ')
      .replaceAll(RegExp(r'<[^>]+>'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ');
  var m = RegExp(r'([\d.,]+[KM]?)\s+monthly views', caseSensitive: false)
      .firstMatch(plain);
  if (m != null) return parseCountNumber(m.group(1)!);
  m = RegExp(r'\bViews?\s*:?\s*([\d,]+(?:\.\d+)?[KM]?)', caseSensitive: false)
      .firstMatch(plain);
  if (m != null) return parseCountNumber(m.group(1)!);
  return null;
}

/// Follows / bookmarks where the source publishes a count.
/// ManhuaHot (MADARA): "1.5K Users bookmarked This".
/// Galleries: "Favorite (36)" (nhentai.to), "Favorite (7)" (HentaiFox).
int? extractFollows(String html) {
  final plain = html
      .replaceAll(
          RegExp(r'<script\b[^>]*>[\s\S]*?</script>', caseSensitive: false),
          ' ')
      .replaceAll(
          RegExp(r'<style\b[^>]*>[\s\S]*?</style>', caseSensitive: false), ' ')
      .replaceAll(RegExp(r'<[^>]+>'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ');
  var m =
      RegExp(r'([\d.,]+[KM]?)\s+Users bookmarked This', caseSensitive: false)
          .firstMatch(plain);
  if (m != null) return parseCountNumber(m.group(1)!);
  m = RegExp(r'Favorite\s*\((\d+)\)', caseSensitive: false).firstMatch(plain);
  if (m != null) return int.tryParse(m.group(1)!);
  return null;
}

/// Rating (out of 5) + vote count where the source publishes them.
/// MangaNato JSON-LD: `"ratingValue": "4.60", "ratingCount": "55"`.
/// ManhuaHot: "Average 4.5 / 5 out of 628". Buddy: star-rate "3.34"
/// with "out of 16" in the vote details.
({double? avg, int count}) extractRating(String html) {
  final ldAvg = firstGroup(
    html,
    RegExp(r'"ratingValue"\s*:\s*"?(\d+(?:\.\d+)?)"?'),
  );
  if (ldAvg.isNotEmpty) {
    final count = int.tryParse(firstGroup(
          html,
          RegExp(r'"ratingCount"\s*:\s*"?(\d+)"?'),
        )) ??
        0;
    return (avg: double.tryParse(ldAvg), count: count);
  }
  final plain = html
      .replaceAll(
          RegExp(r'<script\b[^>]*>[\s\S]*?</script>', caseSensitive: false),
          ' ')
      .replaceAll(
          RegExp(r'<style\b[^>]*>[\s\S]*?</style>', caseSensitive: false), ' ')
      .replaceAll(RegExp(r'<[^>]+>'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ');
  var m = RegExp(r'Average\s+(\d+(?:\.\d+)?)\s*/\s*5\s*out of\s*(\d+)',
          caseSensitive: false)
      .firstMatch(plain);
  if (m != null) {
    return (
      avg: double.tryParse(m.group(1)!),
      count: int.tryParse(m.group(2)!) ?? 0
    );
  }
  m = RegExp(r'(\d\.\d{1,2})[\s\S]{0,120}?out of\s+(\d+)', caseSensitive: false)
      .firstMatch(plain);
  if (m != null) {
    return (
      avg: double.tryParse(m.group(1)!),
      count: int.tryParse(m.group(2)!) ?? 0
    );
  }
  // Fallback: itemprop="ratingValue" content="4.5" (quote-free pattern:
  // a raw string cannot contain \' so the quotes are skipped and the
  // first number after "ratingValue" is captured).
  final prop = firstGroup(
    html,
    RegExp(r'ratingValue[^0-9]{0,40}?(\d+(?:\.\d+)?)', caseSensitive: false),
  );
  if (prop.isNotEmpty) return (avg: double.tryParse(prop), count: 0);
  return (avg: null, count: 0);
}

/// Split a raw alternative-titles blob. Katana `<div class="alt_name">`
/// and MangaTown "Alternative Name:" use `;`; Buddy "Alternative ..."
/// uses `/`. Commas are NOT split on — titles contain them.
List<String> splitAltTitles(String raw) {
  final out = <String>[];
  final seen = <String>{};
  for (final part in raw.split(';')) {
    for (final sub in part.split('/')) {
      final t = decodeEntities(sub).replaceAll(RegExp(r'\s+'), ' ').trim();
      if (t.isEmpty) continue;
      final key = t.toLowerCase();
      if (seen.contains(key)) continue;
      seen.add(key);
      out.add(t);
    }
  }
  return out;
}

/// Split a people blob ("Author(s)" / "Artist(s)") into names.
List<String> splitPeople(String raw) {
  final out = <String>[];
  final seen = <String>{};
  for (final part in raw.split(RegExp(r'[,;]'))) {
    for (final sub in part.split('/')) {
      final t = decodeEntities(sub).replaceAll(RegExp(r'\s+'), ' ').trim();
      if (t.isEmpty) continue;
      if (RegExp(r'^(and|&)$', caseSensitive: false).hasMatch(t)) continue;
      final key = t.toLowerCase();
      if (seen.contains(key)) continue;
      seen.add(key);
      out.add(t);
    }
  }
  return out;
}

/// Alternative titles: Katana `<div class="alt_name">` first, then the
/// labelled "Alternative" / "Alternative Name" text (MangaTown,
/// Buddy, ManhuaHot). Returns [] when the source lists none
/// (MangaNato has no Alternative field — verified live).
List<String> altTitlesFrom(String html, {String? mainTitle}) {
  var raw = '';
  final katanaDiv = RegExp(
    r'<div class="alt_name">([\s\S]*?)</div>',
    caseSensitive: false,
  ).firstMatch(html);
  if (katanaDiv != null) {
    raw = decodeEntities(katanaDiv.group(1)!)
        .replaceAll(RegExp(r'<[^>]+>'), ' ')
        .trim();
  }
  if (raw.isEmpty) {
    raw = labelledText(html, 'Alternative Name');
  }
  if (raw.isEmpty) {
    raw = labelledText(html, 'Alternative');
  }
  if (raw.isEmpty) return [];
  final out = splitAltTitles(raw);
  if (mainTitle != null && mainTitle.isNotEmpty) {
    out.removeWhere((t) => t.toLowerCase() == mainTitle.toLowerCase());
  }
  return out;
}

/// Artist(s), separate from author: the labelled "Artist(s)" text
/// (MangaTown, Buddy, ManhuaHot MADARA) plus gallery `/artist/<slug>/`
/// links (nhentai.to / HentaiFox). Returns [] when absent.
List<String> artistsFrom(String html) {
  final out = <String>[];
  final seen = <String>{};
  void addAll(List<String> names) {
    for (final n in names) {
      final key = n.toLowerCase();
      if (key.isEmpty || seen.contains(key)) continue;
      seen.add(key);
      out.add(n);
    }
  }

  final labelled = labelledText(html, 'Artist');
  if (labelled.isNotEmpty) addAll(splitPeople(labelled));
  for (final l in anchorLinks(
    html,
    RegExp(r'/artist/[^/]+/?$', caseSensitive: false),
  )) {
    if (RegExp(r'/artists/?$', caseSensitive: false).hasMatch(l.url)) continue;
    final name = cleanGenreName(stripTags(l.text));
    if (name.isNotEmpty) addAll([normalizeGenreName(name)]);
  }
  return out;
}

/// Demographic (MangaTown: "Demographic: Shounen"). '' when absent.
String demographicFrom(String html) => labelledText(html, 'Demographic');

/// First-release year. Buddy: "Release 2022". ManhuaHot (MADARA):
/// the `release-year` summary link. '' when absent.
String releaseYearFrom(String html) {
  final madara = firstGroup(
    html,
    RegExp(
      r'release-year[^>]*>\s*<a[^>]*>(\d{4})</a>',
      caseSensitive: false,
    ),
  );
  if (madara.isNotEmpty) return madara;
  final plain = html
      .replaceAll(
          RegExp(r'<script\b[^>]*>[\s\S]*?</script>', caseSensitive: false),
          ' ')
      .replaceAll(
          RegExp(r'<style\b[^>]*>[\s\S]*?</style>', caseSensitive: false), ' ')
      .replaceAll(RegExp(r'<[^>]+>'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ');
  final m = RegExp(r'\bRelease\s*:?\s*(\d{4})\b', caseSensitive: false)
      .firstMatch(plain);
  return m != null ? m.group(1)! : '';
}
