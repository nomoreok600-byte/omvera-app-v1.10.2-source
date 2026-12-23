import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'dart:async';

import 'package:crypto/crypto.dart';
import 'package:cronet_http/cronet_http.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'html.dart';

/// The app's own image scraper: fetches image bytes STRAIGHT from source
/// sites, bypassing the backend /api/proxy/image entirely (the backend now
/// serves data only). Source hosts enforce hotlink protection, so every
/// request carries the same anti-hotlink headers the server proxy uses.
///
/// REFERENCE: the per-host Referer table below mirrors
/// backend/lib/master/resolvers.js (refererForHost) + the fallback mapping
/// in backend/server.js. If a source changes its hotlink rules, update the
/// table here to match the backend's table.

/// Desktop Chrome UA — identical to what the server proxy sends.
const String scraperUserAgent =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36';

/// Headers that beat a source host's hotlink protection for [url].
Map<String, String> imageHeaders(String url) {
  String host = '';
  try {
    host = Uri.parse(url).host.toLowerCase();
  } catch (e) { debugPrint('ignored error: $e'); }
  return {
    'User-Agent': scraperUserAgent,
    'Referer': _refererForHost(host),
    'Accept': 'image/avif,image/webp,image/apng,image/*,*/*;q=0.8',
  };
}

String _refererForHost(String h) {
  // storage.waitst.com = Manganato's new thumb host (2026-11-09, live
  // curl): same hotlink rule as 2xstorage — Referer must be exactly
  // https://www.manganato.gg/ (own-host Referer -> 403).
  if (h.contains('2xstorage') ||
      h.contains('waitst') ||
      h == 'www.manganato.gg') {
    return 'https://www.manganato.gg/';
  }
  if (h.contains('manhuahot')) return 'https://manhuahot.com/';
  if (h.contains('mangahere') ||
      h.contains('mangatown') ||
      h.contains('fmcdn') ||
      h.contains('zjcdn')) {
    return 'https://www.mangatown.com/';
  }
  if (h.contains('supercdn')) return 'https://nhentai.to/';
  if (h.contains('hentaifox')) return 'https://hentaifox.com/';
  if (h.contains('nhentaimg') || h == 'nhentai.xxx') {
    return 'https://nhentai.xxx/';
  }
  if (h == 'nhentai.to') return 'https://nhentai.to/';
  if (h.contains('hentaicdn')) return 'https://hentai2read.com/';
  if (h.contains('hentaidb') || h.contains('rapidfire')) {
    return 'https://hentaidb.xyz/';
  }
  if (h.contains('mangakatana')) return 'https://mangakatana.com/';
  if (h.contains('manhwabuddy')) return 'https://manhwabuddy.com/';
  if (h.isEmpty) return 'https://www.mangakatana.com/';
  return 'https://$h/';
}

/// Swap a Manganato 2xstorage image host between img-r1 and img-r2,
/// keeping scheme, path, query and fragment identical.
///
/// WHY (2026-11-09, live curl evidence): img-r2 is flaky — the
/// identical path 503s on img-r2 while serving 200 on img-r1 (e.g.
/// /project-mars/1/1.webp: r2 503, r1 200 with the same headers).
/// The Oct 2026 backend proxy had the same r2 -> r1 fallback.
/// Returns null when [url] is not an img-r1 / img-r2 2xstorage URL,
/// so callers can tell "no alternate host" from "swapped URL".
String? swap2xstorageHost(String url) {
  Uri uri;
  try {
    uri = Uri.parse(url);
  } catch (_) {
    return null;
  }
  final match = RegExp(r'^img-r([12])\.2xstorage\.com$').firstMatch(uri.host);
  if (match == null) return null;
  final other = match.group(1) == '1' ? 'img-r2' : 'img-r1';
  return uri.replace(host: '$other.2xstorage.com').toString();
}

