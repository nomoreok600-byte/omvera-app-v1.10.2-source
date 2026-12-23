// Pure-Dart Local Loopback Stream & Player Proxy (127.0.0.1).
// Serves same-origin player HTML for WebView HLS/MP4 playback, rewrites HLS
// manifests & segments with upstream Referer/Origin/Cookie/User-Agent headers,
// supports HTTP Range (206 Partial Content) for MP4 seeks, and converts SRT/ASS
// subtitles into WebVTT on the fly — 100% on-device.

import 'dart:async';
import 'package:flutter/foundation.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

class _ProxyRoute {
  final String upstreamUrl;
  final Map<String, String> headers;
  final bool convertSubtitleToVtt;
  final String preferredAudioLang;
  final DateTime createdAt;

  const _ProxyRoute({
    required this.upstreamUrl,
    required this.headers,
    required this.convertSubtitleToVtt,
    this.preferredAudioLang = '',
    required this.createdAt,
  });
}

/// Rewrites all resource URIs inside an HLS manifest (.m3u8) so segment, key,
/// media-rendition, and variant-playlist requests route through [buildProxyUri].
String rewriteM3u8Manifest(
  String manifest,
  Uri upstreamUri,
  String Function(Uri target) buildProxyUri,
) {
  final out = <String>[];
  for (final rawLine in manifest.split(RegExp(r'\r?\n'))) {
    final trimmed = rawLine.trim();
    if (trimmed.isEmpty) {
      out.add(rawLine);
      continue;
    }
    if (trimmed.startsWith('#')) {
      final updated = rawLine.replaceAllMapped(
        RegExp(r'URI="([^"]+)"'),
        (m) {
          final uriStr = (m.group(1) ?? '').trim();
          if (uriStr.isEmpty || uriStr.startsWith('data:')) {
            return m.group(0)!;
          }
          try {
            final abs = upstreamUri.resolve(uriStr);
            return 'URI="${buildProxyUri(abs)}"';
          } catch (_) {
            return m.group(0)!;
          }
        },
      );
      out.add(updated);
      continue;
    }
    try {
      final abs = upstreamUri.resolve(trimmed);
      out.add(buildProxyUri(abs));
    } catch (_) {
      out.add(rawLine);
    }
  }
  return out.join('\n');
}

const Map<String, String> _kHlsLangAliases = {
  'en': 'en', 'eng': 'en', 'english': 'en', 'en-us': 'en', 'en-gb': 'en',
  'hi': 'hi', 'hin': 'hi', 'hindi': 'hi', 'hi-in': 'hi', 'hnd': 'hi',
  'bn': 'bn', 'ben': 'bn', 'bangla': 'bn', 'bengali': 'bn',
  'ta': 'ta', 'tam': 'ta', 'tamil': 'ta',
  'te': 'te', 'tel': 'te', 'telugu': 'te',
  'ml': 'ml', 'mal': 'ml', 'malayalam': 'ml',
  'kn': 'kn', 'kan': 'kn', 'kannada': 'kn',
  'mr': 'mr', 'mar': 'mr', 'marathi': 'mr',
  'pa': 'pa', 'pan': 'pa', 'punjabi': 'pa',
  'ur': 'ur', 'urd': 'ur', 'urdu': 'ur',
  'gu': 'gu', 'guj': 'gu', 'gujarati': 'gu',
  'ja': 'ja', 'jp': 'ja', 'jpn': 'ja', 'japanese': 'ja',
  'ko': 'ko', 'kor': 'ko', 'korean': 'ko',
  'zh': 'zh', 'zho': 'zh', 'chi': 'zh', 'chinese': 'zh', 'mandarin': 'zh',
  'cantonese': 'zh',
  'es': 'es', 'spa': 'es', 'spanish': 'es', 'espanol': 'es', 'latino': 'es',
  'castellano': 'es',
  'fr': 'fr', 'fra': 'fr', 'fre': 'fr', 'french': 'fr', 'francais': 'fr',
  'de': 'de', 'deu': 'de', 'ger': 'de', 'german': 'de', 'deutsch': 'de',
  'it': 'it', 'ita': 'it', 'italian': 'it', 'italiano': 'it',
  'pt': 'pt', 'por': 'pt', 'portuguese': 'pt', 'portugues': 'pt',
  'ru': 'ru', 'rus': 'ru', 'russian': 'ru',
  'ar': 'ar', 'ara': 'ar', 'arabic': 'ar',
  'tr': 'tr', 'tur': 'tr', 'turkish': 'tr', 'turkce': 'tr',
  'id': 'id', 'ind': 'id', 'indonesian': 'id', 'bahasa': 'id',
  'th': 'th', 'tha': 'th', 'thai': 'th',
  'vi': 'vi', 'vie': 'vi', 'vietnamese': 'vi',
  'pl': 'pl', 'pol': 'pl', 'polish': 'pl',
  'nl': 'nl', 'nld': 'nl', 'dut': 'nl', 'dutch': 'nl',
  'tl': 'tl', 'fil': 'tl', 'tgl': 'tl', 'filipino': 'tl', 'tagalog': 'tl',
};