/// MangaKatana image servers (v1.7.5).
///
/// LIVE EVIDENCE (2026-12-03, curl from this VM, the chapter page for
/// "The Regressed Mercenary's Machinations" ch. 83, 54 pages):
/// the site offers Server 1 / 2 / 3 — Server 1 serves the chapter's
/// images from i1.mangakatana.com, Server 2 (?sv=mk) from
/// i7.mangakatana.com, Server 3 (?sv=3) from i6.mangakatana.com.
/// Same 54 pages, same byte counts on all three — and the SAME token
/// path serves IDENTICAL bytes from any of the three hosts (an i1
/// token fetched on i7 and on i6 each returned 200 with the same
/// 346,326 B as the native i1 fetch). So the fallback is a plain
/// host swap, like the 2xstorage one above — no chapter re-fetch,
/// no new tokens needed. Only these three hosts are known: the site
/// names no others, and unlisted iN hosts are unverified, so they
/// are never tried.
///
/// ORDER: fixed server order [i1, i7, i6] excluding the current
/// host — from i1 that is [i7, i6] (i7 was fastest from the VM:
/// 1.58 s vs i6 1.77 s vs i1 3.88 s for the same 346 KB image).
/// Returns [] when [url] is not on a known Katana image host.
List<String> katanaAlternateImageUrls(String url) {
  Uri uri;
  try {
    uri = Uri.parse(url);
  } catch (_) {
    return const [];
  }
  const servers = ['i1', 'i7', 'i6'];
  final match = RegExp(r'^(i[167])\.mangakatana\.com$').firstMatch(uri.host);
  if (match == null) return const [];
  final current = match.group(1)!;
  return [
    for (final host in servers)
      if (host != current)
        uri.replace(host: '$host.mangakatana.com').toString(),
  ];
}

/// nhentai image host swap (v1.7.5).
///
/// LIVE EVIDENCE (2026-12-03, curl from this VM, the app's exact
/// headers): the reader pages serve images from supercdn.site, but
/// supercdn.site 403s ("Your request was blocked.") under EVERY
/// Referer/UA variant tried — a datacenter-IP block, not a Referer
/// issue. The SAME path on i.nhentai.net returns 200 (87,458 B and
/// 746,918 B for the two probed pages) with the nhentai.to Referer,
/// the own-host Referer, or no Referer at all. So a stalled/failed
/// supercdn.site fetch falls back to the identical path on
/// i.nhentai.net (no _refererForHost change needed — the fall-through
/// own-host Referer already serves). One direction only:
/// i.nhentai.net works, so there is nothing to fall back FROM it to.
String? swapNhentaiImageHost(String url) {
  Uri uri;
  try {
    uri = Uri.parse(url);
  } catch (_) {
    return null;
  }
  if (uri.host != 'supercdn.site') return null;
  return uri.replace(host: 'i.nhentai.net').toString();
}

/// Alternate-host URLs for [url] — the same path on a different
/// image server, in fallback order. Manganato 2xstorage: the other
/// img-rN host (one alternate). nhentai: supercdn.site ->
/// i.nhentai.net (one alternate). Katana: the other two image
/// servers (see [katanaAlternateImageUrls]). Empty when the host has
/// no alternate, so callers can tell "no fallback exists" from "the
/// fallback was tried and failed".
List<String> alternateImageHostUrls(String url) {
  final swapped = swap2xstorageHost(url);
  if (swapped != null && swapped != url) return [swapped];
  final nhentai = swapNhentaiImageHost(url);
  if (nhentai != null && nhentai != url) return [nhentai];
  return katanaAlternateImageUrls(url);
}

/// Progress callback for one image fetch: bytes received so far, and
/// the expected total when the server sent a Content-Length (null
/// for chunked responses, where only the byte count is known).
/// Reported per body chunk, so a slow download reports continuously
/// instead of only at the end.
typedef ImageFetchProgress = void Function(int receivedBytes, int? totalBytes);

/// Internal signal from [_fetchOnce]: the resume point is invalid
/// (416, or a 206 from the wrong offset) — the caller restarts the
/// download from zero instead of retrying the same Range.
class _RestartFromZero implements Exception {}

/// One in-progress [ImageScraper.fetchImage] network fetch, shared by
/// every concurrent caller for the same URL (v1.6.2). Callers that
/// arrive while the fetch runs await the same future and register
/// their progress callbacks, which all receive the chunk events.
class _InFlightImageFetch {
  _InFlightImageFetch() {
    // The creator never awaits [future] itself — it awaits the
    // network call directly and gets the error via rethrow. Without
    // a listener, a failed fetch would complete this future with an
    // error nobody handles, which Dart reports as an unhandled async
    // error and fails the test (and, on the phone, the run) even
    // though the caller already got the error. This no-op handler
    // marks the error as handled; joiners still receive it through
    // their own await of [future].
    unawaited(future.then((_) {}, onError: (_) {}));
  }

  final _completer = Completer<Uint8List>();
  Future<Uint8List> get future => _completer.future;
  final _listeners = <ImageFetchProgress>[];

  void addListener(ImageFetchProgress listener) {
    _listeners.add(listener);
  }

  void report(int received, int? total) {
    for (final listener in List.of(_listeners)) {
      try {
        listener(received, total);
      } catch (_) {
        // A progress callback must never fail the fetch.
      }
    }
  }

  void complete(Uint8List bytes) {
    if (!_completer.isCompleted) _completer.complete(bytes);
  }

  void completeError(Object error) {
    if (!_completer.isCompleted) _completer.completeError(error);
  }
}