String _normHlsLang(String raw) {
  final c = raw.trim().toLowerCase();
  if (c.isEmpty || c == 'und' || c == 'unknown') return '';
  final direct = _kHlsLangAliases[c];
  if (direct != null) return direct;
  final base = c.split(RegExp(r'[-_\s,/;|()]+')).first;
  return _kHlsLangAliases[base] ?? '';
}

String _hlsAttrValue(String line, String attrName) {
  final m = RegExp('(?:^|[:,])$attrName="([^"]*)"', caseSensitive: false)
      .firstMatch(line);
  if (m != null) return (m.group(1) ?? '').trim();
  final u = RegExp('(?:^|[:,])$attrName=([^,\\s]+)', caseSensitive: false)
      .firstMatch(line);
  return (u?.group(1) ?? '').trim();
}

/// Parses `#EXT-X-MEDIA:TYPE=AUDIO,...` tracks from an HLS master playlist.
List<({int index, String code, String rawLang, String name, bool isDefault, String groupId})>
    parseM3u8AudioTracks(String manifest) {
  final out = <({
    int index,
    String code,
    String rawLang,
    String name,
    bool isDefault,
    String groupId,
  })>[];
  for (final rawLine in manifest.split(RegExp(r'\r?\n'))) {
    final trimmed = rawLine.trim();
    if (!trimmed.startsWith('#EXT-X-MEDIA:')) continue;
    final type = _hlsAttrValue(trimmed, 'TYPE').toUpperCase();
    if (type != 'AUDIO') continue;
    final lang = _hlsAttrValue(trimmed, 'LANGUAGE');
    final name = _hlsAttrValue(trimmed, 'NAME');
    final groupId = _hlsAttrValue(trimmed, 'GROUP-ID');
    final isDefault = _hlsAttrValue(trimmed, 'DEFAULT').toUpperCase() == 'YES';
    var code = _normHlsLang(lang);
    if (code.isEmpty) code = _normHlsLang(name);
    out.add((
      index: out.length,
      code: code,
      rawLang: lang,
      name: name,
      isDefault: isDefault,
      groupId: groupId,
    ));
  }
  return out;
}

/// Rewrites `DEFAULT=YES`/`DEFAULT=NO` flags on `#EXT-X-MEDIA:TYPE=AUDIO` lines
/// inside an HLS master playlist when a track matches [preferredAudioLang].
/// Keeps every audio track intact so the user can still switch freely.
String rewriteM3u8PreferredAudio(String manifest, String preferredAudioLang) {
  final target = _normHlsLang(preferredAudioLang);
  if (target.isEmpty) return manifest;
  final tracks = parseM3u8AudioTracks(manifest);
  if (tracks.length < 2) return manifest;

  // Group-aware rewrite: only change DEFAULT within GROUP-IDs that actually
  // contain a track matching the user's preferred language.
  final matchedGroups = <String, int>{};
  for (final t in tracks) {
    if (t.code == target && !matchedGroups.containsKey(t.groupId)) {
      matchedGroups[t.groupId] = t.index;
    }
  }
  if (matchedGroups.isEmpty) return manifest;

  final lines = manifest.split(RegExp(r'\r?\n'));
  var audioIdx = -1;
  final out = <String>[];
  for (final line in lines) {
    final trimmed = line.trim();
    if (trimmed.startsWith('#EXT-X-MEDIA:') &&
        _hlsAttrValue(trimmed, 'TYPE').toUpperCase() == 'AUDIO') {
      audioIdx++;
      final groupId = _hlsAttrValue(trimmed, 'GROUP-ID');
      final winIdx = matchedGroups[groupId];
      if (winIdx != null) {
        final isWinner = audioIdx == winIdx;
        var updated = line;
        if (RegExp(r'\bDEFAULT=(YES|NO)\b', caseSensitive: false)
            .hasMatch(updated)) {
          updated = updated.replaceAll(
            RegExp(r'\bDEFAULT=(YES|NO)\b', caseSensitive: false),
            isWinner ? 'DEFAULT=YES' : 'DEFAULT=NO',
          );
        } else {
          updated = '$updated,DEFAULT=${isWinner ? 'YES' : 'NO'}';
        }
        if (isWinner) {
          if (RegExp(r'\bAUTOSELECT=(YES|NO)\b', caseSensitive: false)
              .hasMatch(updated)) {
            updated = updated.replaceAll(
              RegExp(r'\bAUTOSELECT=(YES|NO)\b', caseSensitive: false),
              'AUTOSELECT=YES',
            );
          } else {
            updated = '$updated,AUTOSELECT=YES';
          }
        }
        out.add(updated);
        continue;
      }
    }
    out.add(line);
  }
  return out.join('\n');
}

/// Converts .srt, .ass, .ssa, or .vtt subtitle text into standards-compliant WEBVTT.
String subtitleToWebVtt(String raw, [String formatHint = '']) {
  final cleaned = raw
      .replaceFirst('\uFEFF', '')
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .trim();
  if (cleaned.isEmpty) return 'WEBVTT\n\n';
  if (cleaned.startsWith('WEBVTT')) return '$cleaned\n';

  final hint = formatHint.toLowerCase();
  if (hint == 'ass' ||
      hint == 'ssa' ||
      cleaned.contains('[Events]') ||
      RegExp(r'^Dialogue:', multiLine: true).hasMatch(cleaned)) {
    return _assToWebVtt(cleaned);
  }

  // Convert SRT (or bare timestamp cues): normalize H:MM:SS,mmm and HH:MM:SS,mmm -> HH:MM:SS.mmm.
  final vttBody = cleaned.replaceAllMapped(
    RegExp(r'(\d{1,2}):(\d{2}):(\d{2})[,.](\d{1,3})'),
    (m) {
      final h = m.group(1)!.padLeft(2, '0');
      final min = m.group(2)!;
      final sec = m.group(3)!;
      final ms = m.group(4)!.padRight(3, '0').substring(0, 3);
      return '$h:$min:$sec.$ms';
    },
  );
  return 'WEBVTT\n\n$vttBody\n';
}

String _assToWebVtt(String ass) {
  final buf = StringBuffer('WEBVTT\n\n');
  List<String>? formatFields;
  for (final line in ass.split('\n')) {
    final trimmed = line.trim();
    if (trimmed.toLowerCase().startsWith('format:') && formatFields == null) {
      formatFields = trimmed
          .substring(7)
          .split(',')
          .map((e) => e.trim().toLowerCase())
          .toList();
      continue;
    }
    if (!trimmed.toLowerCase().startsWith('dialogue:')) continue;
    final payload = trimmed.substring(9).trim();
    final fields = formatFields ??
        const [
          'layer',
          'start',
          'end',
          'style',
          'name',
          'marginl',
          'marginr',
          'marginv',
          'effect',
          'text',
        ];
    final parts = <String>[];
    var cursor = 0;
    for (var i = 0; i < fields.length - 1; i++) {
      final comma = payload.indexOf(',', cursor);
      if (comma < 0) break;
      parts.add(payload.substring(cursor, comma).trim());
      cursor = comma + 1;
    }
    parts.add(payload.substring(cursor).trim());
    if (parts.length < 3) continue;

    final startIdx = fields.indexOf('start');
    final endIdx = fields.indexOf('end');
    final textIdx = fields.indexOf('text');
    if (startIdx < 0 ||
        endIdx < 0 ||
        textIdx < 0 ||
        textIdx >= parts.length) {
      continue;
    }
    final start = _formatAssTime(parts[startIdx]);
    final end = _formatAssTime(parts[endIdx]);
    var text = parts[textIdx]
        .replaceAll(RegExp(r'\{[^}]*\}'), '')
        .replaceAll('\\N', '\n')
        .replaceAll('\\n', '\n')
        .replaceAll('\\h', ' ')
        .trim();
    if (start.isEmpty || end.isEmpty || text.isEmpty) continue;
    buf.writeln('$start --> $end');
    buf.writeln(text);
    buf.writeln();
  }
  return buf.toString();
}

String _formatAssTime(String t) {
  final m = RegExp(r'^(\d+):(\d{2}):(\d{2})[.,](\d{1,3})$').firstMatch(t.trim());
  if (m == null) return '';
  final h = m.group(1)!.padLeft(2, '0');
  final min = m.group(2)!;
  final s = m.group(3)!;
  final fracRaw = m.group(4)!;
  final ms = fracRaw.length == 2
      ? '${fracRaw}0'
      : fracRaw.padRight(3, '0').substring(0, 3);
  return '$h:$min:$s.$ms';
}

class AnimeLocalProxy {
  AnimeLocalProxy._();
  static final AnimeLocalProxy instance = AnimeLocalProxy._();

  static const String _defaultUa =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36';

  HttpServer? _server;
  int? _port;
  Future<void>? _starting;
  final HttpClient _upstream = HttpClient()
    ..connectionTimeout = const Duration(seconds: 8)
    ..idleTimeout = const Duration(seconds: 15);

  final Map<String, String> _htmlPages = {};
  final Map<String, _ProxyRoute> _routes = {};
  final Map<String, List<({int index, String code, String rawLang, String name, bool isDefault, String groupId})>>
      _m3u8AudioCache = {};
  void Function(
    String upstreamUrl,
    List<({int index, String code, String rawLang, String name, bool isDefault, String groupId})> tracks,
  )? onM3u8AudioTracks;

  List<({int index, String code, String rawLang, String name, bool isDefault, String groupId})>
      audioTracksForUrl(String url) =>
          _m3u8AudioCache[url.trim()] ?? const [];