/// Singleton image fetcher: Cronet (browser TLS fingerprint) + memory LRU +
/// disk cache. All cover and page loads go through here.
class ImageScraper {
  static final ImageScraper instance = ImageScraper._();
  ImageScraper._();

  http.Client? _client;
  http.Client get _http {
    final c = _client;
    if (c != null) return c;
    try {
      final engine = CronetEngine.build(
        cacheMode: CacheMode.memory,
        cacheMaxSize: 8 * 1024 * 1024,
        userAgent: scraperUserAgent,
        enableBrotli: true,
      );
      _client = CronetClient.fromCronetEngine(engine, closeEngine: true);
    } catch (_) {
      _client = http.Client();
    }
    return _client!;
  }

  /// Test hook: replace the HTTP client (normally Cronet) with a fake.
  /// Set back to null to restore the real client.
  @visibleForTesting
  set testClient(http.Client? client) => _client = client;

  /// Connect + response-headers budget (v1.4.4). On a slow link the
  /// headers are ~0.5 KB and arrive in under a second once the TCP
  /// connection is up; 30 s is already generous for a server that
  /// is alive at all. A dead server fails here instead of burning
  /// a whole attempt on the body timers below.
  @visibleForTesting
  static Duration connectTimeout = const Duration(seconds: 30);

  /// Stall budget (v1.4.4): the body stream may go this long without
  /// delivering ANY bytes before the attempt is abandoned and
  /// retried from the resume point. 60 s is deliberately generous:
  /// Cronet's read buffer is 10 KB, so even in the coarsest case a
  /// live 0.5 KB/s trickle delivers a chunk every ~20 s; a 60 s
  /// gap means the connection is dead, not slow. In practice TCP
  /// segments arrive every second or two at these speeds, so a
  /// live download never comes near this budget.
  @visibleForTesting
  static Duration stallTimeout = const Duration(seconds: 60);

  /// Hard cap on ONE attempt (v1.4.4). It only ever binds while
  /// bytes ARE flowing — a stalled stream is caught by
  /// [stallTimeout] first. 15 minutes covers the worst honest
  /// case (a ~300 KB page at ~0.33 KB/s); the attempt is then
  /// abandoned and the next attempt RESUMES from the bytes already
  /// received, so the cap costs a fresh connection, never the
  /// download's progress.
  @visibleForTesting
  static Duration attemptTimeout = const Duration(minutes: 15);

  /// Test hook: the raw network fetch (no memory/disk cache), so the
  /// host-fallback logic can be exercised with a fake client and no
  /// live network.
  @visibleForTesting
  Future<Uint8List> fetchNetworkForTest(String url,
          {ImageFetchProgress? onProgress}) =>
      _fetchNetwork(url, onProgress: onProgress);

  static const _memMaxEntries = 120;

  /// Byte budget for the memory cache (v1.8.2): entry count alone
  /// let 120 multi-MB pages sit in RAM. 64 MB of page bytes is
  /// plenty of look-ahead on a phone.
  static const _memMaxBytes = 64 * 1024 * 1024;
  int _memBytes = 0;
  final LinkedHashMap<String, Uint8List> _mem = LinkedHashMap();

  /// Network fetches currently in flight, keyed by URL (v1.6.2):
  /// concurrent callers for one URL share the fetch instead of each
  /// starting their own download.
  final Map<String, _InFlightImageFetch> _inFlight = {};

  /// URLs evicted by manual Retry whose disk delete may still be
  /// in flight (v1.8.2): fetchImage must not re-serve the stale
  /// disk entry the user just retried away from.
  final Set<String> _recentlyEvicted = {};

  static const _diskMaxBytes = 300 * 1024 * 1024;
  Directory? _diskDir;
  Future<Directory> _cacheDir() async {
    final d = _diskDir;
    if (d != null) return d;
    final tmp = await getTemporaryDirectory();
    final dir = Directory('${tmp.path}/xcomix_img');
    if (!await dir.exists()) await dir.create(recursive: true);
    _diskDir = dir;
    return dir;
  }

  String _diskName(String url) => '${sha256.convert(utf8.encode(url))}.img';

  void _memPut(String url, Uint8List bytes) {
    final old = _mem.remove(url);
    if (old != null) _memBytes -= old.length;
    _mem[url] = bytes;
    _memBytes += bytes.length;
    while (_mem.length > _memMaxEntries || _memBytes > _memMaxBytes) {
      final evicted = _mem.remove(_mem.keys.first);
      if (evicted == null) break;
      _memBytes -= evicted.length;
      if (_mem.isEmpty) break;
    }
  }

  void _memRemove(String url) {
    final old = _mem.remove(url);
    if (old != null) _memBytes -= old.length;
  }

  bool _diskCapRunning = false;
  DateTime? _lastDiskCapAt;

  Future<void> _enforceDiskCap(Directory dir) async {
    if (_diskCapRunning) return;
    final now = DateTime.now();
    if (_lastDiskCapAt != null &&
        now.difference(_lastDiskCapAt!) < const Duration(seconds: 30)) {
      return;
    }
    _diskCapRunning = true;
    _lastDiskCapAt = now;
    try {
      final files =
          await dir.list().where((e) => e is File).cast<File>().toList();
      int total = 0;
      final sized = <(File, int, DateTime)>[];
      for (final f in files) {
        try {
          final s = await f.stat();
          total += s.size;
          sized.add((f, s.size, s.modified));
        } catch (e) { debugPrint('ignored error: $e'); }
      }
      if (total <= _diskMaxBytes) return;
      sized.sort((a, b) => a.$3.compareTo(b.$3)); // oldest first
      for (final (f, size, _) in sized) {
        try {
          await f.delete();
        } catch (e) { debugPrint('ignored error: $e'); }
        total -= size;
        if (total <= _diskMaxBytes) break;
      }
    } catch (_) {
    } finally {
      _diskCapRunning = false;
    }
  }

  /// Evict [url] from the memory and disk caches, so the next
  /// [fetchImage] goes back to the network. A failed fetch never
  /// writes to either cache, but a fetch that returned the WRONG
  /// bytes with a 200 (an HTML error page, or a truncated image
  /// cached before v1.4.4's truncation check) would otherwise be
  /// re-served from memory/disk and fail the decode forever — and
  /// the reader's per-page Retry must be able to re-fetch for
  /// real, not re-show a cached failure. Called by the reader's
  /// retry path alongside the Flutter image-cache eviction.
  Future<void> evict(String url) async {
    if (url.isEmpty) return;
    url = httpsUpgrade(url);
    _memRemove(url);
    // v1.6.2: also drop any in-flight fetch for this URL. A manual
    // Retry must RESTART the download, not join the stalled fetch it
    // is retrying — without this, the remounted page's fetchImage
    // finds the old entry and no new network request is made (the
    // reader_deadline "Retry restarts the fetch" test). The old
    // fetch keeps running for its original caller (the background
    // loader); if it eventually succeeds its bytes are cached as
    // usual. This runs synchronously, before the first await below,
    // so a remount issued right after evict() already sees the
    // entry gone.
    _inFlight.remove(url);
    _recentlyEvicted.add(url);
    try {
      final dir = await _cacheDir();
      final file = File('${dir.path}/${_diskName(url)}');
      if (await file.exists()) await file.delete();
    } catch (e) { debugPrint('ignored error: $e'); }
  }

  /// Magic-byte image check for cache validation (v1.8.2).
  static bool _looksLikeImage(List<int> b) {
    if (b.length < 12) return false;
    if (b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF) return true; // JPEG
    if (b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47) {
      return true; // PNG
    }
    if (b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46) return true; // GIF
    if (b[0] == 0x52 && b[1] == 0x49 && b[8] == 0x57 && b[9] == 0x45) {
      return true; // WebP
    }
    if (b[4] == 0x66 && b[5] == 0x74 && b[6] == 0x79 && b[7] == 0x70) {
      return true; // AVIF/HEIF ftyp
    }
    return b[0] == 0x42 && b[1] == 0x4D; // BMP
  }