  void _recordM3u8AudioTracks(
    String upstreamUrl,
    String effectiveUrl,
    String rawManifest,
  ) {
    final parsed = parseM3u8AudioTracks(rawManifest);
    if (parsed.isEmpty) return;
    _m3u8AudioCache[upstreamUrl] = parsed;
    if (effectiveUrl != upstreamUrl) {
      _m3u8AudioCache[effectiveUrl] = parsed;
    }
    while (_m3u8AudioCache.length > 200) {
      _m3u8AudioCache.remove(_m3u8AudioCache.keys.first);
    }
    try {
      onM3u8AudioTracks?.call(upstreamUrl, parsed);
    } catch (e) { debugPrint('ignored error: $e'); }
  }

  bool get isRunning => _server != null && _port != null;
  int? get port => _port;

  Future<int> ensureStarted() async {
    if (_port != null && _server != null) return _port!;
    if (_starting != null) {
      await _starting;
      return _port!;
    }
    final completer = Completer<void>();
    _starting = completer.future;
    try {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      _server = server;
      _port = server.port;
      server.listen(
        _handleRequest,
        onError: (_) {},
        cancelOnError: false,
      );
      completer.complete();
    } catch (e) {
      _starting = null;
      completer.completeError(e);
      rethrow;
    }
    _starting = null;
    return _port!;
  }

  /// Registers an HTML document to be served at http://127.0.0.1:<port>/player?id=...
  Future<String> registerPlayerHtml(String html) async {
    final port = await ensureStarted();
    final key = sha1.convert(utf8.encode('${DateTime.now().microsecondsSinceEpoch}:${html.length}')).toString().substring(0, 16);
    _htmlPages[key] = html;
    while (_htmlPages.length > 24) {
      _htmlPages.remove(_htmlPages.keys.first);
    }
    return 'http://127.0.0.1:$port/player?id=$key';
  }

  /// Registers an upstream media or subtitle URL with optional headers and returns
  /// a loopback proxy URL served from http://127.0.0.1:<port>/hls?t=...
  Future<String> proxyUrl(
    String upstreamUrl, {
    Map<String, String> headers = const {},
    bool convertSubtitleToVtt = false,
    String preferredAudioLang = '',
  }) async {
    final trimmed = upstreamUrl.trim();
    if (trimmed.isEmpty) return trimmed;
    final parsed = Uri.tryParse(trimmed);
    if (parsed == null ||
        (parsed.scheme != 'http' && parsed.scheme != 'https')) {
      return trimmed;
    }
    if (parsed.host == '127.0.0.1' || parsed.host == 'localhost') {
      return trimmed;
    }
    final port = await ensureStarted();
    return _registerToken(
      port,
      trimmed,
      headers: headers,
      convertSubtitleToVtt: convertSubtitleToVtt,
      preferredAudioLang: preferredAudioLang,
    );
  }

  String _registerToken(
    int port,
    String upstreamUrl, {
    Map<String, String> headers = const {},
    bool convertSubtitleToVtt = false,
    String preferredAudioLang = '',
  }) {
    final sortedKeys = headers.keys.toList()..sort();
    final sigInput =
        StringBuffer('$upstreamUrl|$convertSubtitleToVtt|$preferredAudioLang');
    for (final k in sortedKeys) {
      sigInput.write('|$k=${headers[k]}');
    }
    final token =
        sha1.convert(utf8.encode(sigInput.toString())).toString().substring(0, 20);
    _routes[token] = _ProxyRoute(
      upstreamUrl: upstreamUrl,
      headers: Map<String, String>.from(headers),
      convertSubtitleToVtt: convertSubtitleToVtt,
      preferredAudioLang: preferredAudioLang,
      createdAt: DateTime.now(),
    );
    while (_routes.length > 1200) {
      _routes.remove(_routes.keys.first);
    }
    return 'http://127.0.0.1:$port/hls?t=$token';
  }

  void _setCors(HttpResponse res) {
    res.headers.set('Access-Control-Allow-Origin', '*');
    res.headers.set('Access-Control-Allow-Methods', 'GET, HEAD, OPTIONS');
    res.headers.set('Access-Control-Allow-Headers', '*');
    res.headers.set(
      'Access-Control-Expose-Headers',
      'Content-Length, Content-Range, Accept-Ranges, Content-Type',
    );
  }