  /// Fetch image bytes for [url]: memory → disk → network (direct with
  /// anti-hotlink headers). Throws on failure. [onProgress] reports
  /// bytes as they arrive (see [ImageFetchProgress]).
  ///
  /// SCHEME (v1.4.1): the URL is upgraded http:// -> https:// BEFORE
  /// the cache lookup and the fetch. Android blocks cleartext, so an
  /// http:// image can never load on the phone even though it loads
  /// from a desktop client — the catalog already upgrades in
  /// resolveUrl, but snapshots / downloads / old cache keys can still
  /// hand this loader an http:// URL; normalizing here is the
  /// belt-and-braces that makes every image fetch https.
  Future<Uint8List> fetchImage(String url,
      {ImageFetchProgress? onProgress}) async {
    if (url.isEmpty) throw ArgumentError('empty image url');
    url = httpsUpgrade(url);

    // IN-FLIGHT DEDUP (v1.6.2): the reader's background loader, the
    // visible page's own widget, and precacheAhead can all ask for
    // the same page at once. Without dedup each caller starts its
    // own network fetch — on a ~1 KB/s pipe that triple-downloads
    // one page while the others starve. Concurrent callers now share
    // one fetch; every caller's progress callback still gets the
    // chunk events (fan-out below), so no progress pill goes quiet
    // while its bytes are actually arriving.
    //
    // The entry is claimed FIRST, before the (slow, IO-bound) cache
    // lookups: a caller whose disk check is slower than a fast
    // network fetch would otherwise join after the progress already
    // fired — or miss the entry entirely and start a second
    // download. A caller that joins while the first is still
    // checking its caches simply awaits the same future and gets
    // the same bytes, cache hit or network fetch alike.
    final existing = _inFlight[url];
    if (existing != null) {
      if (onProgress != null) existing.addListener(onProgress);
      return existing.future;
    }
    final inFlight = _InFlightImageFetch();
    if (onProgress != null) inFlight.addListener(onProgress);
    _inFlight[url] = inFlight;
    try {
      final memHit = _mem.remove(url);
      if (memHit != null) {
        _mem[url] = memHit; // refresh LRU recency (bytes unchanged)
        inFlight.complete(memHit);
        return memHit;
      }

      final dir = await _cacheDir();
      final diskFile = File('${dir.path}/${_diskName(url)}');
      if (_recentlyEvicted.remove(url)) {
        try {
          if (await diskFile.exists()) await diskFile.delete();
        } catch (e) { debugPrint('ignored error: $e'); }
      } else if (await diskFile.exists()) {
        try {
          final bytes = await diskFile.readAsBytes();
          // v1.8.2: validate before serving — a crash-truncated or
          // HTML-error file used to be returned forever. Invalid
          // cache entries are deleted and re-fetched.
          if (bytes.isNotEmpty && _looksLikeImage(bytes)) {
            _memPut(url, bytes);
            inFlight.complete(bytes);
            return bytes;
          }
          await diskFile.delete();
        } catch (e) { debugPrint('ignored error: $e'); }
      }

      final bytes = await _fetchNetwork(url, onProgress: inFlight.report);
      _memPut(url, bytes);
      try {
        // Atomic write (v1.8.2): temp file + rename, so a crash
        // mid-write never leaves a truncated cache entry. Avoid
        // flush: true fsync stalls during rapid grid scrolling.
        final tmpFile = File('${diskFile.path}.tmp');
        await tmpFile.writeAsBytes(bytes, flush: false);
        await tmpFile.rename(diskFile.path);
        unawaited(_enforceDiskCap(dir));
      } catch (e) { debugPrint('ignored error: $e'); }
      inFlight.complete(bytes);
      return bytes;
    } catch (e) {
      inFlight.completeError(e);
      rethrow;
    } finally {
      // Only remove OUR entry: evict() (manual Retry) may have
      // dropped it and a fresh fetch may have claimed the URL since
      // — removing that new entry would break dedup for the retry.
      if (identical(_inFlight[url], inFlight)) _inFlight.remove(url);
    }
  }