  Future<void> _handleRequest(HttpRequest req) async {
    final res = req.response;
    _setCors(res);

    if (req.method.toUpperCase() == 'OPTIONS') {
      res.statusCode = HttpStatus.noContent;
      await res.close();
      return;
    }

    try {
      final path = req.uri.path;
      if (path == '/player') {
        final id = req.uri.queryParameters['id'] ?? '';
        final html = _htmlPages[id];
        if (html == null) {
          res.statusCode = HttpStatus.notFound;
          res.write('Player session expired');
          await res.close();
          return;
        }
        res.statusCode = HttpStatus.ok;
        res.headers.contentType = ContentType.html;
        res.headers.set('Cache-Control', 'no-store');
        res.write(html);
        await res.close();
        return;
      }

      if (path == '/hls') {
        final token = req.uri.queryParameters['t'] ?? '';
        final route = _routes[token];
        if (route == null) {
          res.statusCode = HttpStatus.notFound;
          res.write('Invalid proxy token');
          await res.close();
          return;
        }
        await _proxyMediaRequest(req, res, route);
        return;
      }

      if (path.startsWith('/dash/')) {
        final rest = path.substring(6);
        final slash = rest.indexOf('/');
        final token = slash >= 0 ? rest.substring(0, slash) : rest;
        final relPath = slash >= 0 ? rest.substring(slash + 1) : '';
        final route = _routes[token];
        if (route == null) {
          res.statusCode = HttpStatus.notFound;
          res.write('Invalid dash token');
          await res.close();
          return;
        }
        final baseUri = Uri.parse(route.upstreamUrl);
        final resolved = relPath.isEmpty
            ? baseUri
            : baseUri.resolve(
                req.uri.hasQuery ? '$relPath?${req.uri.query}' : relPath,
              );
        await _proxyMediaRequest(
          req,
          res,
          _ProxyRoute(
            upstreamUrl: resolved.toString(),
            headers: route.headers,
            convertSubtitleToVtt: false,
            createdAt: route.createdAt,
          ),
        );
        return;
      }

      res.statusCode = HttpStatus.notFound;
      res.write('Not found');
      await res.close();
    } catch (e) {
      try {
        res.statusCode = HttpStatus.badGateway;
        res.write('Proxy error: $e');
        await res.close();
      } catch (e) { debugPrint('ignored error: $e'); }
    }
  }

  Future<void> _proxyMediaRequest(
    HttpRequest req,
    HttpResponse res,
    _ProxyRoute route,
  ) async {
    final targetUri = Uri.parse(route.upstreamUrl);
    final upReq = await _upstream.openUrl(
      req.method.toUpperCase() == 'HEAD' ? 'HEAD' : 'GET',
      targetUri,
    );
    upReq.followRedirects = true;
    upReq.maxRedirects = 5;

    final reqHeaders = <String, String>{
      'User-Agent': _defaultUa,
      'Accept': '*/*',
      ...route.headers,
    };
    final hasOrigin = reqHeaders.keys.any((k) => k.toLowerCase() == 'origin');
    if (!hasOrigin) {
      for (final entry in reqHeaders.entries) {
        if (entry.key.toLowerCase() == 'referer' && entry.value.isNotEmpty) {
          final refOrigin = Uri.tryParse(entry.value)?.origin;
          if (refOrigin != null && refOrigin.startsWith('http')) {
            reqHeaders['Origin'] = refOrigin;
          }
          break;
        }
      }
    }
    reqHeaders.forEach((k, v) {
      if (v.isNotEmpty) upReq.headers.set(k, v);
    });
    final rangeHeader = req.headers.value(HttpHeaders.rangeHeader);
    final ifRange = req.headers.value(HttpHeaders.ifRangeHeader);
    if (rangeHeader != null && rangeHeader.isNotEmpty) {
      upReq.headers.set(HttpHeaders.rangeHeader, rangeHeader);
    }
    if (ifRange != null && ifRange.isNotEmpty) {
      upReq.headers.set(HttpHeaders.ifRangeHeader, ifRange);
    }

    final upRes = await upReq.close().timeout(const Duration(seconds: 6));
    HttpClientResponse activeRes = upRes;

    // Many streaming CDNs reject requests carrying an unexpected Origin/Cookie
    // header while accepting Referer-only or origin-matched requests. Retry
    // cleanly on 400/401/403 so playlists AND segments both load reliably.
    if (!route.convertSubtitleToVtt &&
        (activeRes.statusCode == 400 ||
            activeRes.statusCode == 401 ||
            activeRes.statusCode == 403)) {
      String refVal = '';
      String cookieVal = '';
      String uaVal = _defaultUa;
      for (final e in reqHeaders.entries) {
        final lk = e.key.toLowerCase();
        if (lk == 'referer') refVal = e.value;
        if (lk == 'cookie') cookieVal = e.value;
        if (lk == 'user-agent' && e.value.isNotEmpty) uaVal = e.value;
      }
      final fallbackAttempts = <Map<String, String>>[
        // 1. Drop Origin, keep Referer + Cookie
        {
          'User-Agent': uaVal,
          'Accept': '*/*',
          if (refVal.isNotEmpty) 'Referer': refVal,
          if (cookieVal.isNotEmpty) 'Cookie': cookieVal,
        },
        // 2. Drop Origin & Cookie, keep Referer
        {
          'User-Agent': uaVal,
          'Accept': '*/*',
          if (refVal.isNotEmpty) 'Referer': refVal,
        },
        // 3. Match target origin directly
        {
          'User-Agent': uaVal,
          'Accept': '*/*',
          'Referer': '${targetUri.origin}/',
          'Origin': targetUri.origin,
        },
        // 4. Minimal UA + Accept only
        {
          'User-Agent': uaVal,
          'Accept': '*/*',
        },
      ];
      for (final fbHeaders in fallbackAttempts) {
        try {
          await activeRes.drain<void>();
          final retryReq = await _upstream.openUrl(
            req.method.toUpperCase() == 'HEAD' ? 'HEAD' : 'GET',
            targetUri,
          );
          retryReq.followRedirects = true;
          retryReq.maxRedirects = 5;
          fbHeaders.forEach((k, v) {
            if (v.isNotEmpty) retryReq.headers.set(k, v);
          });
          if (rangeHeader != null && rangeHeader.isNotEmpty) {
            retryReq.headers.set(HttpHeaders.rangeHeader, rangeHeader);
          }
          if (ifRange != null && ifRange.isNotEmpty) {
            retryReq.headers.set(HttpHeaders.ifRangeHeader, ifRange);
          }
          final retryRes =
              await retryReq.close().timeout(const Duration(milliseconds: 4500));
          activeRes = retryRes;
          if (retryRes.statusCode < 400 || retryRes.statusCode == 404 || retryRes.statusCode == 410) break;
        } catch (e) { debugPrint('ignored error: $e'); }
      }
    }

    final contentTypeRaw =
        activeRes.headers.value(HttpHeaders.contentTypeHeader) ?? '';
    final lowerCt = contentTypeRaw.toLowerCase();
    final lowerPath = targetUri.path.toLowerCase();

    final lowerQuery = targetUri.query.toLowerCase();
    final isLikelyBinaryVideo = lowerPath.endsWith('.mp4') ||
        lowerPath.endsWith('.m4v') ||
        lowerPath.endsWith('.webm') ||
        lowerPath.endsWith('.mkv') ||
        lowerPath.endsWith('.mov') ||
        lowerPath.endsWith('.ogv') ||
        lowerPath.endsWith('.ogg') ||
        lowerPath.endsWith('.ts') ||
        lowerPath.endsWith('.m4s');
    final isDisguisedHlsHint = !isLikelyBinaryVideo &&
        (lowerCt.contains('text/') ||
            lowerCt.contains('octet-stream') ||
            lowerCt.isEmpty) &&
        (lowerPath.contains('m3u8') ||
            lowerPath.contains('master') ||
            lowerPath.contains('playlist') ||
            lowerPath.contains('manifest') ||
            lowerPath.contains('/hls/') ||
            lowerQuery.contains('m3u8'));
    final looksLikeM3u8 = lowerPath.endsWith('.m3u8') ||
        lowerCt.contains('mpegurl') ||
        lowerCt.contains('vnd.apple.mpegurl') ||
        isDisguisedHlsHint;
    final looksLikeMpd = lowerPath.endsWith('.mpd') ||
        lowerCt.contains('dash+xml') ||
        lowerQuery.contains('format=mpd') ||
        lowerQuery.contains('type=dash');

    if (route.convertSubtitleToVtt &&
        (activeRes.statusCode == 401 || activeRes.statusCode == 403)) {
      final fallbackAttempts = <Map<String, String>>[
        {'User-Agent': _defaultUa, 'Accept': 'text/vtt,text/plain,*/*'},
        {
          'User-Agent': _defaultUa,
          'Accept': 'text/vtt,text/plain,*/*',
          'Referer': '${targetUri.origin}/',
          'Origin': targetUri.origin,
        },
      ];
      for (final fbHeaders in fallbackAttempts) {
        try {
          await activeRes.drain<void>();
          final retryReq = await _upstream.openUrl('GET', targetUri);
          retryReq.followRedirects = true;
          retryReq.maxRedirects = 5;
          fbHeaders.forEach((k, v) => retryReq.headers.set(k, v));
          final retryRes =
              await retryReq.close().timeout(const Duration(seconds: 8));
          activeRes = retryRes;
          if (retryRes.statusCode < 400) break;
        } catch (e) { debugPrint('ignored error: $e'); }
      }
    }

    if (route.convertSubtitleToVtt) {
      final bytes = await _readAllBytes(activeRes);
      final text = utf8.decode(bytes, allowMalformed: true);
      final hint = lowerPath.endsWith('.ass')
          ? 'ass'
          : lowerPath.endsWith('.ssa')
              ? 'ssa'
              : lowerPath.endsWith('.vtt')
                  ? 'vtt'
                  : 'srt';
      final vtt = subtitleToWebVtt(text, hint);
      res.statusCode =
          activeRes.statusCode >= 400 ? activeRes.statusCode : HttpStatus.ok;
      res.headers.set('Content-Type', 'text/vtt; charset=utf-8');
      res.headers.set('Cache-Control', 'public, max-age=300');
      res.add(utf8.encode(vtt));
      await res.close();
      return;
    }

    if (looksLikeM3u8 && activeRes.statusCode < 400) {
      final bytes = await _readAllBytes(activeRes);
      final rawText = utf8.decode(bytes, allowMalformed: true)
          .replaceFirst('\uFEFF', '');
      if (rawText.trimLeft().startsWith('#EXTM3U')) {
        final effectiveUri = activeRes.redirects.isNotEmpty
            ? activeRes.redirects.last.location
            : targetUri;
        _recordM3u8AudioTracks(
          route.upstreamUrl,
          effectiveUri.toString(),
          rawText,
        );
        final audioAligned = route.preferredAudioLang.isNotEmpty
            ? rewriteM3u8PreferredAudio(rawText, route.preferredAudioLang)
            : rawText;
        final rewritten = rewriteM3u8Manifest(
          audioAligned,
          effectiveUri,
          (absTarget) => _registerToken(
            _port!,
            absTarget.toString(),
            headers: route.headers,
            preferredAudioLang: route.preferredAudioLang,
          ),
        );
        res.statusCode = HttpStatus.ok;
        res.headers.set(
          'Content-Type',
          'application/vnd.apple.mpegurl; charset=utf-8',
        );
        res.headers.set('Cache-Control', 'no-cache');
        res.add(utf8.encode(rewritten));
        await res.close();
        return;
      } else {
        // Non-manifest response (rare) — write raw bytes
        res.statusCode = activeRes.statusCode;
        if (contentTypeRaw.isNotEmpty) {
          res.headers.set('Content-Type', contentTypeRaw);
        }
        res.add(bytes);
        await res.close();
        return;
      }
    }

    if (looksLikeMpd && activeRes.statusCode < 400) {
      final bytes = await _readAllBytes(activeRes);
      final rawText = utf8.decode(bytes, allowMalformed: true)
          .replaceFirst('\uFEFF', '');
      if (rawText.contains('<MPD')) {
        // Never attempt DRM-protected DASH — hand back to site player cleanly.
        if (rawText.contains('ContentProtection')) {
          res.statusCode = 451;
          res.headers.set('X-Xcomix-Drm', '1');
          res.write('DRM-protected DASH manifest');
          await res.close();
          return;
        }
        final effectiveUri = activeRes.redirects.isNotEmpty
            ? activeRes.redirects.last.location
            : targetUri;
        final baseDir = effectiveUri.resolve('./');
        final dashBaseProxy = _registerDashBase(_port!, baseDir.toString(), route.headers);
        final rewritten = _rewriteMpdBaseUrls(rawText, effectiveUri, dashBaseProxy, route.headers);
        res.statusCode = HttpStatus.ok;
        res.headers.set('Content-Type', 'application/dash+xml; charset=utf-8');
        res.headers.set('Cache-Control', 'no-cache');
        res.add(utf8.encode(rewritten));
        await res.close();
        return;
      }
      res.statusCode = activeRes.statusCode;
      if (contentTypeRaw.isNotEmpty) {
        res.headers.set('Content-Type', contentTypeRaw);
      }
      res.add(bytes);
      await res.close();
      return;
    }

    // Stream binary / MP4 / TS segments directly with Range support.
    // For small/chunked extensionless non-binary responses, peek the first
    // chunk so disguised #EXTM3U playlists still get rewritten seamlessly!
    final canPeekDisguised = req.method.toUpperCase() != 'HEAD' &&
        !isLikelyBinaryVideo &&
        activeRes.statusCode < 400 &&
        (activeRes.contentLength < 0 || activeRes.contentLength <= 2 * 1024 * 1024) &&
        (lowerCt.contains('text/') ||
            lowerCt.contains('octet-stream') ||
            lowerCt.isEmpty);
    if (canPeekDisguised) {
      final it = StreamIterator<List<int>>(activeRes);
      if (await it.moveNext()) {
        final firstChunk = it.current;
        final headText = utf8.decode(firstChunk, allowMalformed: true)
            .replaceFirst('\uFEFF', '')
            .trimLeft();
        if (headText.startsWith('#EXTM3U')) {
          final builder = BytesBuilder(copy: false)..add(firstChunk);
          while (await it.moveNext()) {
            builder.add(it.current);
            if (builder.length > 4 * 1024 * 1024) break;
          }
          await it.cancel();
          final rawText = utf8
              .decode(builder.takeBytes(), allowMalformed: true)
              .replaceFirst('\uFEFF', '');
          final effectiveUri = activeRes.redirects.isNotEmpty
              ? activeRes.redirects.last.location
              : targetUri;
          _recordM3u8AudioTracks(
            route.upstreamUrl,
            effectiveUri.toString(),
            rawText,
          );
          final audioAligned = route.preferredAudioLang.isNotEmpty
              ? rewriteM3u8PreferredAudio(rawText, route.preferredAudioLang)
              : rawText;
          final rewritten = rewriteM3u8Manifest(
            audioAligned,
            effectiveUri,
            (absTarget) => _registerToken(
              _port!,
              absTarget.toString(),
              headers: route.headers,
              preferredAudioLang: route.preferredAudioLang,
            ),
          );
          res.statusCode = HttpStatus.ok;
          res.headers.set(
            'Content-Type',
            'application/vnd.apple.mpegurl; charset=utf-8',
          );
          res.headers.set('Cache-Control', 'no-cache');
          res.add(utf8.encode(rewritten));
          await res.close();
          return;
        }
        res.statusCode = activeRes.statusCode;
        final resolvedCt = _inferContentType(contentTypeRaw, lowerPath);
        res.headers.set('Content-Type', resolvedCt);
        for (final headerName in const [
          'content-range',
          'accept-ranges',
          'content-length',
          'etag',
          'last-modified',
        ]) {
          final val = activeRes.headers.value(headerName);
          if (val != null && val.isNotEmpty) {
            res.headers.set(headerName, val);
          }
        }
        res.add(firstChunk);
        while (await it.moveNext()) {
          res.add(it.current);
        }
        await it.cancel();
        await res.close();
        return;
      }
      await it.cancel();
      res.statusCode = activeRes.statusCode;
      await res.close();
      return;
    }

    res.statusCode = activeRes.statusCode;
    final resolvedCt = _inferContentType(contentTypeRaw, lowerPath);
    res.headers.set('Content-Type', resolvedCt);
    for (final headerName in const [
      'content-range',
      'accept-ranges',
      'content-length',
      'etag',
      'last-modified',
    ]) {
      final val = activeRes.headers.value(headerName);
      if (val != null && val.isNotEmpty) {
        res.headers.set(headerName, val);
      }
    }
    if (req.method.toUpperCase() == 'HEAD') {
      await activeRes.drain<void>();
      await res.close();
      return;
    }
    await activeRes.pipe(res);
  }