  /// Network fetch with retries, streamed for slow connections
  /// (v1.4.4 — the old version did one `get()` with a single
  /// 20 s timeout on the WHOLE body, so a page could never load
  /// on the user's ~1 KB/s connection: a 139 KB page needs ~2.5
  /// minutes at 0.90 KB/s, and "Retry page" just failed the same
  /// way again).
  ///
  /// WORST-CASE MATH (why these numbers, not a bigger magic
  /// timeout): a manga page is typically 100-300 KB. At the
  /// user's measured 0.90 KB/s a 139 KB page needs ~2.5 minutes
  /// of continuous downloading; at 0.50 KB/s a 300 KB page needs
  /// 10 minutes. No fixed TOTAL timeout can cover that without
  /// also letting a dead connection hang forever — so the fetch
  /// is bounded by ACTIVITY, not by total time:
  /// - connect + headers: [connectTimeout] (30 s). Headers are
  ///   ~0.5 KB; a live server answers in well under a second.
  /// - body stall: [stallTimeout] (60 s with zero bytes). Bytes
  ///   keep arriving -> the download keeps going, however slow.
  /// - one attempt: [attemptTimeout] (15 min). Only binds while
  ///   bytes flow; the next attempt resumes, never restarts.
  /// A 404 is never retried — the image genuinely does not exist.
  /// A 200 with an empty body is rejected (the i2 empty-200
  /// trap, v1.4.3), and a body that ends short of its
  /// Content-Length is rejected as truncated instead of being
  /// cached as a corrupt image.
  ///
  /// RETRY + RESUME: 3 attempts, 1 s / 2 s backoff (unchanged).
  /// Attempts 2-3 send `Range: bytes=<received>-` and append a
  /// 206 response to the bytes already received — a stall at 90%
  /// costs the remaining 10%, not a fresh full download. A server
  /// that ignores Range answers 200, and the partial bytes are
  /// discarded (appending them would corrupt the image). A 416 /
  /// wrong Content-Range restarts from zero exactly once.
  ///
  /// After the retries, a failed image falls back once per alternate
  /// host (see [alternateImageHostUrls]): *.2xstorage.com to the
  /// OTHER img-rN host (r2 <-> r1) with the same path and headers,
  /// once: img-r2 503s paths that img-r1 serves (2026-11-09 curl).
  /// MangaKatana i1/i6/i7 to the other two servers (v1.7.5 — the
  /// site's Server 1/2/3; same token path serves identical bytes
  /// from all three, verified live 2026-12-03). nhentai supercdn.site
  /// to i.nhentai.net (v1.7.5 — supercdn 403s datacenter IPs under
  /// every Referer/UA; the same path serves 200 from i.nhentai.net).
  /// A 404 never reaches the fallback (it rethrows inside the loop).
  /// Chapter pages on imgs-2 have no alternate host, so there the
  /// retries + resume are the whole recovery.
  Future<Uint8List> _fetchNetwork(String url,
      {ImageFetchProgress? onProgress}) async {
    Object? lastError;
    // Bytes accumulated across attempts: a later attempt resumes
    // from here instead of starting over.
    final received = <int>[];
    // False after a server proves it cannot resume (416, or a
    // 206 from the wrong offset): later attempts then start from
    // zero instead of re-sending a Range the server mishandles.
    var allowResume = true;
    for (var attempt = 0; attempt < 3; attempt += 1) {
      if (attempt > 0) {
        await Future.delayed(Duration(seconds: attempt));
      }
      try {
        final resumeFrom = allowResume ? received.length : 0;
        if (!allowResume) received.clear();
        await _fetchOnce(url,
            sink: received, resumeFrom: resumeFrom, onProgress: onProgress);
        return Uint8List.fromList(received);
      } on _RestartFromZero {
        // The file changed under us (416) or the server resumed
        // from the wrong offset: drop the partial bytes and retry
        // from zero. Never loops: allowResume stays false.
        received.clear();
        allowResume = false;
        lastError = HttpException('cannot resume download for $url');
      } catch (e) {
        lastError = e;
        if (e is HttpException && e.message.contains('404')) rethrow;
      }
    }
    // Alternate-host fallback (v1.4.2 2xstorage, v1.7.5 Katana): the
    // same path on another image server, one attempt each, from zero
    // (never resume across hosts — the bytes are verified identical
    // for both families, but a from-zero fetch is provably correct
    // even if a host ever served different bytes). The primary's 3
    // attempts with resume run first, so a slow-but-alive primary
    // still completes without failover; a dead primary burns at most
    // 3 stall budgets (~3 min worst case) before the first alternate
    // byte arrives. A 404 on the LAST alternate rethrows (the image
    // does not exist anywhere); a 404 on an earlier alternate just
    // moves to the next one. This runs inside _fetchNetwork, so every
    // retry path — the visible slot's manual Retry, the background
    // loader's auto-retry, precache — tries the alternates too: a
    // retry that only ever hits the same dead server is not a retry.
    final alternates = alternateImageHostUrls(url);
    for (var a = 0; a < alternates.length; a++) {
      final alternate = alternates[a];
      final fallbackBytes = <int>[];
      try {
        await _fetchOnce(alternate,
            sink: fallbackBytes, resumeFrom: 0, onProgress: onProgress);
        return Uint8List.fromList(fallbackBytes);
      } catch (e) {
        lastError = e;
        if (e is HttpException &&
            e.message.contains('404') &&
            a == alternates.length - 1) {
          rethrow;
        }
      }
    }
    throw lastError ?? HttpException('Failed to fetch $url');
  }