  String _registerDashBase(
    int port,
    String baseDirUrl,
    Map<String, String> headers,
  ) {
    final sortedKeys = headers.keys.toList()..sort();
    final sigInput = StringBuffer('dash|$baseDirUrl');
    for (final k in sortedKeys) {
      sigInput.write('|$k=${headers[k]}');
    }
    final token =
        sha1.convert(utf8.encode(sigInput.toString())).toString().substring(0, 20);
    _routes[token] = _ProxyRoute(
      upstreamUrl: baseDirUrl,
      headers: Map<String, String>.from(headers),
      convertSubtitleToVtt: false,
      createdAt: DateTime.now(),
    );
    while (_routes.length > 1200) {
      _routes.remove(_routes.keys.first);
    }
    return 'http://127.0.0.1:$port/dash/$token/';
  }

  String _rewriteMpdBaseUrls(
    String manifest,
    Uri effectiveUri,
    String defaultDashBaseProxy,
    Map<String, String> headers,
  ) {
    var updated = manifest.replaceAllMapped(
      RegExp(r'<BaseURL>([^<]+)</BaseURL>', caseSensitive: false),
      (m) {
        final raw = (m.group(1) ?? '').trim();
        if (raw.isEmpty) return m.group(0)!;
        try {
          final abs = effectiveUri.resolve(raw);
          if (abs.scheme != 'http' && abs.scheme != 'https') return m.group(0)!;
          final urlStr = abs.toString();
          if (!urlStr.endsWith('/')) {
            return '<BaseURL>${_registerToken(_port!, urlStr, headers: headers)}</BaseURL>';
          }
          return '<BaseURL>${_registerDashBase(_port!, urlStr, headers)}</BaseURL>';
        } catch (_) {
          return m.group(0)!;
        }
      },
    );
    // If manifest has no top-level <BaseURL>, inject one so relative segments
    // resolve straight through our local CORS/header-safe /dash/<token>/ route.
    if (!RegExp(r'<BaseURL>', caseSensitive: false).hasMatch(updated)) {
      updated = updated.replaceFirstMapped(
        RegExp(r'(<MPD\b[^>]*>)', caseSensitive: false),
        (m) => '${m.group(1)}<BaseURL>$defaultDashBaseProxy</BaseURL>',
      );
    }
    return updated;
  }

  String _inferContentType(String upstreamCt, String lowerPath) {
    if (lowerPath.endsWith('.ts') || lowerPath.endsWith('.mts')) {
      return 'video/mp2t';
    }
    if (lowerPath.endsWith('.m4s')) return 'video/iso.segment';
    if (lowerPath.endsWith('.mp4')) {
      return upstreamCt.isNotEmpty && !upstreamCt.contains('octet-stream')
          ? upstreamCt
          : 'video/mp4';
    }
    if (lowerPath.endsWith('.mov')) return 'video/quicktime';
    if (lowerPath.endsWith('.webm')) return 'video/webm';
    if (lowerPath.endsWith('.mkv')) return 'video/x-matroska';
    if (lowerPath.endsWith('.ogv') || lowerPath.endsWith('.ogg')) {
      return 'video/ogg';
    }
    if (lowerPath.endsWith('.mpd')) return 'application/dash+xml';
    if (lowerPath.endsWith('.aac')) return 'audio/aac';
    if (lowerPath.endsWith('.vtt')) return 'text/vtt; charset=utf-8';
    return upstreamCt.isNotEmpty ? upstreamCt : 'application/octet-stream';
  }

  Future<Uint8List> _readAllBytes(HttpClientResponse response) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in response) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }
}