  /// ONE download attempt for [url]: sends a single GET (with a
  /// `Range` header when [resumeFrom] > 0) and streams the body
  /// into [sink]. The body is read chunk by chunk, so a slow
  /// connection reports progress continuously and is bounded by
  /// [stallTimeout] (no bytes for 60 s) and [attemptTimeout]
  /// (15 min per attempt) instead of one total timeout on the
  /// whole body.
  ///
  /// Throws [HttpException] on 404 (the caller never retries
  /// those), on a non-200/206 status, on a body that ends short
  /// of its Content-Length, or on an empty 200; throws
  /// [_RestartFromZero] on 416 / a wrong Content-Range (the
  /// caller restarts from zero); throws [TimeoutException] on a
  /// body stall or on the per-attempt cap. Bytes already in [sink]
  /// are kept on every failure except a 200-after-Range (the
  /// server ignored the Range, so the partial bytes do not line
  /// up with the fresh body) — so the caller can resume them.
  Future<void> _fetchOnce(
    String url, {
    required List<int> sink,
    required int resumeFrom,
    ImageFetchProgress? onProgress,
  }) async {
    final uri = Uri.parse(url);
    final headers = imageHeaders(url);
    if (resumeFrom > 0) headers['Range'] = 'bytes=$resumeFrom-';
    final request = http.Request('GET', uri)..headers.addAll(headers);
    final streamed = await _http.send(request).timeout(connectTimeout);
    final status = streamed.statusCode;
    if (status == 404) throw HttpException('HTTP 404 for $url');
    if (status == 416 && resumeFrom > 0) throw _RestartFromZero();
    int? total;
    if (status == 200) {
      // A server that ignores Range answers 200 with the whole
      // file from the start: the partial bytes do not line up
      // with this body, so drop them instead of corrupting the
      // image by appending.
      if (resumeFrom > 0) sink.clear();
      total = streamed.contentLength;
    } else if (status == 206 && resumeFrom > 0) {
      final start = _contentRangeStart(
          _headerIgnoreCase(streamed.headers, 'content-range'));
      // v1.8.2: a 206 with no parseable Content-Range cannot be
      // trusted to start at resumeFrom — appending at an assumed
      // offset corrupts the image. Restart from zero.
      if (start == null || start != resumeFrom) {
        throw _RestartFromZero();
      }
      // Content-Length on a 206 is the REMAINING length.
      final remaining = streamed.contentLength;
      total = remaining == null ? null : resumeFrom + remaining;
    } else {
      throw HttpException('HTTP $status for $url');
    }
    final started = DateTime.now();
    await for (final chunk in streamed.stream.timeout(stallTimeout)) {
      if (DateTime.now().difference(started) > attemptTimeout) {
        throw TimeoutException(
            'image fetch exceeded $attemptTimeout for $url', attemptTimeout);
      }
      sink.addAll(chunk);
      onProgress?.call(sink.length, total);
    }
    // The server closed the body: it must be complete. A short
    // body is a truncated image — reject it (and let the caller
    // resume it) instead of caching corrupt bytes that would
    // fail the decode forever.
    if (total != null && sink.length > total) {
      throw HttpException('oversized body for $url '
          '(${sink.length} of $total bytes)');
    }
    if (total != null && sink.length < total) {
      throw HttpException('truncated download for $url '
          '(${sink.length} of $total bytes)');
    }
    if (sink.isEmpty) throw HttpException('empty image for $url');
  }

  /// Start offset of a `Content-Range: bytes <start>-<end>/<total>`
  /// header, or null when the header is absent/unparseable.
  int? _contentRangeStart(String? contentRange) {
    final match = RegExp(r'^bytes (\d+)-').firstMatch(contentRange ?? '');
    if (match == null) return null;
    return int.tryParse(match.group(1)!);
  }

  /// Case-insensitive header lookup: Cronet and test fakes do not
  /// agree on header capitalisation.
  String? _headerIgnoreCase(Map<String, String> headers, String name) {
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == name) return entry.value;
    }
    return null;
  }
}

/// ImageProvider that resolves through [ImageScraper]: drop-in replacement
/// for CachedNetworkImageProvider, so precacheImage() keeps working.
class ScrapedImageProvider extends ImageProvider<ScrapedImageProvider> {
  final String url;
  final int? cacheWidth;
  const ScrapedImageProvider(this.url, {this.cacheWidth});

  @override
  Future<ScrapedImageProvider> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture<ScrapedImageProvider>(this);
  }

  @override
  ImageStreamCompleter loadImage(
      ScrapedImageProvider key, ImageDecoderCallback decode) {
    // Real download progress (v1.4.4): the fetch reports bytes as
    // they arrive, and the completer forwards them as chunk events
    // — to the reader's slot (which shows them) and to the Image
    // widget's loadingBuilder. Without this, a MultiFrame completer
    // never emits chunk events and the reader cannot tell "slowly
    // downloading" from "stuck". The controller is closed once the
    // fetch ends, success or failure.
    final chunkEvents = StreamController<ImageChunkEvent>();
    return MultiFrameImageStreamCompleter(
      codec: _loadAsync(key, decode, chunkEvents),
      scale: 1.0,
      chunkEvents: chunkEvents.stream,
      debugLabel: key.url,
    );
  }

  Future<ui.Codec> _loadAsync(
      ScrapedImageProvider key,
      ImageDecoderCallback decode,
      StreamController<ImageChunkEvent> chunkEvents) async {
    try {
      final bytes = await ImageScraper.instance.fetchImage(
        key.url,
        onProgress: (received, total) {
          chunkEvents.add(ImageChunkEvent(
            cumulativeBytesLoaded: received,
            expectedTotalBytes: total,
          ));
        },
      );
      final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      return decode(
        buffer,
        getTargetSize: key.cacheWidth == null
            ? null
            : (int intrinsicWidth, int intrinsicHeight) {
                if (intrinsicWidth <= key.cacheWidth!) {
                  return ui.TargetImageSize(
                    width: intrinsicWidth,
                    height: intrinsicHeight,
                  );
                }
                return ui.TargetImageSize(width: key.cacheWidth);
              },
      );
    } finally {
      await chunkEvents.close();
    }
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is ScrapedImageProvider &&
          other.url == url &&
          other.cacheWidth == cacheWidth);

  @override
  int get hashCode => Object.hash(url, cacheWidth);

  @override
  String toString() => 'ScrapedImageProvider("$url")';
}

/// Widget that displays a source image fetched by [ImageScraper].
/// Drop-in replacement for CachedNetworkImage with the raw source URL.
/// Loading shows a shimmer; a genuinely-failed cover shows a branded
/// placeholder (logo + optional label) — never a broken-image box.
/// Fallback initial for a title shown on a failed-cover tile (and the
/// detail hero watermark): the first ALPHANUMERIC character, uppercased.
/// The old call sites used `title[0]`, so bracket-prefixed titles like
/// "[pepper0] Family" showed "[" — a punctuation mark, not an initial.
/// Returns null when the title has no alphanumeric character at all
/// (the caller then shows the logo alone).
String? coverFallbackInitial(String title) {
  for (var i = 0; i < title.length; i++) {
    final c = title[i];
    if (RegExp(r'[A-Za-z0-9]').hasMatch(c)) return c.toUpperCase();
  }
  return null;
}

class ScrapedImage extends StatelessWidget {
  final String url;
  final BoxFit fit;
  final double? width;
  final double? height;

  /// Decode width cap for grid covers. Without it every cover is
  /// decoded at source resolution even in a ~118dp card, which is
  /// the main scroll-jank/memory cost in endless grids (v1.8.4).
  final int? cacheWidth;
  final Widget Function(BuildContext)? placeholderBuilder;
  final Widget Function(BuildContext)? errorBuilder;
  final Duration fadeInDuration;

  /// Short label shown on the fallback tile when the image cannot load
  /// (e.g. the title's first letter) — helps a failed cover still read
  /// as a card instead of an empty box.
  final String? fallbackLabel;

  /// Optional hook fired (once per failed load, post-frame) when the
  /// image cannot load. The branded fallback tile is still shown; this
  /// only lets a caller react — e.g. Home's Continue Reading card
  /// re-resolves a stale snapshot's cover (v1.4.9, Issue 7).
  final void Function()? onError;
  final FilterQuality filterQuality;

  const ScrapedImage({
    super.key,
    required this.url,
    this.fit = BoxFit.cover,
    this.width,
    this.height,
    this.cacheWidth,
    this.placeholderBuilder,
    this.errorBuilder,
    this.fadeInDuration = const Duration(milliseconds: 150),
    this.fallbackLabel,
    this.onError,
    this.filterQuality = FilterQuality.low,
  });

  @override
  Widget build(BuildContext context) {
    if (url.isEmpty) {
      return _fallback(context);
    }
    final provider = ScrapedImageProvider(url, cacheWidth: cacheWidth);
    return Image(
      image: provider,
      fit: fit,
      width: width,
      height: height,
      filterQuality: filterQuality,
      gaplessPlayback: true,
      // Keep bytes small in the image cache; pages are tall but narrow.
      loadingBuilder: (ctx, child, progress) {
        if (progress == null) return child;
        // v1.8.5: static placeholder, no animated shimmer. A
        // repeating shimmer ticker per loading cover meant dozens
        // of tickers repainting inside scrolling grids.
        return placeholderBuilder?.call(ctx) ??
            const ColoredBox(color: Color(0xFF14172A));
      },
      errorBuilder: (ctx, _, __) {
        // Fire post-frame: errorBuilder runs during build, so a caller
        // hook must never setState synchronously from here.
        final hook = onError;
        if (hook != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) => hook());
        }
        return _fallback(ctx);
      },
    );
  }

  /// Branded fallback for a cover/page that genuinely cannot load:
  /// dark panel + the XCOMIX logo mark (+ an optional short label),
  /// so the tile still reads as a designed card — never a grey box
  /// with a broken-image icon, and never an empty space.
  Widget _fallback(BuildContext context) {
    if (errorBuilder != null) return errorBuilder!(context);
    final label = fallbackLabel;
    return Container(
      color: const Color(0xFF12152A),
      alignment: Alignment.center,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Opacity(
            opacity: 0.55,
            child: Image.asset('assets/logo.png', width: 44, height: 44),
          ),
          if (label != null && label.isNotEmpty) ...[
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Text(
                label,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Color(0xFF9BA1B8),
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
