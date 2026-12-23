// Pure-Dart Aniyomi Anime Sources (100% On-Device, Zero Backend Dependency).
// Implements KickAssAnime, AnimeHeaven, AnimeSalt, AniZone, and AniKoto
// (including pure-Dart AES-256-CBC + HMAC-SHA256 MegaPlay extraction).

import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../html.dart';
import 'anime_extensions.dart';
import 'anime_models.dart';
import 'anime_source.dart';
import 'anime_sources_extra.dart';

const String _kDefaultUa =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36';

// ===========================================================================
// Pure-Dart AES-256-CBC Decryptor (NIST FIPS-197, PKCS7)
// ===========================================================================

const List<int> _kAesSbox = [
  0x63, 0x7c, 0x77, 0x7b, 0xf2, 0x6b, 0x6f, 0xc5, 0x30, 0x01, 0x67, 0x2b, 0xfe, 0xd7, 0xab, 0x76,
  0xca, 0x82, 0xc9, 0x7d, 0xfa, 0x59, 0x47, 0xf0, 0xad, 0xd4, 0xa2, 0xaf, 0x9c, 0xa4, 0x72, 0xc0,
  0xb7, 0xfd, 0x93, 0x26, 0x36, 0x3f, 0xf7, 0xcc, 0x34, 0xa5, 0xe5, 0xf1, 0x71, 0xd8, 0x31, 0x15,
  0x04, 0xc7, 0x23, 0xc3, 0x18, 0x96, 0x05, 0x9a, 0x07, 0x12, 0x80, 0xe2, 0xeb, 0x27, 0xb2, 0x75,
  0x09, 0x83, 0x2c, 0x1a, 0x1b, 0x6e, 0x5a, 0xa0, 0x52, 0x3b, 0xd6, 0xb3, 0x29, 0xe3, 0x2f, 0x84,
  0x53, 0xd1, 0x00, 0xed, 0x20, 0xfc, 0xb1, 0x5b, 0x6a, 0xcb, 0xbe, 0x39, 0x4a, 0x4c, 0x58, 0xcf,
  0xd0, 0xef, 0xaa, 0xfb, 0x43, 0x4d, 0x33, 0x85, 0x45, 0xf9, 0x02, 0x7f, 0x50, 0x3c, 0x9f, 0xa8,
  0x51, 0xa3, 0x40, 0x8f, 0x92, 0x9d, 0x38, 0xf5, 0xbc, 0xb6, 0xda, 0x21, 0x10, 0xff, 0xf3, 0xd2,
  0xcd, 0x0c, 0x13, 0xec, 0x5f, 0x97, 0x44, 0x17, 0xc4, 0xa7, 0x7e, 0x3d, 0x64, 0x5d, 0x19, 0x73,
  0x60, 0x81, 0x4f, 0xdc, 0x22, 0x2a, 0x90, 0x88, 0x46, 0xee, 0xb8, 0x14, 0xde, 0x5e, 0x0b, 0xdb,
  0xe0, 0x32, 0x3a, 0x0a, 0x49, 0x06, 0x24, 0x5c, 0xc2, 0xd3, 0xac, 0x62, 0x91, 0x95, 0xe4, 0x79,
  0xe7, 0xc8, 0x37, 0x6d, 0x8d, 0xd5, 0x4e, 0xa9, 0x6c, 0x56, 0xf4, 0xea, 0x65, 0x7a, 0xae, 0x08,
  0xba, 0x78, 0x25, 0x2e, 0x1c, 0xa6, 0xb4, 0xc6, 0xe8, 0xdd, 0x74, 0x1f, 0x4b, 0xbd, 0x8b, 0x8a,
  0x70, 0x3e, 0xb5, 0x66, 0x48, 0x03, 0xf6, 0x0e, 0x61, 0x35, 0x57, 0xb9, 0x86, 0xc1, 0x1d, 0x9e,
  0xe1, 0xf8, 0x98, 0x11, 0x69, 0xd9, 0x8e, 0x94, 0x9b, 0x1e, 0x87, 0xe9, 0xce, 0x55, 0x28, 0xdf,
  0x8c, 0xa1, 0x89, 0x0d, 0xbf, 0xe6, 0x42, 0x68, 0x41, 0x99, 0x2d, 0x0f, 0xb0, 0x54, 0xbb, 0x16,
];

const List<int> _kAesInvSbox = [
  0x52, 0x09, 0x6a, 0xd5, 0x30, 0x36, 0xa5, 0x38, 0xbf, 0x40, 0xa3, 0x9e, 0x81, 0xf3, 0xd7, 0xfb,
  0x7c, 0xe3, 0x39, 0x82, 0x9b, 0x2f, 0xff, 0x87, 0x34, 0x8e, 0x43, 0x44, 0xc4, 0xde, 0xe9, 0xcb,
  0x54, 0x7b, 0x94, 0x32, 0xa6, 0xc2, 0x23, 0x3d, 0xee, 0x4c, 0x95, 0x0b, 0x42, 0xfa, 0xc3, 0x4e,
  0x08, 0x2e, 0xa1, 0x66, 0x28, 0xd9, 0x24, 0xb2, 0x76, 0x5b, 0xa2, 0x49, 0x6d, 0x8b, 0xd1, 0x25,
  0x72, 0xf8, 0xf6, 0x64, 0x86, 0x68, 0x98, 0x16, 0xd4, 0xa4, 0x5c, 0xcc, 0x5d, 0x65, 0xb6, 0x92,
  0x6c, 0x70, 0x48, 0x50, 0xfd, 0xed, 0xb9, 0xda, 0x5e, 0x15, 0x46, 0x57, 0xa7, 0x8d, 0x9d, 0x84,
  0x90, 0xd8, 0xab, 0x00, 0x8c, 0xbc, 0xd3, 0x0a, 0xf7, 0xe4, 0x58, 0x05, 0xb8, 0xb3, 0x45, 0x06,
  0xd0, 0x2c, 0x1e, 0x8f, 0xca, 0x3f, 0x0f, 0x02, 0xc1, 0xaf, 0xbd, 0x03, 0x01, 0x13, 0x8a, 0x6b,
  0x3a, 0x91, 0x11, 0x41, 0x4f, 0x67, 0xdc, 0xea, 0x97, 0xf2, 0xcf, 0xce, 0xf0, 0xb4, 0xe6, 0x73,
  0x96, 0xac, 0x74, 0x22, 0xe7, 0xad, 0x35, 0x85, 0xe2, 0xf9, 0x37, 0xe8, 0x1c, 0x75, 0xdf, 0x6e,
  0x47, 0xf1, 0x1a, 0x71, 0x1d, 0x29, 0xc5, 0x89, 0x6f, 0xb7, 0x62, 0x0e, 0xaa, 0x18, 0xbe, 0x1b,
  0xfc, 0x56, 0x3e, 0x4b, 0xc6, 0xd2, 0x79, 0x20, 0x9a, 0xdb, 0xc0, 0xfe, 0x78, 0xcd, 0x5a, 0xf4,
  0x1f, 0xdd, 0xa8, 0x33, 0x88, 0x07, 0xc7, 0x31, 0xb1, 0x12, 0x10, 0x59, 0x27, 0x80, 0xec, 0x5f,
  0x60, 0x51, 0x7f, 0xa9, 0x19, 0xb5, 0x4a, 0x0d, 0x2d, 0xe5, 0x7a, 0x9f, 0x93, 0xc9, 0x9c, 0xef,
  0xa0, 0xe0, 0x3b, 0x4d, 0xae, 0x2a, 0xf5, 0xb0, 0xc8, 0xeb, 0xbb, 0x3c, 0x83, 0x53, 0x99, 0x61,
  0x17, 0x2b, 0x04, 0x7e, 0xba, 0x77, 0xd6, 0x26, 0xe1, 0x69, 0x14, 0x63, 0x55, 0x21, 0x0c, 0x7d,
];

const List<int> _kRcon = [0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80];

int _xtime(int a) => ((a << 1) ^ ((a & 0x80) != 0 ? 0x1b : 0)) & 0xff;

int _gfMul(int a, int b) {
  var p = 0;
  var aa = a;
  var bb = b;
  for (var i = 0; i < 8; i++) {
    if ((bb & 1) != 0) p ^= aa;
    aa = _xtime(aa);
    bb >>= 1;
  }
  return p & 0xff;
}

Uint8List _aes256KeyExpansion(Uint8List key) {
  final w = Uint8List(240);
  w.setRange(0, 32, key);
  var i = 8; // word index (each word = 4 bytes)
  while (i < 60) {
    final prev = (i - 1) * 4;
    var t0 = w[prev];
    var t1 = w[prev + 1];
    var t2 = w[prev + 2];
    var t3 = w[prev + 3];
    if (i % 8 == 0) {
      final tmp = t0;
      t0 = _kAesSbox[t1] ^ _kRcon[(i ~/ 8) - 1];
      t1 = _kAesSbox[t2];
      t2 = _kAesSbox[t3];
      t3 = _kAesSbox[tmp];
    } else if (i % 8 == 4) {
      t0 = _kAesSbox[t0];
      t1 = _kAesSbox[t1];
      t2 = _kAesSbox[t2];
      t3 = _kAesSbox[t3];
    }
    final cur = i * 4;
    final back = (i - 8) * 4;
    w[cur] = w[back] ^ t0;
    w[cur + 1] = w[back + 1] ^ t1;
    w[cur + 2] = w[back + 2] ^ t2;
    w[cur + 3] = w[back + 3] ^ t3;
    i++;
  }
  return w;
}

void _addRoundKey(Uint8List state, Uint8List roundKeys, int round) {
  final off = round * 16;
  for (var i = 0; i < 16; i++) {
    state[i] ^= roundKeys[off + i];
  }
}

void _invSubBytes(Uint8List s) {
  for (var i = 0; i < 16; i++) {
    s[i] = _kAesInvSbox[s[i]];
  }
}

void _invShiftRows(Uint8List s) {
  // State is column-major: index = r + 4*c
  // Row 1: right shift by 1
  var tmp = s[13];
  s[13] = s[9];
  s[9] = s[5];
  s[5] = s[1];
  s[1] = tmp;

  // Row 2: right shift by 2
  tmp = s[2];
  s[2] = s[10];
  s[10] = tmp;
  tmp = s[6];
  s[6] = s[14];
  s[14] = tmp;

  // Row 3: right shift by 3 (left shift by 1)
  tmp = s[3];
  s[3] = s[7];
  s[7] = s[11];
  s[11] = s[15];
  s[15] = tmp;
}

void _invMixColumns(Uint8List s) {
  for (var c = 0; c < 4; c++) {
    final i = c * 4;
    final a0 = s[i];
    final a1 = s[i + 1];
    final a2 = s[i + 2];
    final a3 = s[i + 3];
    s[i] = _gfMul(0x0e, a0) ^ _gfMul(0x0b, a1) ^ _gfMul(0x0d, a2) ^ _gfMul(0x09, a3);
    s[i + 1] = _gfMul(0x09, a0) ^ _gfMul(0x0e, a1) ^ _gfMul(0x0b, a2) ^ _gfMul(0x0d, a3);
    s[i + 2] = _gfMul(0x0d, a0) ^ _gfMul(0x09, a1) ^ _gfMul(0x0e, a2) ^ _gfMul(0x0b, a3);
    s[i + 3] = _gfMul(0x0b, a0) ^ _gfMul(0x0d, a1) ^ _gfMul(0x09, a2) ^ _gfMul(0x0e, a3);
  }
}

/// Pure-Dart AES-256-CBC decryption with strict PKCS7 unpadding.
/// Returns `null` if padding or lengths are invalid.
Uint8List? aes256CbcDecrypt(Uint8List ciphertext, Uint8List key, Uint8List iv) {
  if (ciphertext.isEmpty ||
      ciphertext.length % 16 != 0 ||
      key.length != 32 ||
      iv.length != 16) {
    return null;
  }
  final roundKeys = _aes256KeyExpansion(key);
  final out = Uint8List(ciphertext.length);
  var prev = iv;

  for (var offset = 0; offset < ciphertext.length; offset += 16) {
    final block = Uint8List.fromList(ciphertext.sublist(offset, offset + 16));
    final state = Uint8List.fromList(block);

    _addRoundKey(state, roundKeys, 14);
    for (var r = 13; r >= 1; r--) {
      _invShiftRows(state);
      _invSubBytes(state);
      _addRoundKey(state, roundKeys, r);
      _invMixColumns(state);
    }
    _invShiftRows(state);
    _invSubBytes(state);
    _addRoundKey(state, roundKeys, 0);

    for (var i = 0; i < 16; i++) {
      out[offset + i] = state[i] ^ prev[i];
    }
    prev = block;
  }

  final pad = out.last;
  if (pad < 1 || pad > 16 || pad > out.length) return null;
  for (var i = out.length - pad; i < out.length; i++) {
    if (out[i] != pad) return null;
  }
  return Uint8List.sublistView(out, 0, out.length - pad);
}

// ===========================================================================
// Shared Scraper Helpers & MegaPlay Extractor
// ===========================================================================

List<String> extractJsStringLiterals(String script) {
  final out = <String>[];
  final seen = <String>{};
  var i = 0;
  var prev = '';
  while (i < script.length) {
    final ch = script[i];
    if (ch == '/' && i + 1 < script.length && script[i + 1] == '/') {
      final nl = script.indexOf('\n', i + 2);
      if (nl < 0) break;
      i = nl + 1;
      continue;
    }
    if (ch == '/' && i + 1 < script.length && script[i + 1] == '*') {
      final end = script.indexOf('*/', i + 2);
      if (end < 0) break;
      i = end + 2;
      continue;
    }
    if (ch == '/' &&
        prev.isNotEmpty &&
        '=(:,[!&|?{};'.contains(prev)) {
      i++;
      var inClass = false;
      while (i < script.length) {
        if (script[i] == '\\') {
          i += 2;
          continue;
        }
        if (script[i] == '[') inClass = true;
        if (script[i] == ']') inClass = false;
        if (script[i] == '/' && !inClass) {
          i++;
          while (i < script.length && RegExp(r'[a-zA-Z]').hasMatch(script[i])) {
            i++;
          }
          break;
        }
        i++;
      }
      continue;
    }
    if (ch == "'" || ch == '"') {
      final quote = ch;
      final buf = StringBuffer();
      i++;
      while (i < script.length && script[i] != quote) {
        if (script[i] == '\\' && i + 1 < script.length) {
          buf.write(script[i++]);
        }
        buf.write(script[i++]);
      }
      final decoded = _decodeJsEscapes(buf.toString());
      if (seen.add(decoded)) out.add(decoded);
      i++;
      continue;
    }
    if (ch == '`') {
      i++;
      while (i < script.length && script[i] != '`') {
        i += script[i] == '\\' ? 2 : 1;
      }
      i++;
      continue;
    }
    if (ch.trim().isNotEmpty) prev = ch;
    i++;
  }
  return out;
}

String _decodeJsEscapes(String value) {
  return value.replaceAllMapped(
    RegExp(r'''\\u([\dA-Fa-f]{4})|\\x([\dA-Fa-f]{2})|\\([\\'"bnfrtv0])'''),
    (m) {
      if (m.group(1) != null) {
        return String.fromCharCode(int.parse(m.group(1)!, radix: 16));
      }
      if (m.group(2) != null) {
        return String.fromCharCode(int.parse(m.group(2)!, radix: 16));
      }
      return switch (m.group(3)) {
        'b' => '\b',
        'n' => '\n',
        'f' => '\f',
        'r' => '\r',
        't' => '\t',
        'v' => '\v',
        '0' => '\x00',
        final other => other ?? '',
      };
    },
  );
}

String? _extractJsConst(String script, String name) {
  final m = RegExp(
    '(?:const|let|var)\\s+$name\\s*=\\s*(?:"([^"\\\\]*(?:\\\\.[^"\\\\]*)*)"|\'([^\'\\\\]*(?:\\\\.[^\'\\\\]*)*)\')',
  ).firstMatch(script);
  final raw = m?.group(1) ?? m?.group(2);
  if (raw == null || raw.isEmpty) return null;
  return _decodeJsEscapes(raw);
}

String? decryptMegaPlayEnc(String encValue, String script) {
  if (encValue.trim().isEmpty) return null;
  Uint8List encrypted;
  try {
    encrypted = base64Url.decode(base64Url.normalize(encValue.trim()));
  } catch (_) {
    return null;
  }
  if (encrypted.isEmpty || encrypted.length % 16 != 0) return null;

  String? tryDecrypt(Uint8List key, Uint8List iv) {
    final plainBytes = aes256CbcDecrypt(encrypted, key, iv);
    if (plainBytes == null) return null;
    try {
      final decoded = jsonDecode(utf8.decode(plainBytes));
      if (decoded is Map) {
        final src = decoded['file'] ??
            decoded['url'] ??
            (decoded['sources'] is Map
                ? (decoded['sources'] as Map)['file']
                : (decoded['sources'] is List &&
                        (decoded['sources'] as List).isNotEmpty &&
                        (decoded['sources'] as List).first is Map)
                    ? ((decoded['sources'] as List).first as Map)['file']
                    : null);
        if (src is String && src.startsWith('http')) return src;
      }
    } catch (e) { debugPrint('ignored error: $e'); }
    return null;
  }

  // Fast path: named constants from e1-player.min.js (SOURCE_ENC_KEY / SOURCE_ENC_IV).
  final namedKey = _extractJsConst(script, 'SOURCE_ENC_KEY');
  final namedIv = _extractJsConst(script, 'SOURCE_ENC_IV');
  if (namedKey != null && namedIv != null) {
    final kb = utf8.encode(namedKey);
    final ib = utf8.encode(namedIv);
    final kPad = Uint8List(32)
      ..setRange(0, math.min(32, kb.length), kb);
    final iPad = Uint8List(16)
      ..setRange(0, math.min(16, ib.length), ib);
    final hit = tryDecrypt(kPad, iPad);
    if (hit != null) return hit;
  }

  // Fallback scan over JS string literals.
  final strings = extractJsStringLiterals(script);
  final keyCands = <Uint8List>[];
  final ivCands = <Uint8List>[];
  for (final s in strings) {
    final b = utf8.encode(s);
    if (b.isNotEmpty && b.length <= 32) {
      final padded = Uint8List(32)..setRange(0, b.length, b);
      keyCands.add(padded);
      if (b.length == 16) ivCands.add(Uint8List.fromList(b));
    }
  }
  for (final key in keyCands) {
    for (final iv in ivCands) {
      final hit = tryDecrypt(key, iv);
      if (hit != null) return hit;
    }
  }
  return null;
}

String signMegaPlayUrl(String url, String signingKey) {
  if (url.isEmpty ||
      signingKey.isEmpty ||
      RegExp(r'[?&]token=', caseSensitive: false).hasMatch(url)) {
    return url;
  }
  final m = RegExp(r'/([a-f0-9]{32})/([a-f0-9]{32})/', caseSensitive: false)
      .firstMatch(url);
  if (m == null) return url;
  final pathKey = '${m.group(1)!.toLowerCase()}/${m.group(2)!.toLowerCase()}';
  final exp = (DateTime.now().millisecondsSinceEpoch ~/ 1000) + 90;
  final payload = '$exp|$pathKey';
  final hmac = Hmac(sha256, utf8.encode(signingKey));
  final sigBytes = hmac.convert(utf8.encode(payload)).bytes;
  final sigB64 = base64Url.encode(sigBytes).replaceAll('=', '');
  final payloadB64 = base64Url.encode(utf8.encode(payload)).replaceAll('=', '');
  final token = '$payloadB64.$sigB64';
  final uri = Uri.parse(url);
  return uri
      .replace(queryParameters: {...uri.queryParameters, 'token': token})
      .toString();
}

String _withMegaPlayAudioType(String url, String audio) {
  final norm = audio.toLowerCase() == 'dub' ? 'dub' : 'sub';
  if (!RegExp(r'/master\.m3u8(?:\?|$)', caseSensitive: false).hasMatch(url) ||
      RegExp(r'[?&]t=', caseSensitive: false).hasMatch(url)) {
    return url;
  }
  final uri = Uri.parse(url);
  return uri
      .replace(queryParameters: {...uri.queryParameters, 't': norm})
      .toString();
}

typedef MegaPlayResult = ({
  String origin,
  List<String> sources,
  List<AnimeSubtitle> subtitles,
  AnimeSkipSegment? intro,
  AnimeSkipSegment? outro,
});

/// Shared MegaPlay extractor used by AniKoto, AnimeSuge, and AnimeSalt.
/// Decrypts `enc` via e1-player.min.js (AES-256-CBC), signs CDN tokens
/// (HMAC-SHA256), appends `t=sub|dub`, and preserves WebVTT subtitles even if
/// direct HLS decryption fails.
Future<MegaPlayResult?> extractMegaPlayStream(
  http.Client client,
  String embedUrl, {
  String referer = 'https://anikototv.bz/',
  String audio = 'sub',
}) async {
  try {
    final pageUri = Uri.parse(embedUrl);
    if (!RegExp(r'megaplay\.[^/]+/stream/', caseSensitive: false)
        .hasMatch(embedUrl)) {
      return null;
    }
    final pageRes = await client.get(
      pageUri,
      headers: {
        'User-Agent': _kDefaultUa,
        'Accept': 'text/html,*/*',
        'Referer': referer,
      },
    ).timeout(const Duration(seconds: 7));
    if (pageRes.statusCode != 200) return null;
    final fileId =
        RegExp(r'''data-id=["']([^"']+)["']''', caseSensitive: false)
            .firstMatch(pageRes.body)
            ?.group(1);
    if (fileId == null || fileId.isEmpty) return null;

    final scriptUrls = RegExp(
      r'''<script[^>]+src=["']([^"']+)["']''',
      caseSensitive: false,
    )
        .allMatches(pageRes.body)
        .map((m) => pageUri.resolve(m.group(1) ?? '').toString())
        .where((u) => u.startsWith(pageUri.origin))
        .toList();

    final scripts = await Future.wait(scriptUrls.map((u) async {
      try {
        final r = await client.get(Uri.parse(u), headers: {
          'User-Agent': _kDefaultUa,
          'Referer': embedUrl,
        }).timeout(const Duration(seconds: 7));
        return r.statusCode == 200 ? (url: u, body: r.body) : null;
      } catch (_) {
        return null;
      }
    }));

    // Prefer e1-player.min.js (contains SOURCE_ENC_KEY, SOURCE_ENC_IV, CDN_TOKEN_SECRET)
    // over newclient.min.js which also mentions getSources/AES-CBC.
    String? clientScript;
    for (final s in scripts) {
      if (s == null) continue;
      if (s.body.contains('SOURCE_ENC_KEY') ||
          s.body.contains('decryptSourcesEnc')) {
        clientScript = s.body;
        break;
      }
    }
    if (clientScript == null) {
      for (final s in scripts) {
        if (s != null &&
            RegExp(r'getSources', caseSensitive: false).hasMatch(s.body) &&
            RegExp(r'AES-CBC', caseSensitive: false).hasMatch(s.body)) {
          clientScript = s.body;
          break;
        }
      }
    }

    final routeSet = <String>{'stream/getSources'};
    if (clientScript != null) {
      for (final v in extractJsStringLiterals(clientScript)) {
        if (RegExp(r'^stream/getSources[\w/-]*$', caseSensitive: false)
            .hasMatch(v)) {
          routeSet.add(v);
        }
      }
    }
    final routes = routeSet.toList()
      ..sort((a, b) => a.length.compareTo(b.length));
    final legacyRoute = routes.first;
    final modernRoute = routes.length > 1 ? routes.last : legacyRoute;

    Future<Map<String, dynamic>?> fetchRoute(String path) async {
      final u = pageUri
          .resolve('/$path')
          .replace(queryParameters: {'id': fileId});
      try {
        final r = await client.get(u, headers: {
          'User-Agent': _kDefaultUa,
          'Accept': 'application/json,*/*',
          'Referer': embedUrl,
          'X-Requested-With': 'XMLHttpRequest',
        }).timeout(const Duration(seconds: 7));
        if (r.statusCode != 200) return null;
        final j = jsonDecode(r.body);
        return j is Map ? j.cast<String, dynamic>() : null;
      } catch (_) {
        return null;
      }
    }

    final legacyData = await fetchRoute(legacyRoute);
    final modernData =
        modernRoute == legacyRoute ? null : await fetchRoute(modernRoute);

    final signingKey = clientScript != null
        ? (_extractJsConst(clientScript, 'CDN_TOKEN_SECRET') ?? '')
        : '';

    final sources = <String>[];
    for (final data in [legacyData, modernData]) {
      if (data == null) continue;
      final sMap = data['sources'];
      var src = sMap is Map
          ? '${sMap['file'] ?? ''}'.trim()
          : (sMap is List && sMap.isNotEmpty && sMap.first is Map)
              ? '${(sMap.first as Map)['file'] ?? ''}'.trim()
              : '';
      if (src.isEmpty && data['enc'] is String && clientScript != null) {
        src = decryptMegaPlayEnc('${data['enc']}', clientScript) ?? '';
      }
      if (src.isNotEmpty && src.startsWith('http')) {
        if (signingKey.isNotEmpty) {
          src = signMegaPlayUrl(src, signingKey);
        }
        src = _withMegaPlayAudioType(src, audio);
        if (!sources.contains(src)) sources.add(src);
      }
    }

    final meta = legacyData ?? modernData ?? const <String, dynamic>{};
    final subs = <AnimeSubtitle>[];
    final seenSub = <String>{};
    for (final data in [legacyData, modernData]) {
      if (data == null) continue;
      for (final t in ((data['tracks'] as List?) ?? const []).whereType<Map>()) {
        final url = '${t['file'] ?? ''}'.trim();
        if (url.isEmpty ||
            '${t['kind'] ?? 'captions'}'.toLowerCase() == 'thumbnails' ||
            !seenSub.add(url)) {
          continue;
        }
        final label = '${t['label'] ?? 'English'}'.trim();
        subs.add(AnimeSubtitle(
          url: url,
          label: label.isNotEmpty ? label : 'English',
          lang: label.toLowerCase(),
          format: url.toLowerCase().contains('.srt') ? 'srt' : 'vtt',
          isDefault: t['default'] == true,
        ));
      }
    }

    AnimeSkipSegment? intro;
    AnimeSkipSegment? outro;
    if (meta['intro'] is Map) {
      final s = (meta['intro']['start'] as num?)?.toInt() ?? 0;
      final e = (meta['intro']['end'] as num?)?.toInt() ?? 0;
      if (e > s) intro = AnimeSkipSegment(start: s, end: e);
    }
    if (meta['outro'] is Map) {
      final s = (meta['outro']['start'] as num?)?.toInt() ?? 0;
      final e = (meta['outro']['end'] as num?)?.toInt() ?? 0;
      if (e > s) outro = AnimeSkipSegment(start: s, end: e);
    }

    if (sources.isEmpty && subs.isEmpty && intro == null && outro == null) {
      return null;
    }
    return (
      origin: pageUri.origin,
      sources: sources,
      subtitles: subs,
      intro: intro,
      outro: outro,
    );
  } catch (_) {
    return null;
  }
}

// ===========================================================================
// 1. KickAssAnime (kaa.lt) — Aniyomi id: 2081771513481539599
// ===========================================================================

class KickAssAnimeSource extends AnimeHttpSource {
  KickAssAnimeSource({http.Client? client})
      : _client = client ?? http.Client();

  final http.Client _client;

  @override
  String get id => '2081771513481539599';
  @override
  String get pkg => 'eu.kanade.tachiyomi.animeextension.en.kickassanime';
  @override
  String get name => 'KickAssAnime';
  @override
  String get baseUrl => 'https://kaa.al';
  @override
  bool get supportsDub => true;
  @override
  int get priority => 95;

  static const String _hlsBase = 'https://hls.krussdomi.com/manifest';
  static const Map<String, String> _jsonHeaders = {
    'User-Agent': _kDefaultUa,
    'Accept': 'application/json',
  };

  @override
  Future<AnimesPage> getPopularAnime(int page) async {
    return _fetchCatalogPage('/api/show/popular?page=$page');
  }

  @override
  Future<AnimesPage> getLatestUpdates(int page) async {
    return _fetchCatalogPage('/api/show/recent?page=$page');
  }

  Future<AnimesPage> _fetchCatalogPage(String path) async {
    try {
      final res = await _client
          .get(Uri.parse('$baseUrl$path'), headers: _jsonHeaders)
          .timeout(const Duration(seconds: 9));
      if (res.statusCode == 200) {
        final decoded = jsonDecode(res.body);
        final list = decoded is Map
            ? (decoded['result'] as List? ?? const [])
            : (decoded is List ? decoded : const []);
        final animes = parseSearchItems(list);
        if (animes.isNotEmpty) {
          return AnimesPage(animes, animes.length >= 16);
        }
      }
    } catch (e) { debugPrint('ignored error: $e'); }
    // Fallback to fsearch if show/popular is rate-limited
    return getSearchAnime(1, 'a');
  }

  @override
  Future<AnimesPage> getSearchAnime(int page, String query) async {
    try {
      final res = await _client
          .post(
            Uri.parse('$baseUrl/api/fsearch'),
            headers: {..._jsonHeaders, 'Content-Type': 'application/json'},
            body: jsonEncode({'page': page, 'query': query}),
          )
          .timeout(const Duration(seconds: 9));
      if (res.statusCode != 200) return AnimesPage.empty;
      final decoded = jsonDecode(res.body);
      final list = decoded is Map ? (decoded['result'] as List? ?? const []) : const [];
      final animes = parseSearchItems(list);
      return AnimesPage(animes, animes.length >= 20);
    } catch (_) {
      return AnimesPage.empty;
    }
  }

  List<SAnime> parseSearchItems(List<dynamic> list) {
    final out = <SAnime>[];
    for (final raw in list.whereType<Map>()) {
      final m = raw.cast<String, dynamic>();
      final slug = '${m['slug'] ?? ''}'.trim();
      final title = '${m['title_en'] ?? m['title'] ?? ''}'.trim();
      if (slug.isEmpty || title.isEmpty) continue;
      final poster = m['poster'];
      var thumb = '';
      if (poster is Map && poster['hq'] != null) {
        thumb = '$baseUrl/image/poster/${poster['hq']}.${poster['formats']?.first ?? 'webp'}';
      } else if (poster is String && poster.startsWith('http')) {
        thumb = poster;
      }
      out.add(SAnime(
        url: '/api/show/$slug',
        title: title,
        thumbnailUrl: thumb,
        description: '${m['synopsis'] ?? ''}',
        genre: ((m['genres'] as List?) ?? const []).map((e) => '$e').join(', '),
        status: '${m['status'] ?? ''}',
        sourceId: id,
        sourceName: name,
        year: (m['year'] as num?)?.toInt(),
        format: '${m['type'] ?? ''}'.toUpperCase(),
        episodeCount: (m['episode_count'] as num?)?.toInt(),
      ));
    }
    return out;
  }

  @override
  Future<SAnime> getAnimeDetails(SAnime anime) async {
    try {
      final slug = anime.url.split('/').last;
      final res = await _client
          .get(Uri.parse('$baseUrl/api/show/$slug'), headers: _jsonHeaders)
          .timeout(const Duration(seconds: 9));
      if (res.statusCode != 200) return anime;
      final m = (jsonDecode(res.body) as Map).cast<String, dynamic>();
      final poster = m['poster'];
      var thumb = anime.thumbnailUrl;
      if (poster is Map && poster['hq'] != null) {
        thumb = '$baseUrl/image/poster/${poster['hq']}.webp';
      }
      return SAnime(
        url: anime.url,
        title: '${m['title_en'] ?? m['title'] ?? anime.title}'.trim(),
        thumbnailUrl: thumb,
        description: '${m['synopsis'] ?? anime.description}',
        genre: ((m['genres'] as List?) ?? const []).map((e) => '$e').join(', '),
        status: '${m['status'] ?? anime.status}',
        sourceId: id,
        sourceName: name,
        year: (m['year'] as num?)?.toInt() ?? anime.year,
        format: '${m['type'] ?? anime.format}'.toUpperCase(),
        episodeCount: (m['episode_count'] as num?)?.toInt() ?? anime.episodeCount,
      );
    } catch (_) {
      return anime;
    }
  }

  @override
  Future<List<SEpisode>> getEpisodeList(SAnime anime) async {
    final slug = anime.url.split('/').last;
    try {
      final infoRes = await _client
          .get(Uri.parse('$baseUrl/api/show/$slug'), headers: _jsonHeaders)
          .timeout(const Duration(seconds: 9));
      Map<String, dynamic>? showInfo;
      if (infoRes.statusCode == 200) {
        showInfo = (jsonDecode(infoRes.body) as Map).cast<String, dynamic>();
      }
      final locales = ((showInfo?['locales'] as List?) ?? const [])
          .map((e) => '$e')
          .toList();
      final hasDub = locales.contains('en-US');

      if ('${showInfo?['type'] ?? ''}'.toLowerCase() == 'movie') {
        final watchUri = '${showInfo?['watch_uri'] ?? ''}';
        final m = RegExp(r'/(ep-(\d+)-([a-f0-9]+))$', caseSensitive: false)
            .firstMatch(watchUri);
        if (m != null) {
          return [
            SEpisode(
              url: '$slug/${m.group(1)}',
              name: anime.title,
              episodeNumber: 1,
              hasSub: true,
              hasDub: hasDub,
            ),
          ];
        }
      }

      final firstRes = await _client
          .get(
            Uri.parse('$baseUrl/api/show/$slug/episodes?ep=1&lang=ja-JP'),
            headers: _jsonHeaders,
          )
          .timeout(const Duration(seconds: 9));
      if (firstRes.statusCode != 200) return const [];
      final firstJson = (jsonDecode(firstRes.body) as Map).cast<String, dynamic>();
      final pages = (firstJson['pages'] as List?) ?? const [];
      final allRaw = <dynamic>[...(firstJson['result'] as List? ?? const [])];

      if (pages.length > 1) {
        final extras = await Future.wait(pages.skip(1).map((pg) async {
          if (pg is! Map) return const <dynamic>[];
          final eps = pg['eps'];
          if (eps is! List || eps.isEmpty) return const <dynamic>[];
          try {
            final r = await _client
                .get(
                  Uri.parse(
                      '$baseUrl/api/show/$slug/episodes?ep=${eps.first}&lang=ja-JP'),
                  headers: _jsonHeaders,
                )
                .timeout(const Duration(seconds: 8));
            if (r.statusCode != 200) return const <dynamic>[];
            return ((jsonDecode(r.body) as Map)['result'] as List?) ?? const [];
          } catch (_) {
            return const <dynamic>[];
          }
        }));
        for (final batch in extras) {
          allRaw.addAll(batch);
        }
      }

      final out = <SEpisode>[];
      final seen = <int>{};
      for (final raw in allRaw.whereType<Map>()) {
        final epNum = (raw['episode_number'] as num?)?.toDouble();
        final epSlug = '${raw['slug'] ?? ''}'.trim();
        if (epNum == null || epSlug.isEmpty) continue;
        final intNum = epNum.round();
        if (!seen.add(intNum)) continue;
        out.add(SEpisode(
          url: '$slug/ep-$intNum-$epSlug',
          name: '${raw['title'] ?? 'Episode $intNum'}'.trim().isEmpty
              ? 'Episode $intNum'
              : '${raw['title']}'.trim(),
          episodeNumber: epNum,
          hasSub: true,
          hasDub: hasDub,
        ));
      }
      out.sort((a, b) => a.episodeNumber.compareTo(b.episodeNumber));
      return out;
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<List<AnimeVideo>> getVideoList(
    SEpisode episode, {
    String audio = 'sub',
  }) async {
    final normAudio = audio == 'dub' ? 'dub' : 'sub';
    if (normAudio == 'dub' && !episode.hasDub) return const [];
    final parts = episode.url.split('/');
    if (parts.length < 2) return const [];
    final slug = parts[0];
    var fullEpSlug = parts[1];
    final targetLang = normAudio == 'dub' ? 'en-US' : 'ja-JP';

    try {
      // When DUB is requested, resolve the actual en-US episode slug instead
      // of reusing the ja-JP slug from getEpisodeList().
      if (normAudio == 'dub') {
        final epNum = episode.intNumber;
        final dubListRes = await _client
            .get(
              Uri.parse('$baseUrl/api/show/$slug/episodes?ep=$epNum&lang=en-US'),
              headers: _jsonHeaders,
            )
            .timeout(const Duration(seconds: 7));
        if (dubListRes.statusCode != 200) return const [];
        final dubJson = jsonDecode(dubListRes.body);
        final list = dubJson is Map ? (dubJson['result'] as List? ?? const []) : const [];
        String? foundDubSlug;
        for (final raw in list.whereType<Map>()) {
          final n = (raw['episode_number'] as num?)?.round();
          if (n == epNum) {
            final s = '${raw['slug'] ?? ''}'.trim();
            if (s.isNotEmpty) {
              foundDubSlug = 'ep-$epNum-$s';
              break;
            }
          }
        }
        if (foundDubSlug == null) return const [];
        fullEpSlug = foundDubSlug;
      }

      final res = await _client
          .get(
            Uri.parse('$baseUrl/api/show/$slug/episode/$fullEpSlug'),
            headers: _jsonHeaders,
          )
          .timeout(const Duration(seconds: 8));
      if (res.statusCode != 200) return const [];
      final data = (jsonDecode(res.body) as Map).cast<String, dynamic>();
      final respLang = '${data['language'] ?? ''}'.trim();
      if (normAudio == 'dub' &&
          respLang.isNotEmpty &&
          !respLang.toLowerCase().startsWith('en')) {
        return const [];
      }
      if (normAudio == 'sub' &&
          respLang.isNotEmpty &&
          respLang.toLowerCase().startsWith('en')) {
        return const [];
      }
      final servers = (data['servers'] as List?) ?? const [];
      final out = <AnimeVideo>[];
      for (final raw in servers.whereType<Map>()) {
        final src = '${raw['src'] ?? ''}';
        final m = RegExp(r'[?&]id=([^&]+)').firstMatch(src);
        if (m == null) continue;
        final serverName = '${raw['name'] ?? 'KAA'}'.trim();
        out.add(AnimeVideo(
          url: '$_hlsBase/${m.group(1)}/master.m3u8',
          quality: '${serverName.isNotEmpty ? serverName : 'KAA'} ${normAudio.toUpperCase()}',
          headers: const {'Referer': 'https://krussdomi.com/'},
          audio: normAudio,
          type: 'hls',
        ));
      }
      if (out.isEmpty && targetLang == 'en-US') return const [];
      return out;
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<List<SEpisode>> resolveEpisodesForTitle({
    required AnimeTitle anime,
    List<String> titles = const [],
    int? expectedEpisodes,
    int? malId,
    int prequelOffset = 0,
  }) async {
    final queries = buildTitleSearchQueries(anime, titles);
    final candidates = <String, ({Map<String, dynamic> raw, double score})>{};

    for (final q in queries.take(4)) {
      try {
        final res = await _client
            .post(
              Uri.parse('$baseUrl/api/fsearch'),
              headers: {..._jsonHeaders, 'Content-Type': 'application/json'},
              body: jsonEncode({'page': 1, 'query': q}),
            )
            .timeout(const Duration(seconds: 8));
        if (res.statusCode != 200) continue;
        final decoded = jsonDecode(res.body);
        final list =
            decoded is Map ? (decoded['result'] as List? ?? const []) : const [];
        for (final item in list.whereType<Map>()) {
          final m = item.cast<String, dynamic>();
          final slug = '${m['slug'] ?? ''}'.trim();
          final title = '${m['title_en'] ?? m['title'] ?? ''}'.trim();
          if (slug.isEmpty || title.isEmpty) continue;
          final sc = titleScore(
            queryTitles: queries,
            candidateTitle: title,
            targetYear: anime.seasonYear,
            candidateYear: (m['year'] as num?)?.toInt(),
            targetEpisodes: expectedEpisodes ?? anime.episodes,
            candidateEpisodes: (m['episode_count'] as num?)?.toInt(),
          );
          if (sc >= 0.58) {
            final prev = candidates[slug];
            if (prev == null || sc > prev.score) {
              candidates[slug] = (raw: m, score: sc);
            }
          }
        }
        if (candidates.values.any((c) => c.score >= 0.88)) break;
      } catch (e) { debugPrint('ignored error: $e'); }
    }
    if (candidates.isEmpty) return const [];
    final sorted = candidates.values.toList()
      ..sort((a, b) => b.score.compareTo(a.score));
    final bestSlug = '${sorted.first.raw['slug']}';
    return getEpisodeList(SAnime(
      url: '/api/show/$bestSlug',
      title: '${sorted.first.raw['title_en'] ?? anime.title}',
      sourceId: id,
      sourceName: name,
    ));
  }
}

// ===========================================================================
// 2. AnimeHeaven (animeheaven.me) — Aniyomi id: 8357740258782507555
// ===========================================================================

class AnimeHeavenSource extends AnimeHttpSource {
  AnimeHeavenSource({http.Client? client})
      : _client = client ?? http.Client();

  final http.Client _client;
  final Map<String, String> _cookies = {};

  @override
  String get id => '8357740258782507555';
  @override
  String get pkg => 'eu.kanade.tachiyomi.animeextension.en.animeheaven';
  @override
  String get name => 'AnimeHeaven';
  @override
  String get baseUrl => 'https://animeheaven.me';
  @override
  bool get supportsDub => false;
  @override
  int get priority => 80;

  Map<String, String> _headers({String? referer, String? keyCookie}) {
    final jar = Map<String, String>.from(_cookies);
    if (keyCookie != null && keyCookie.isNotEmpty) {
      jar['key'] = keyCookie;
    }
    final cookieStr =
        jar.entries.map((e) => '${e.key}=${e.value}').join('; ');
    return {
      'User-Agent': _kDefaultUa,
      'Accept':
          'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
      'Accept-Language': 'en-US,en;q=0.9',
      'Referer': referer ?? '$baseUrl/',
      if (cookieStr.isNotEmpty) 'Cookie': cookieStr,
    };
  }

  void _captureCookies(http.Response res) {
    final raw = res.headers['set-cookie'];
    if (raw == null || raw.isEmpty) return;
    for (final part in raw.split(',')) {
      final pair = part.split(';').first.trim();
      final eq = pair.indexOf('=');
      if (eq <= 0) continue;
      final k = pair.substring(0, eq).trim();
      final v = pair.substring(eq + 1).trim();
      if (v.isNotEmpty) _cookies[k] = v;
    }
  }

  Future<String> _fetchHtml(
    String path, {
    String? referer,
    String? keyCookie,
  }) async {
    final uri = Uri.parse(baseUrl).resolve(path);
    final res = await _client
        .get(uri, headers: _headers(referer: referer, keyCookie: keyCookie))
        .timeout(const Duration(seconds: 9));
    _captureCookies(res);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('AnimeHeaven HTTP ${res.statusCode}');
    }
    return res.body;
  }

  static List<SAnime> parseSearchHtml(
    String html, {
    String base = 'https://animeheaven.me',
    String sourceId = '8357740258782507555',
    String sourceName = 'AnimeHeaven',
  }) {
    final out = <SAnime>[];
    final seen = <String>{};
    for (final m in RegExp(r'<a\b([^>]*)>([\s\S]*?)</a>', caseSensitive: false)
        .allMatches(html)) {
      final attrs = m.group(1) ?? '';
      final href = decodeEntities(extractAttr(attrs, 'href'));
      if (!href.toLowerCase().contains('anime.php?')) continue;
      final qIdx = href.indexOf('?');
      final idPart = qIdx >= 0 ? href.substring(qIdx + 1).trim() : '';
      if (idPart.isEmpty || !seen.add(idPart)) continue;
      final inner = m.group(2) ?? '';
      final fastName = RegExp(
        r'''<([a-z][a-z0-9]*)\b[^>]*class=["'][^"']*\bfastname\b[^"']*["'][^>]*>([\s\S]*?)</\1>''',
        caseSensitive: false,
      ).firstMatch(inner)?.group(2);
      final imgTag =
          RegExp(r'<img\b([^>]*)>', caseSensitive: false).firstMatch(inner)?.group(0) ??
              '';
      final title = (fastName != null ? stripTags(fastName) : '').trim().isNotEmpty
          ? stripTags(fastName!)
          : decodeEntities(extractAttr(imgTag, 'alt')).trim();
      if (title.isEmpty) continue;
      final src = extractAttr(imgTag, 'src');
      out.add(SAnime(
        url: '/anime.php?$idPart',
        title: title,
        thumbnailUrl: src.isNotEmpty ? resolveUrl(base, src) : '',
        sourceId: sourceId,
        sourceName: sourceName,
      ));
    }
    return out;
  }

  static List<SEpisode> parseEpisodesHtml(String html, String animeUrl) {
    final out = <SEpisode>[];
    final byNum = <int, SEpisode>{};
    for (final m in RegExp(r'<a\b([^>]*)>([\s\S]*?)</a>', caseSensitive: false)
        .allMatches(html)) {
      final attrs = m.group(1) ?? '';
      final inner = m.group(2) ?? '';
      final text = stripTags(inner);
      final mouse = extractAttr(attrs, 'onmouseover');
      final click = extractAttr(attrs, 'onclick');
      final href = extractAttr(attrs, 'href');
      final combined = '$mouse $click $href';
      if (!RegExp(r'(?:gate[ha]\s*\(|gate\.php|episode)', caseSensitive: false)
          .hasMatch('$combined $text')) {
        continue;
      }
      final keyMatch = RegExp(r'''gate[ha]\s*\(\s*["']([^"']+)["']''',
              caseSensitive: false)
          .firstMatch(combined) ??
          RegExp(r'''gate[ha]\s*\(\s*([^,)\s]+)''', caseSensitive: false)
              .firstMatch(combined) ??
          RegExp(r'''[?&](?:key|id)=([^&#]+)''', caseSensitive: false)
              .firstMatch(href);
      final keyRaw = keyMatch?.group(1) ?? '';
      final watch2 = RegExp(
        r'''<[^>]*class=["'][^"']*\bwatch2\b[^"']*["'][^>]*>([\s\S]*?)</[^>]+>''',
        caseSensitive: false,
      ).firstMatch(inner)?.group(1);
      final numStr = (watch2 != null ? stripTags(watch2) : '').trim().isNotEmpty
          ? stripTags(watch2!)
          : (RegExp(r'episode\s*(\d+)', caseSensitive: false)
                  .firstMatch(text)
                  ?.group(1) ??
              RegExp(r'^(\d+)$').firstMatch(text.trim())?.group(1) ??
              '');
      final epNum = int.tryParse(numStr.replaceFirst(RegExp(r'^0+(\d)'), r'$1'));
      if (keyRaw.isEmpty || epNum == null || epNum < 1) continue;
      String decodedKey;
      try {
        decodedKey = Uri.decodeComponent(keyRaw);
      } catch (_) {
        decodedKey = keyRaw;
      }
      byNum[epNum] = SEpisode(
        url: 'gate:$decodedKey|$animeUrl',
        name: 'Episode $epNum',
        episodeNumber: epNum.toDouble(),
        hasSub: true,
        hasDub: false,
      );
    }
    out.addAll(byNum.values);
    out.sort((a, b) => a.episodeNumber.compareTo(b.episodeNumber));
    return out;
  }

  static bool isLikelyPlaceholderVideoUrl(String url) {
    final lower = url.toLowerCase();
    return RegExp(
      r'(/|_|-)(logo|bumper|intro|placeholder|dummy|sample|coming[-_]?soon|no[-_]?video|error|404|notice)(\b|/|_|-|\.)',
      caseSensitive: false,
    ).hasMatch(lower);
  }

  static List<String> parseGateSourcesHtml(String html) {
    if (RegExp(r'watch\s+episode\s+on\s+animeheaven\.me', caseSensitive: false)
        .hasMatch(stripTags(html))) {
      return const [];
    }
    final sources = <String>[];
    final seen = <String>{};
    for (final v in RegExp(r'<video\b[\s\S]*?</video>', caseSensitive: false)
        .allMatches(html)) {
      for (final s in RegExp(r'<source\b([^>]*)>', caseSensitive: false)
          .allMatches(v.group(0) ?? '')) {
        var src = decodeEntities(extractAttr(s.group(0) ?? '', 'src')).trim();
        if (src.startsWith('//')) src = 'https:$src';
        if (src.startsWith('http') && seen.add(src)) {
          sources.add(src);
        }
      }
    }
    final nonPlaceholder =
        sources.where((s) => !isLikelyPlaceholderVideoUrl(s)).toList();
    final filtered = nonPlaceholder.isNotEmpty ? nonPlaceholder : sources;
    filtered.sort((a, b) {
      final ap = isLikelyPlaceholderVideoUrl(a) ? 1 : 0;
      final bp = isLikelyPlaceholderVideoUrl(b) ? 1 : 0;
      if (ap != bp) return ap - bp;
      final am = a.toLowerCase().contains('.mp4') ? 1 : 0;
      final bm = b.toLowerCase().contains('.mp4') ? 1 : 0;
      return bm - am;
    });
    return filtered;
  }

  @override
  Future<AnimesPage> getPopularAnime(int page) async {
    try {
      final html = await _fetchHtml(page <= 1 ? '/popular.php' : '/popular.php?p=$page');
      final list = parseSearchHtml(html, base: baseUrl, sourceId: id, sourceName: name);
      return AnimesPage(list, list.length >= 16);
    } catch (_) {
      return AnimesPage.empty;
    }
  }

  @override
  Future<AnimesPage> getLatestUpdates(int page) async {
    try {
      final html = await _fetchHtml(page <= 1 ? '/new.php' : '/new.php?p=$page');
      final list = parseSearchHtml(html, base: baseUrl, sourceId: id, sourceName: name);
      if (list.isNotEmpty) return AnimesPage(list, list.length >= 16);
      final homeHtml = await _fetchHtml('/');
      final homeList = parseSearchHtml(homeHtml, base: baseUrl, sourceId: id, sourceName: name);
      return AnimesPage(homeList, false);
    } catch (_) {
      return AnimesPage.empty;
    }
  }

  @override
  Future<AnimesPage> getSearchAnime(int page, String query) async {
    try {
      final q = Uri.encodeQueryComponent(query);
      final html = await _fetchHtml('/fastsearch.php?xhr=1&s=$q');
      var list = parseSearchHtml(html, base: baseUrl, sourceId: id, sourceName: name);
      if (list.isEmpty) {
        final compact = query.replaceAll(RegExp(r'[^a-zA-Z0-9\s]'), '').trim();
        if (compact.length >= 3 && compact != query) {
          final h2 = await _fetchHtml('/fastsearch.php?xhr=1&s=${Uri.encodeQueryComponent(compact)}');
          list = parseSearchHtml(h2, base: baseUrl, sourceId: id, sourceName: name);
        }
      }
      return AnimesPage(list, false);
    } catch (_) {
      return AnimesPage.empty;
    }
  }

  @override
  Future<SAnime> getAnimeDetails(SAnime anime) async => anime;

  @override
  Future<List<SEpisode>> getEpisodeList(SAnime anime) async {
    try {
      final html = await _fetchHtml(anime.url);
      return parseEpisodesHtml(html, anime.url);
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<List<AnimeVideo>> getVideoList(
    SEpisode episode, {
    String audio = 'sub',
  }) async {
    if (!episode.url.startsWith('gate:')) return const [];
    final rest = episode.url.substring(5);
    final pipe = rest.indexOf('|');
    final gateKey = pipe >= 0 ? rest.substring(0, pipe) : rest;
    final animePath = pipe >= 0 ? rest.substring(pipe + 1) : '/';
    try {
      final html = await _fetchHtml(
        '/gate.php',
        referer: '$baseUrl$animePath',
        keyCookie: gateKey,
      );
      final srcs = parseGateSourcesHtml(html);
      return [
        for (var i = 0; i < srcs.length; i++)
          AnimeVideo(
            url: srcs[i],
            quality: i == 0 ? 'AnimeHeaven HD' : 'AnimeHeaven Mirror ${i + 1}',
            headers: {'Referer': '$baseUrl/'},
            audio: 'sub',
            type: srcs[i].toLowerCase().contains('.m3u8') ? 'hls' : 'mp4',
          ),
      ];
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<List<SEpisode>> resolveEpisodesForTitle({
    required AnimeTitle anime,
    List<String> titles = const [],
    int? expectedEpisodes,
    int? malId,
    int prequelOffset = 0,
  }) async {
    final queries = buildTitleSearchQueries(anime, titles);
    final found = <String, ({SAnime item, double score})>{};
    for (final q in queries.take(4)) {
      final page = await getSearchAnime(1, q);
      for (final item in page.animes) {
        if (RegExp(r'\(dub\)|-dub\b', caseSensitive: false).hasMatch(item.title)) {
          continue;
        }
        final sc = titleScore(
          queryTitles: queries,
          candidateTitle: item.title,
          targetYear: anime.seasonYear,
        );
        if (sc >= 0.62) {
          final prev = found[item.url];
          if (prev == null || sc > prev.score) {
            found[item.url] = (item: item, score: sc);
          }
        }
      }
      if (found.values.any((c) => c.score >= 0.9)) break;
    }
    if (found.isEmpty) return const [];
    final sorted = found.values.toList()
      ..sort((a, b) => b.score.compareTo(a.score));
    return getEpisodeList(sorted.first.item);
  }
}

// ===========================================================================
// 3. AnimeSalt (animesalt.cx) — Aniyomi id: 2506580508258452219
// ===========================================================================

class AnimeSaltSource extends AnimeHttpSource {
  AnimeSaltSource({http.Client? client})
      : _client = client ?? http.Client();

  final http.Client _client;

  @override
  String get id => '2506580508258452219';
  @override
  String get pkg => 'eu.kanade.tachiyomi.animeextension.en.animesalt';
  @override
  String get name => 'AnimeSalt';
  @override
  String get baseUrl => 'https://animesalt.cx';
  @override
  bool get supportsDub => true;
  @override
  bool get supportsHindi => true;
  @override
  int get priority => 85;

  Map<String, String> _headers([String? referer]) => {
        'User-Agent': _kDefaultUa,
        'Accept': 'text/html,application/xhtml+xml,application/json,*/*;q=0.8',
        'Accept-Language': 'en-US,en;q=0.9',
        'Referer': referer ?? '$baseUrl/',
      };

  static List<SAnime> parseSearchHtml(
    String html, {
    String base = 'https://animesalt.cx',
    String sourceId = '2506580508258452219',
    String sourceName = 'AnimeSalt',
  }) {
    final out = <SAnime>[];
    final seen = <String>{};
    for (final m in RegExp(r'<article\b[^>]*>[\s\S]*?</article>', caseSensitive: false)
        .allMatches(html)) {
      final block = m.group(0) ?? '';
      final link = RegExp(
        r'''<a\b[^>]*href=["'][^"']*/series/[^"']+["'][^>]*>''',
        caseSensitive: false,
      ).firstMatch(block)?.group(0);
      if (link == null) continue;
      final href = resolveUrl(base, decodeEntities(extractAttr(link, 'href')));
      final slugMatch = RegExp(r'/series/([^/]+)').firstMatch(href);
      final slug = slugMatch?.group(1) ?? '';
      if (slug.isEmpty || !seen.add(slug)) continue;
      final heading = RegExp(r'<h[1-6]\b[^>]*>([\s\S]*?)</h[1-6]>', caseSensitive: false)
          .firstMatch(block)
          ?.group(1);
      final title = stripTags(heading ?? extractAttr(link, 'title')).trim().isNotEmpty
          ? stripTags(heading ?? extractAttr(link, 'title')).trim()
          : slug.replaceAll('-', ' ');
      final imgTag = RegExp(r'<img\b([^>]*)>', caseSensitive: false).firstMatch(block)?.group(0) ?? '';
      final src = extractAttr(imgTag, 'data-src').isNotEmpty
          ? extractAttr(imgTag, 'data-src')
          : extractAttr(imgTag, 'src');
      out.add(SAnime(
        url: '/series/$slug/',
        title: title,
        thumbnailUrl: src.isNotEmpty ? resolveUrl(base, src) : '',
        sourceId: sourceId,
        sourceName: sourceName,
      ));
    }
    return out;
  }

  static List<({int season, String post, String label})> parseSeasonOptionsHtml(
      String html) {
    final out = <({int season, String post, String label})>[];
    for (final m in RegExp(
      r'''<a\b[^>]*class=["'][^"']*\bseason-btn\b[^"']*["'][^>]*>([\s\S]*?)</a>''',
      caseSensitive: false,
    ).allMatches(html)) {
      final full = m.group(0) ?? '';
      final season = int.tryParse(extractAttr(full, 'data-season'));
      final post = extractAttr(full, 'data-post');
      final label = stripTags(m.group(1) ?? '');
      if (post.isEmpty || season == null || season < 0) continue;
      out.add((season: season, post: post, label: label));
    }
    return out;
  }

  static List<SEpisode> parseEpisodeLinksHtml(String html, String base) {
    final seen = <String>{};
    final out = <SEpisode>[];
    for (final m in RegExp(r'<a\b[^>]*>', caseSensitive: false).allMatches(html)) {
      final tag = m.group(0) ?? '';
      final href = resolveUrl(base, decodeEntities(extractAttr(tag, 'href')));
      final slug = RegExp(r'/episode/([^/]+)').firstMatch(href)?.group(1) ?? '';
      if (slug.isEmpty || !seen.add(slug)) continue;
      final coord = RegExp(r'(?:^|[-/])(\d+)x(\d+(?:\.\d+)?)(?:$|[-/])',
              caseSensitive: false)
          .firstMatch(slug);
      final epNum = coord != null
          ? (double.tryParse(coord.group(2) ?? '') ?? (out.length + 1).toDouble())
          : (out.length + 1).toDouble();
      final titleAttr = stripTags(extractAttr(tag, 'title'));
      out.add(SEpisode(
        url: '/episode/$slug/',
        name: titleAttr.isNotEmpty ? titleAttr : 'Episode ${epNum.round()}',
        episodeNumber: epNum,
        hasSub: true,
        hasDub: false,
      ));
    }
    out.sort((a, b) => a.episodeNumber.compareTo(b.episodeNumber));
    return out;
  }

  @override
  Future<AnimesPage> getPopularAnime(int page) async {
    try {
      final path = page <= 1 ? '/series/' : '/series/page/$page/';
      final res = await _client
          .get(Uri.parse('$baseUrl$path'), headers: _headers())
          .timeout(const Duration(seconds: 9));
      if (res.statusCode != 200) return AnimesPage.empty;
      final items = parseSearchHtml(res.body, base: baseUrl, sourceId: id, sourceName: name);
      return AnimesPage(items, items.length >= 12);
    } catch (_) {
      return AnimesPage.empty;
    }
  }

  @override
  Future<AnimesPage> getLatestUpdates(int page) async {
    try {
      final path = page <= 1 ? '/' : '/page/$page/';
      final res = await _client
          .get(Uri.parse('$baseUrl$path'), headers: _headers())
          .timeout(const Duration(seconds: 9));
      if (res.statusCode != 200) return AnimesPage.empty;
      final items = parseSearchHtml(res.body, base: baseUrl, sourceId: id, sourceName: name);
      return AnimesPage(items, items.length >= 10);
    } catch (_) {
      return AnimesPage.empty;
    }
  }

  @override
  Future<AnimesPage> getSearchAnime(int page, String query) async {
    try {
      final url = '$baseUrl/?s=${Uri.encodeQueryComponent(query)}';
      final res = await _client
          .get(Uri.parse(url), headers: _headers())
          .timeout(const Duration(seconds: 9));
      if (res.statusCode != 200) return AnimesPage.empty;
      final items = parseSearchHtml(res.body, base: baseUrl, sourceId: id, sourceName: name);
      return AnimesPage(items, false);
    } catch (_) {
      return AnimesPage.empty;
    }
  }

  @override
  Future<SAnime> getAnimeDetails(SAnime anime) async => anime;

  @override
  Future<List<SEpisode>> getEpisodeList(SAnime anime) async {
    final pageUrl = resolveUrl(baseUrl, anime.url);
    try {
      final res = await _client
          .get(Uri.parse(pageUrl), headers: _headers())
          .timeout(const Duration(seconds: 9));
      if (res.statusCode != 200) return const [];
      final html = res.body;
      final options = parseSeasonOptionsHtml(html);
      if (options.isEmpty) {
        return parseEpisodeLinksHtml(html, baseUrl);
      }
      final action = RegExp(r'\?action=([a-z0-9_]+)&season=', caseSensitive: false)
              .firstMatch(html)
              ?.group(1) ??
          'action_select_season';
      final ajaxPath = RegExp(r'''["']url["']\s*:\s*["']([^"']*admin-ajax\.php[^"']*)''',
                  caseSensitive: false)
              .firstMatch(html)
              ?.group(1) ??
          '/wp-admin/admin-ajax.php';
      final ajaxUrl = resolveUrl(baseUrl, ajaxPath);

      final all = <SEpisode>[];
      final seenUrls = <String>{};
      for (final opt in options) {
        String sHtml;
        if (opt.season == 0 || opt.post.isEmpty) {
          sHtml = html;
        } else {
          final u = Uri.parse(ajaxUrl).replace(queryParameters: {
            'action': action,
            'season': '${opt.season}',
            'post': opt.post,
          });
          final r = await _client
              .get(u, headers: {..._headers(pageUrl), 'X-Requested-With': 'XMLHttpRequest'})
              .timeout(const Duration(seconds: 8));
          sHtml = r.statusCode == 200 ? r.body : '';
        }
        for (final ep in parseEpisodeLinksHtml(sHtml, baseUrl)) {
          if (seenUrls.add(ep.url)) all.add(ep);
        }
      }
      all.sort((a, b) => a.episodeNumber.compareTo(b.episodeNumber));
      if (all.isEmpty) return all;
      // Probe the first episode live so Hindi & Dub chips only appear when verified.
      final probed = await _probeEpisodeLanguages(all.first.url);
      if (!probed.ok) return all;
      return [
        for (final ep in all)
          SEpisode(
            url: ep.url,
            name: ep.name,
            episodeNumber: ep.episodeNumber,
            dateUpload: ep.dateUpload,
            scanlator: ep.scanlator,
            hasSub: probed.hasSub,
            hasDub: probed.hasDub,
            hasHindi: probed.hasHindi,
            sourceNumber: ep.sourceNumber,
            thumbnailUrl: ep.thumbnailUrl,
            description: ep.description,
          ),
      ];
    } catch (_) {
      return const [];
    }
  }

  Future<({bool ok, bool hasSub, bool hasDub, bool hasHindi})>
      _probeEpisodeLanguages(String relativeOrAbsUrl) async {
    try {
      final epUrl = resolveUrl(baseUrl, relativeOrAbsUrl);
      final res = await _client
          .get(Uri.parse(epUrl), headers: _headers())
          .timeout(const Duration(seconds: 6));
      if (res.statusCode != 200) {
        return (ok: false, hasSub: true, hasDub: false, hasHindi: false);
      }
      final frames = _parseServerFrames(res.body);
      var hasSub = false;
      var hasDub = false;
      var hasHindi = false;
      for (final frame in frames) {
        if (frame.languages.isNotEmpty) {
          for (final l in frame.languages) {
            final name = l.language.toLowerCase();
            if (RegExp(r'^(?:ja|jpn|jp|japanese|sub)').hasMatch(name)) {
              hasSub = true;
            }
            if (RegExp(r'^(?:en|eng|english|dub)').hasMatch(name)) {
              hasDub = true;
            }
            if (RegExp(r'^(?:hi|hin|hindi)').hasMatch(name)) {
              hasHindi = true;
            }
          }
        } else {
          final srv = frame.server.toLowerCase();
          final u = frame.url.toLowerCase();
          if (u.endsWith('/dub') || u.contains('/dub?') || srv.contains('dub') || srv.contains('eng')) {
            hasDub = true;
          }
          if (u.endsWith('/sub') || u.contains('/sub?') || srv.contains('sub') || srv.contains('jap')) {
            hasSub = true;
          }
          if (srv.contains('hindi') || srv.contains('hin')) {
            hasHindi = true;
          }
        }
      }
      if (!hasSub && !hasDub && !hasHindi) hasSub = true;
      return (ok: true, hasSub: hasSub, hasDub: hasDub, hasHindi: hasHindi);
    } catch (_) {
      return (ok: false, hasSub: true, hasDub: false, hasHindi: false);
    }
  }

  @override
  Future<List<AnimeVideo>> getVideoList(
    SEpisode episode, {
    String audio = 'sub',
  }) async {
    final normAudio = switch (audio.toLowerCase()) {
      'dub' => 'dub',
      'hindi' => 'hindi',
      _ => 'sub',
    };
    final epUrl = resolveUrl(baseUrl, episode.url);
    try {
      final res = await _client
          .get(Uri.parse(epUrl), headers: _headers())
          .timeout(const Duration(seconds: 8));
      if (res.statusCode != 200) return const [];
      final html = res.body;
      final frames = _parseServerFrames(html);
      final out = <AnimeVideo>[];

      for (final frame in frames) {
        final serverLower = frame.server.toLowerCase();
        final serverLooksHindi = serverLower.contains('hindi') ||
            serverLower.contains('hin') ||
            serverLower.contains('multi');
        final serverLooksDub = serverLower.contains('dub') ||
            serverLower.contains('eng') ||
            serverLooksHindi;
        final serverLooksSub = serverLower.contains('sub') ||
            serverLower.contains('jap') ||
            serverLower.contains('jpn');

        if (frame.url.toLowerCase().contains('ravok')) {
          final ravokAllowed = normAudio == 'sub'
              ? !serverLooksDub
              : normAudio == 'hindi'
                  ? serverLooksHindi
                  : (serverLooksDub || !serverLooksSub);
          if (ravokAllowed) {
            final ravokUrl = await _resolveRavokHls(frame.url, epUrl);
            if (ravokUrl != null) {
              out.add(AnimeVideo(
                url: ravokUrl,
                quality: 'Ravok HLS',
                headers: {'Referer': frame.url},
                audio: normAudio,
                type: 'hls',
              ));
            }
          }
        }
        if (frame.languages.isNotEmpty) {
          for (final langItem in frame.languages) {
            final isJa = RegExp(r'^(?:ja|jpn|jp|japanese|sub)', caseSensitive: false)
                .hasMatch(langItem.language);
            final isEn = RegExp(r'^(?:en|eng|english|dub)', caseSensitive: false)
                .hasMatch(langItem.language);
            final isHi = RegExp(r'^(?:hi|hin|hindi)', caseSensitive: false)
                .hasMatch(langItem.language);
            final matchesAudio = switch (normAudio) {
              'sub' => isJa,
              'dub' => isEn,
              'hindi' => isHi,
              _ => isJa,
            };
            if (!matchesAudio) continue;
            out.add(AnimeVideo(
              url: langItem.url,
              quality: '${frame.server} (${langItem.language})',
              headers: {'Referer': epUrl},
              audio: normAudio,
              type: 'embed',
            ));
          }
        } else {
          final frameLower = frame.url.toLowerCase();
          final urlIsDub = frameLower.endsWith('/dub') || frameLower.contains('/dub?');
          final urlIsSub = frameLower.endsWith('/sub') || frameLower.contains('/sub?');
          if (normAudio == 'hindi' && !serverLooksHindi) continue;
          if (normAudio == 'dub' && !serverLooksDub && !urlIsDub) continue;
          if (normAudio == 'sub' && (serverLooksDub || urlIsDub) && !urlIsSub) continue;

          // Extract direct 1080p HLS + VTT subtitles from MegaPlay iframes on AnimeSalt.
          MegaPlayResult? mp;
          if (frameLower.contains('megaplay.')) {
            mp = await extractMegaPlayStream(
              _client,
              frame.url,
              referer: epUrl,
              audio: normAudio == 'dub' ? 'dub' : 'sub',
            );
            if (mp != null) {
              for (final srcUrl in mp.sources) {
                out.add(AnimeVideo(
                  url: srcUrl,
                  quality: '${frame.server} HLS',
                  headers: {'Referer': '${mp.origin}/'},
                  audio: normAudio,
                  type: 'hls',
                  subtitles: mp.subtitles,
                  intro: mp.intro,
                  outro: mp.outro,
                ));
              }
            }
          }
          out.add(AnimeVideo(
            url: frame.url,
            quality: frame.server,
            headers: {'Referer': epUrl},
            audio: normAudio,
            type: 'embed',
            subtitles: mp?.subtitles ?? const [],
            intro: mp?.intro,
            outro: mp?.outro,
          ));
        }
      }
      out.sort((a, b) {
        int rank(AnimeVideo v) => v.type == 'hls' ? 0 : (v.type == 'mp4' ? 1 : 2);
        return rank(a).compareTo(rank(b));
      });
      return out;
    } catch (_) {
      return const [];
    }
  }

  Future<String?> _resolveRavokHls(String frameUrl, String epUrl) async {
    try {
      final embedRes = await _client
          .get(Uri.parse(frameUrl), headers: _headers(epUrl))
          .timeout(const Duration(seconds: 8));
      if (embedRes.statusCode != 200) return null;
      final frameOrigin = Uri.parse(frameUrl).origin;
      final scripts = RegExp(r'''<script\b[^>]*src=["']([^"']+)["']''',
              caseSensitive: false)
          .allMatches(embedRes.body)
          .map((m) => resolveUrl(frameUrl, m.group(1) ?? ''))
          .where((u) => u.startsWith(frameOrigin))
          .toList();

      for (final scriptUrl in scripts) {
        final jsRes = await _client
            .get(Uri.parse(scriptUrl), headers: _headers(frameUrl))
            .timeout(const Duration(seconds: 7));
        if (jsRes.statusCode != 200) continue;
        final epMatch = RegExp(
          r'''url\s*:\s*["']([^"']+)["']\s*\+\s*ID\s*\+\s*["']([^"']*getVideo[^"']*)["']''',
          caseSensitive: false,
        ).firstMatch(jsRes.body);
        if (epMatch == null) continue;
        final segs = Uri.parse(frameUrl)
            .pathSegments
            .where((s) => s.isNotEmpty)
            .toList();
        final videoId = segs.isEmpty ? '' : segs.last;
        if (videoId.isEmpty) continue;
        final apiUrl = resolveUrl(
            frameUrl, '${epMatch.group(1)}${Uri.encodeComponent(videoId)}${epMatch.group(2)}');
        final postRes = await _client
            .post(
              Uri.parse(apiUrl),
              headers: {
                ..._headers(frameUrl),
                'Origin': frameOrigin,
                'Accept': 'application/json, text/javascript, */*; q=0.01',
                'X-Requested-With': 'XMLHttpRequest',
                'Content-Type': 'application/x-www-form-urlencoded; charset=UTF-8',
              },
              body: {'hash': videoId, 'r': epUrl},
            )
            .timeout(const Duration(seconds: 8));
        if (postRes.statusCode == 200) {
          final data = jsonDecode(postRes.body);
          if (data is Map) {
            final src = '${data['videoSource'] ?? data['securedLink'] ?? ''}'.trim();
            if (src.isNotEmpty) return resolveUrl(frameUrl, src);
          }
        }
      }
    } catch (e) { debugPrint('ignored error: $e'); }
    return null;
  }

  List<({String server, String url, List<({String language, String url})> languages})>
      _parseServerFrames(String html) {
    final names = <int, String>{};
    for (final m in RegExp(r'changeServer\((\d+)\)', caseSensitive: false).allMatches(html)) {
      final idx = int.tryParse(m.group(1) ?? '');
      if (idx == null) continue;
      final snippet = html.substring(
        m.start,
        math.min(html.length, m.end + 400),
      );
      final name = stripTags(
        RegExp(r'''class=["'][^"']*\bserver-info\b[^"']*["'][^>]*>([\s\S]*?)</div>''',
                caseSensitive: false)
            .firstMatch(snippet)
            ?.group(1) ??
            '',
      );
      names[idx] = name.isNotEmpty ? name : 'Option ${idx + 1}';
    }

    final opts = RegExp(r'''<div\b[^>]*id=["']options-(\d+)["'][^>]*>''',
            caseSensitive: false)
        .allMatches(html)
        .toList();
    final out = <({String server, String url, List<({String language, String url})> languages})>[];
    for (var i = 0; i < opts.length; i++) {
      final m = opts[i];
      final idx = int.tryParse(m.group(1) ?? '') ?? i;
      final start = m.end;
      final end = i + 1 < opts.length ? opts[i + 1].start : html.length;
      final block = html.substring(start, end);
      final iframe =
          RegExp(r'<iframe\b[^>]*>', caseSensitive: false).firstMatch(block)?.group(0);
      if (iframe == null) continue;
      final rawUrl = extractAttr(iframe, 'data-src').isNotEmpty
          ? extractAttr(iframe, 'data-src')
          : extractAttr(iframe, 'src');
      final url = resolveUrl(baseUrl, rawUrl);
      if (url.isEmpty) continue;
      out.add((
        server: names[idx] ?? 'Option ${idx + 1}',
        url: url,
        languages: _parseEmbedLanguages(url),
      ));
    }
    return out;
  }

  List<({String language, String url})> _parseEmbedLanguages(String embedUrl) {
    try {
      final encoded = Uri.parse(embedUrl).queryParameters['data'];
      if (encoded == null || encoded.isEmpty) return const [];
      final jsonStr = utf8.decode(base64.decode(base64.normalize(encoded)))
          .replaceAll(r'\/', '/');
      final decoded = jsonDecode(jsonStr);
      if (decoded is! List) return const [];
      return [
        for (final item in decoded.whereType<Map>())
          if ('${item['language'] ?? ''}'.trim().isNotEmpty &&
              '${item['link'] ?? ''}'.trim().isNotEmpty)
            (
              language: '${item['language']}'.trim(),
              url: resolveUrl(embedUrl, '${item['link']}'.trim()),
            ),
      ];
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<List<SEpisode>> resolveEpisodesForTitle({
    required AnimeTitle anime,
    List<String> titles = const [],
    int? expectedEpisodes,
    int? malId,
    int prequelOffset = 0,
  }) async {
    final queries = buildTitleSearchQueries(anime, titles);
    final found = <String, ({SAnime item, double score})>{};
    for (final q in queries.take(4)) {
      final page = await getSearchAnime(1, q);
      for (final item in page.animes) {
        final sc = titleScore(
          queryTitles: queries,
          candidateTitle: item.title,
          targetYear: anime.seasonYear,
        );
        if (sc >= 0.62) {
          final prev = found[item.url];
          if (prev == null || sc > prev.score) {
            found[item.url] = (item: item, score: sc);
          }
        }
      }
      if (found.values.any((c) => c.score >= 0.9)) break;
    }
    if (found.isEmpty) return const [];
    final sorted = found.values.toList()
      ..sort((a, b) => b.score.compareTo(a.score));
    return getEpisodeList(sorted.first.item);
  }
}

// ===========================================================================
// 4. AniZone (anizone.to) — Aniyomi id: 954848840440936266
// ===========================================================================

class AniZoneSource extends AnimeHttpSource {
  AniZoneSource({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;
  final Map<String, String> _cookies = {};

  @override
  String get id => '954848840440936266';
  @override
  String get pkg => 'eu.kanade.tachiyomi.animeextension.all.anizone';
  @override
  String get name => 'AniZone';
  @override
  String get lang => 'all';
  @override
  String get baseUrl => 'https://anizone.to';
  @override
  bool get supportsDub => false;
  @override
  int get priority => 88;

  Map<String, String> _headers([String? referer]) {
    final cookieStr =
        _cookies.entries.map((e) => '${e.key}=${e.value}').join('; ');
    return {
      'User-Agent': _kDefaultUa,
      'Accept': 'text/html,application/xhtml+xml,application/json,*/*;q=0.8',
      'Accept-Language': 'en-US,en;q=0.9',
      'Referer': referer ?? '$baseUrl/',
      if (cookieStr.isNotEmpty) 'Cookie': cookieStr,
    };
  }

  void _captureCookies(http.Response res) {
    final raw = res.headers['set-cookie'];
    if (raw == null || raw.isEmpty) return;
    for (final part in raw.split(',')) {
      final pair = part.split(';').first.trim();
      final eq = pair.indexOf('=');
      if (eq <= 0) continue;
      final k = pair.substring(0, eq).trim();
      final v = pair.substring(eq + 1).trim();
      if (v.isNotEmpty) _cookies[k] = v;
    }
  }

  static dynamic decodeJsonArgument(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    const marker = '\x01U\x01';
    var value = raw.replaceAllMapped(
      RegExp(r'\\\\u([0-9a-fA-F]{4})'),
      (m) => '$marker${m.group(1)}',
    );
    value = value.replaceAllMapped(
      RegExp(r'\\u([0-9a-fA-F]{4})'),
      (m) => String.fromCharCode(int.parse(m.group(1)!, radix: 16)),
    );
    value = value.replaceAllMapped(
      RegExp('${RegExp.escape(marker)}([0-9a-fA-F]{4})'),
      (m) => '\\u${m.group(1)}',
    );
    try {
      return jsonDecode(value);
    } catch (_) {
      return null;
    }
  }

  static dynamic extractJsonArg(String html, String name) {
    final m = RegExp(
      '''${RegExp.escape(name)}\\s*:\\s*JSON\\.parse\\('((?:[^'\\\\]|\\\\.)*)'\\)''',
      caseSensitive: false,
    ).firstMatch(html);
    return decodeJsonArgument(m?.group(1));
  }

  static Map<String, dynamic>? parsePlayerDataHtml(String html) {
    final m = RegExp(
      r'''vidstackPlayer\s*\(\s*JSON\.parse\('((?:[^'\\]|\\.)*)'\)\s*\)''',
      caseSensitive: false,
    ).firstMatch(html);
    final decoded = decodeJsonArgument(m?.group(1));
    return decoded is Map ? decoded.cast<String, dynamic>() : null;
  }

  static List<SAnime> parseSearchItemsHtml(
    String html, {
    String base = 'https://anizone.to',
    String sourceId = '954848840440936266',
    String sourceName = 'AniZone',
  }) {
    final raw = extractJsonArg(html, 'items');
    if (raw is! List) return const [];
    final out = <SAnime>[];
    for (final item in raw.whereType<Map>()) {
      final slug = '${item['slug'] ?? ''}'.trim();
      if (!RegExp(r'^[a-z0-9-]+$', caseSensitive: false).hasMatch(slug)) continue;
      final titlesMap = item['title_list'];
      var title = '${item['main_title'] ?? ''}'.trim();
      if (titlesMap is Map && titlesMap.isNotEmpty) {
        title = '${titlesMap['1'] ?? titlesMap['5'] ?? titlesMap['8'] ?? title}'.trim();
      }
      if (title.isEmpty) continue;
      final cover = '${item['cover'] ?? item['poster'] ?? ''}'.replaceAll(r'\/', '/');
      out.add(SAnime(
        url: '/anime/$slug',
        title: title,
        thumbnailUrl: cover.isNotEmpty ? resolveUrl(base, cover) : '',
        sourceId: sourceId,
        sourceName: sourceName,
        year: int.tryParse('${item['start_year'] ?? ''}'),
        format: '${item['type'] ?? ''}'.toUpperCase(),
        episodeCount: int.tryParse('${item['episode_count'] ?? ''}'),
      ));
    }
    return out;
  }

  @override
  Future<AnimesPage> getPopularAnime(int page) async {
    try {
      final res = await _client
          .get(Uri.parse('$baseUrl/anime?sort=popular&page=$page'),
              headers: _headers())
          .timeout(const Duration(seconds: 9));
      _captureCookies(res);
      if (res.statusCode != 200) return AnimesPage.empty;
      final list = parseSearchItemsHtml(res.body, base: baseUrl, sourceId: id, sourceName: name);
      return AnimesPage(list, list.length >= 20);
    } catch (_) {
      return AnimesPage.empty;
    }
  }

  @override
  Future<AnimesPage> getLatestUpdates(int page) async {
    try {
      final res = await _client
          .get(Uri.parse('$baseUrl/anime?page=$page'), headers: _headers())
          .timeout(const Duration(seconds: 9));
      _captureCookies(res);
      if (res.statusCode != 200) return AnimesPage.empty;
      final list = parseSearchItemsHtml(res.body, base: baseUrl, sourceId: id, sourceName: name);
      return AnimesPage(list, list.length >= 20);
    } catch (_) {
      return AnimesPage.empty;
    }
  }

  @override
  Future<AnimesPage> getSearchAnime(int page, String query) async {
    try {
      final res = await _client
          .get(
            Uri.parse('$baseUrl/anime?search=${Uri.encodeQueryComponent(query)}&page=$page'),
            headers: _headers(),
          )
          .timeout(const Duration(seconds: 9));
      _captureCookies(res);
      if (res.statusCode != 200) return AnimesPage.empty;
      final list = parseSearchItemsHtml(res.body, base: baseUrl, sourceId: id, sourceName: name);
      return AnimesPage(list, false);
    } catch (_) {
      return AnimesPage.empty;
    }
  }

  @override
  Future<SAnime> getAnimeDetails(SAnime anime) async => anime;

  @override
  Future<List<SEpisode>> getEpisodeList(SAnime anime) async {
    final slug = anime.url.split('/').where((s) => s.isNotEmpty).last;
    try {
      final res = await _client
          .get(Uri.parse('$baseUrl/anime/$slug'), headers: _headers())
          .timeout(const Duration(seconds: 9));
      _captureCookies(res);
      if (res.statusCode != 200) return const [];
      final html = res.body;

      final items = <dynamic>[
        ...(extractJsonArg(html, 'items') as List? ?? const []),
      ];
      var snapshot = '';
      for (final m in RegExp(r'wire:snapshot="([^"]*)"', caseSensitive: false)
          .allMatches(html)) {
        if ((m.group(1) ?? '').contains('pages.anime-detail')) {
          snapshot = decodeEntities(m.group(1)!);
          break;
        }
      }
      var cursor = RegExp(r"nextCursor:\s*'([^']+)'", caseSensitive: false)
          .firstMatch(html)
          ?.group(1);
      var hasMore = RegExp(r'hasMore:\s*true', caseSensitive: false).hasMatch(html);
      final csrf = RegExp(r'csrf-token"\s+content="([^"]+)"', caseSensitive: false)
              .firstMatch(html)
              ?.group(1) ??
          '';

      var pages = 1;
      while (hasMore &&
          cursor != null &&
          cursor.isNotEmpty &&
          snapshot.isNotEmpty &&
          csrf.isNotEmpty &&
          pages < 25) {
        pages++;
        try {
          final lw = await _client
              .post(
                Uri.parse('$baseUrl/livewire/update'),
                headers: {
                  ..._headers('$baseUrl/anime/$slug'),
                  'Accept': 'application/json, text/plain, */*',
                  'Content-Type': 'application/json',
                  'X-Livewire': '',
                  'X-CSRF-TOKEN': csrf,
                  'X-Requested-With': 'XMLHttpRequest',
                  'Origin': baseUrl,
                },
                body: jsonEncode({
                  'components': [
                    {
                      'snapshot': snapshot,
                      'updates': <String, dynamic>{},
                      'calls': [
                        {
                          'path': '',
                          'method': 'loadPage',
                          'params': [cursor]
                        }
                      ],
                    }
                  ],
                }),
              )
              .timeout(const Duration(seconds: 8));
          _captureCookies(lw);
          if (lw.statusCode != 200) break;
          final payload = jsonDecode(lw.body);
          final comp = (payload['components'] as List?)?.first;
          if (comp is! Map) break;
          snapshot = '${comp['snapshot'] ?? ''}';
          final dispatches = (comp['effects']?['dispatches'] as List?) ?? const [];
          Map<String, dynamic>? loaded;
          for (final d in dispatches.whereType<Map>()) {
            if (d['name'] == 'items-loaded') {
              loaded = d.cast<String, dynamic>();
              break;
            }
          }
          final params = loaded?['params'];
          if (params is! Map) break;
          items.addAll((params['items'] as List?) ?? const []);
          cursor = params['nextCursor'] as String?;
          hasMore = params['hasMore'] == true;
        } catch (_) {
          break;
        }
      }

      final seen = <int>{};
      final out = <SEpisode>[];
      for (final raw in items.whereType<Map>()) {
        final epNumStr = '${raw['slug'] ?? ''}';
        final numVal = int.tryParse(epNumStr) ??
            int.tryParse(
                RegExp(r'/(\d+)/?$').firstMatch('${raw['url'] ?? ''}')?.group(1) ??
                    '');
        if (numVal == null || numVal < 1 || !seen.add(numVal)) continue;
        final tList = raw['title_list'];
        var title = 'Episode $numVal';
        if (tList is Map && tList.isNotEmpty) {
          title = '${tList['1'] ?? tList['5'] ?? tList.values.first}'.trim();
        }
        out.add(SEpisode(
          url: '/anime/$slug/$numVal',
          name: title.isNotEmpty ? title : 'Episode $numVal',
          episodeNumber: numVal.toDouble(),
          thumbnailUrl: '${raw['snapshot'] ?? ''}'.replaceAll(r'\/', '/'),
          description: '${raw['summary'] ?? ''}',
          hasSub: (int.tryParse('${raw['videos_count'] ?? 1}') ?? 1) > 0,
          hasDub: false,
        ));
      }
      out.sort((a, b) => a.episodeNumber.compareTo(b.episodeNumber));
      return out;
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<List<AnimeVideo>> getVideoList(
    SEpisode episode, {
    String audio = 'sub',
  }) async {
    try {
      final res = await _client
          .get(Uri.parse('$baseUrl${episode.url}'), headers: _headers())
          .timeout(const Duration(seconds: 9));
      if (res.statusCode != 200) return const [];
      final player = parsePlayerDataHtml(res.body);
      final src = '${player?['src'] ?? ''}'.replaceAll(r'\/', '/').trim();
      if (src.isEmpty) return const [];
      final subs = <AnimeSubtitle>[];
      for (final s in ((player?['subtitles'] as List?) ?? const []).whereType<Map>()) {
        final file = '${s['file'] ?? ''}'.replaceAll(r'\/', '/').trim();
        if (file.isEmpty) continue;
        subs.add(AnimeSubtitle(
          url: file,
          label: '${s['title'] ?? s['language'] ?? 'English'}',
          lang: '${s['language'] ?? 'en'}',
          format: '${s['format'] ?? 'vtt'}',
          isDefault: s['default'] == true,
        ));
      }
      return [
        AnimeVideo(
          url: src,
          quality: 'AniZone HLS',
          headers: {'Referer': '$baseUrl/'},
          audio: 'sub',
          type: 'hls',
          subtitles: subs,
        ),
      ];
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<List<SEpisode>> resolveEpisodesForTitle({
    required AnimeTitle anime,
    List<String> titles = const [],
    int? expectedEpisodes,
    int? malId,
    int prequelOffset = 0,
  }) async {
    final queries = buildTitleSearchQueries(anime, titles);
    final found = <String, ({SAnime item, double score})>{};
    for (final q in queries.take(4)) {
      final page = await getSearchAnime(1, q);
      for (final item in page.animes) {
        final sc = titleScore(
          queryTitles: queries,
          candidateTitle: item.title,
          targetYear: anime.seasonYear,
          candidateYear: item.year,
          targetEpisodes: expectedEpisodes ?? anime.episodes,
          candidateEpisodes: item.episodeCount,
        );
        if (sc >= 0.68) {
          final prev = found[item.url];
          if (prev == null || sc > prev.score) {
            found[item.url] = (item: item, score: sc);
          }
        }
      }
      if (found.values.any((c) => c.score >= 0.88)) break;
    }
    if (found.isEmpty) return const [];
    final sorted = found.values.toList()
      ..sort((a, b) => b.score.compareTo(a.score));
    for (final cand in sorted.take(3)) {
      final eps = await getEpisodeList(cand.item);
      if (eps.isNotEmpty) return eps;
    }
    return const [];
  }
}

// ===========================================================================
// 5. AniKoto (anikototv.bz / anikototv.to / anikoto.cz) + MegaPlay Extractor
// ===========================================================================

class AniKotoSource extends AnimeHttpSource {
  AniKotoSource({
    http.Client? client,
    List<String>? hostsOverride,
  })  : _client = client ?? http.Client(),
        _hosts = hostsOverride ?? knownHosts,
        _activeBase = (hostsOverride ?? knownHosts).first;

  final http.Client _client;
  final List<String> _hosts;

  static const List<String> knownHosts = [
    'https://anikototv.bz',
    'https://anikoto.cz',
  ];
  static const String _spoofRef = 'https://anikototv.bz/';

  String _activeBase;
  DateTime _baseCheckedAt = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  String get id => 'anikoto';
  @override
  String get pkg => 'eu.kanade.tachiyomi.animeextension.en.anikoto';
  @override
  String get name => 'AniKoto';
  @override
  String get baseUrl => _activeBase;
  @override
  bool get supportsDub => true;
  @override
  int get priority => 100;

  Future<String> _resolveBase({bool force = false}) async {
    if (!force &&
        DateTime.now().difference(_baseCheckedAt) < const Duration(hours: 6)) {
      return _activeBase;
    }
    for (final host in [
      _activeBase,
      ..._hosts.where((h) => h != _activeBase),
    ]) {
      try {
        final res = await _client
            .get(Uri.parse('$host/'), headers: {'User-Agent': _kDefaultUa})
            .timeout(const Duration(seconds: 4));
        if (res.statusCode >= 200 && res.statusCode < 400) {
          _activeBase = host;
          _baseCheckedAt = DateTime.now();
          return _activeBase;
        }
      } catch (e) { debugPrint('ignored error: $e'); }
    }
    return _activeBase;
  }

  static List<SAnime> parseSearchAnchorsHtml(
    String html, {
    String base = 'https://anikototv.bz',
    String sourceId = 'anikoto',
    String sourceName = 'AniKoto',
  }) {
    final cards = <SAnime>[];
    final loose = <SAnime>[];
    final seen = <String>{};

    for (final m in RegExp(r'<a\b([^>]*)>([\s\S]*?)</a>', caseSensitive: false)
        .allMatches(html)) {
      final attrs = m.group(1) ?? '';
      final href = extractAttr(attrs, 'href');
      final slugMatch = RegExp(r'/(watch|anime)/([^/"?#]+)').firstMatch(href);
      final prefix = slugMatch?.group(1) ?? '';
      final slug = slugMatch?.group(2) ?? '';
      if (slug.isEmpty || !seen.add(slug)) continue;
      final jp = decodeEntities(extractAttr(attrs, 'data-jp'));
      final text = stripTags(m.group(2) ?? '');
      final title = text.isNotEmpty
          ? text
          : (jp.isNotEmpty ? jp : slug.replaceAll('-', ' '));
      final entry = SAnime(
        url: '/$prefix/$slug',
        title: title,
        sourceId: sourceId,
        sourceName: sourceName,
      );
      if (RegExp(r'\bd-title\b').hasMatch(attrs)) {
        cards.add(entry);
      } else if (!RegExp(r'^\d+$').hasMatch(title)) {
        loose.add(entry);
      }
    }
    return cards.isNotEmpty ? cards : loose;
  }

  static List<SEpisode> parseEpisodeRowsHtml(String html, String showSlug) {
    final rows = <SEpisode>[];
    for (final m in RegExp(r'<a\s+[^>]*data-id="([^"]*)"[^>]*>([\s\S]*?)</a>',
            caseSensitive: false)
        .allMatches(html)) {
      final tag = m.group(0) ?? '';
      final rawNum = extractAttr(tag, 'data-num').trim();
      final rawSlug = extractAttr(tag, 'data-slug').trim();
      final numVal = int.tryParse(rawNum) ??
          int.tryParse(RegExp(r'(\d+)').firstMatch(rawNum)?.group(1) ?? '') ??
          int.tryParse(RegExp(r'(\d+)').firstMatch(rawSlug)?.group(1) ?? '');
      final ids = extractAttr(tag, 'data-ids');
      if (numVal == null || ids.isEmpty) continue;
      final titleRaw = RegExp(
        r'<span\s+class="d-title"[^>]*>([\s\S]*?)</span>',
        caseSensitive: false,
      ).firstMatch(m.group(2) ?? '')?.group(1);
      final title = stripTags(titleRaw ?? '').trim();
      final hasSub = extractAttr(tag, 'data-sub') == '1';
      final hasDub = extractAttr(tag, 'data-dub') == '1';
      final mal = extractAttr(tag, 'data-mal');
      final epSlug = rawSlug;
      final ts = extractAttr(tag, 'data-timestamp');
      rows.add(SEpisode(
        url: '$showSlug|$ids|$mal|$epSlug|$ts',
        name: title.isNotEmpty ? title : 'Episode $numVal',
        episodeNumber: numVal.toDouble(),
        hasSub: hasSub || !hasDub,
        hasDub: hasDub,
      ));
    }
    rows.sort((a, b) => a.episodeNumber.compareTo(b.episodeNumber));
    return rows;
  }

  @override
  Future<AnimesPage> getPopularAnime(int page) async {
    final base = await _resolveBase();
    try {
      final res = await _client
          .get(Uri.parse('$base/filter?sort=most_viewed&page=$page'),
              headers: {'User-Agent': _kDefaultUa, 'Referer': '$base/'})
          .timeout(const Duration(seconds: 9));
      if (res.statusCode != 200) return AnimesPage.empty;
      final list = parseSearchAnchorsHtml(res.body, base: base, sourceId: id, sourceName: name);
      return AnimesPage(list, list.length >= 20);
    } catch (_) {
      return AnimesPage.empty;
    }
  }

  @override
  Future<AnimesPage> getLatestUpdates(int page) async {
    final base = await _resolveBase();
    try {
      final res = await _client
          .get(Uri.parse('$base/filter?sort=recently_updated&page=$page'),
              headers: {'User-Agent': _kDefaultUa, 'Referer': '$base/'})
          .timeout(const Duration(seconds: 9));
      if (res.statusCode != 200) return AnimesPage.empty;
      final list = parseSearchAnchorsHtml(res.body, base: base, sourceId: id, sourceName: name);
      return AnimesPage(list, list.length >= 20);
    } catch (_) {
      return AnimesPage.empty;
    }
  }

  @override
  Future<AnimesPage> getSearchAnime(int page, String query) async {
    var base = await _resolveBase();
    try {
      var res = await _client
          .get(
            Uri.parse(
                '$base/filter?keyword=${Uri.encodeQueryComponent(query)}&page=$page'),
            headers: {'User-Agent': _kDefaultUa, 'Referer': '$base/'},
          )
          .timeout(const Duration(seconds: 9));
      if (res.statusCode >= 400) {
        base = await _resolveBase(force: true);
        res = await _client
            .get(
              Uri.parse(
                  '$base/filter?keyword=${Uri.encodeQueryComponent(query)}&page=$page'),
              headers: {'User-Agent': _kDefaultUa, 'Referer': '$base/'},
            )
            .timeout(const Duration(seconds: 9));
      }
      if (res.statusCode != 200) return AnimesPage.empty;
      final list = parseSearchAnchorsHtml(res.body, base: base, sourceId: id, sourceName: name);
      return AnimesPage(list, false);
    } catch (_) {
      return AnimesPage.empty;
    }
  }

  @override
  Future<SAnime> getAnimeDetails(SAnime anime) async => anime;

  @override
  Future<List<SEpisode>> getEpisodeList(SAnime anime) async {
    final base = await _resolveBase();
    final parts = anime.url.split('/').where((s) => s.isNotEmpty).toList();
    if (parts.isEmpty) return const [];
    final pathPrefix =
        (parts.first == 'anime' || parts.first == 'watch') ? parts.first : 'watch';
    final slug = parts.length >= 2 && (parts.first == 'anime' || parts.first == 'watch')
        ? parts[1]
        : parts.last;
    try {
      final watchRes = await _client
          .get(
            Uri.parse('$base/$pathPrefix/$slug'),
            headers: {'User-Agent': _kDefaultUa, 'Referer': '$base/'},
          )
          .timeout(const Duration(seconds: 9));
      if (watchRes.statusCode != 200) return const [];
      final showId =
          RegExp(r'data-id="(\d+)"').firstMatch(watchRes.body)?.group(1);
      if (showId == null || showId.isEmpty) return const [];
      final epRes = await _client
          .get(
            Uri.parse('$base/ajax/episode/list/$showId'),
            headers: {
              'User-Agent': _kDefaultUa,
              'Accept': 'application/json,*/*',
              'X-Requested-With': 'XMLHttpRequest',
              'Referer': '$base/$pathPrefix/$slug',
            },
          )
          .timeout(const Duration(seconds: 9));
      if (epRes.statusCode != 200) return const [];
      final decoded = jsonDecode(epRes.body);
      final html = decoded is Map ? '${decoded['result'] ?? ''}' : '';
      if (html.isEmpty) return const [];
      return parseEpisodeRowsHtml(html, slug);
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<List<AnimeVideo>> getVideoList(
    SEpisode episode, {
    String audio = 'sub',
  }) async {
    final base = await _resolveBase();
    final parts = episode.url.split('|');
    if (parts.length < 2) return const [];
    final ids = parts[1];
    if (ids.isEmpty) return const [];

    try {
      final res = await _client
          .get(
            Uri.parse('$base/ajax/server/list?servers=${Uri.encodeComponent(ids)}'),
            headers: {
              'User-Agent': _kDefaultUa,
              'Accept': 'application/json,*/*',
              'X-Requested-With': 'XMLHttpRequest',
              'Referer': '$base/',
            },
          )
          .timeout(const Duration(seconds: 9));
      if (res.statusCode != 200) return const [];
      final decoded = jsonDecode(res.body);
      final serverHtml = decoded is Map ? '${decoded['result'] ?? ''}' : '';
      if (serverHtml.isEmpty) return const [];

      final items = <({String linkId, String name, String type})>[];
      final sectionMatches = RegExp(
        r'<div[^>]*\bdata-type="([^"]+)"[^>]*>',
        caseSensitive: false,
      ).allMatches(serverHtml).toList();
      for (var i = 0; i < sectionMatches.length; i++) {
        final sm = sectionMatches[i];
        final typeName = (sm.group(1) ?? '').toLowerCase();
        if (typeName == 'dl') continue;
        final matchesAudio = typeName == audio ||
            (audio == 'sub' && (typeName == 'hsub' || typeName == 'ssub'));
        if (!matchesAudio) continue;
        final blockEnd = i + 1 < sectionMatches.length
            ? sectionMatches[i + 1].start
            : serverHtml.length;
        final block = serverHtml.substring(sm.end, blockEnd);
        for (final el in RegExp(
          r'<(?:li|div)\s+([^>]*data-link-id="[^"]+"[^>]*)>([\s\S]*?)</(?:li|div)>',
          caseSensitive: false,
        ).allMatches(block)) {
          final linkId = extractAttr(el.group(1) ?? '', 'data-link-id');
          final serverName = stripTags(el.group(2) ?? '').trim();
          if (linkId.isEmpty) continue;
          if (serverName.toLowerCase().contains('download')) continue;
          items.add((
            linkId: linkId,
            name: serverName.isNotEmpty ? serverName : name,
            type: typeName,
          ));
        }
      }
      // Prefer softsub (ssub / sub) over hardsub (hsub) so users get selectable VTT tracks.
      items.sort((a, b) {
        int rank(String t) => t == 'ssub' ? 0 : (t == 'sub' ? 1 : (t == 'dub' ? 0 : 2));
        return rank(a.type).compareTo(rank(b.type));
      });

      final out = <AnimeVideo>[];
      final resolvedList = await Future.wait(items.map((item) async {
        try {
          final r = await _client
              .get(
                Uri.parse(
                    '$base/ajax/server?get=${Uri.encodeComponent(item.linkId)}'),
                headers: {
                  'User-Agent': _kDefaultUa,
                  'Accept': 'application/json,*/*',
                  'X-Requested-With': 'XMLHttpRequest',
                  'Referer': '$base/',
                },
              )
              .timeout(const Duration(seconds: 8));
          if (r.statusCode != 200) return null;
          final j = jsonDecode(r.body);
          final result = j is Map ? j['result'] : null;
          if (result is! Map) return null;
          final embedUrl = '${result['url'] ?? ''}'.trim();
          if (embedUrl.isEmpty) return null;

          AnimeSkipSegment? intro;
          AnimeSkipSegment? outro;
          final skip = result['skip_data'];
          if (skip is Map) {
            final iList = skip['intro'];
            if (iList is List && iList.length == 2) {
              final s = (iList[0] as num?)?.toInt() ?? 0;
              final e = (iList[1] as num?)?.toInt() ?? 0;
              if (e > s) intro = AnimeSkipSegment(start: s, end: e);
            }
            final oList = skip['outro'];
            if (oList is List && oList.length == 2) {
              final s = (oList[0] as num?)?.toInt() ?? 0;
              final e = (oList[1] as num?)?.toInt() ?? 0;
              if (e > s) outro = AnimeSkipSegment(start: s, end: e);
            }
          }

          return (item: item, embedUrl: embedUrl, intro: intro, outro: outro);
        } catch (_) {
          return null;
        }
      }));

      for (final entry in resolvedList) {
        if (entry == null) continue;
        final embedUrl = entry.embedUrl;
        final embedOrigin = Uri.tryParse(embedUrl)?.origin ?? '$base';

        // 1. Direct base64 hash (#aHR0c...)
        if (embedUrl.contains('#aHR0c')) {
          try {
            final b64 = embedUrl.split('#')[1];
            final decodedUrl = utf8.decode(base64.decode(base64.normalize(b64)));
            if (decodedUrl.contains('.m3u8')) {
              out.add(AnimeVideo(
                url: decodedUrl,
                quality: entry.item.name,
                headers: {'Referer': '$embedOrigin/'},
                audio: audio,
                type: 'hls',
                intro: entry.intro,
                outro: entry.outro,
              ));
            }
          } catch (e) { debugPrint('ignored error: $e'); }
        }

        // 2. Try MegaPlay extraction (pure-Dart AES-256-CBC + HMAC-SHA256 CDN token)
        final mp = await extractMegaPlayStream(
          _client,
          embedUrl,
          referer: _spoofRef,
          audio: audio,
        );
        if (mp != null) {
          for (final srcUrl in mp.sources) {
            out.add(AnimeVideo(
              url: srcUrl,
              quality: '${entry.item.name} HLS',
              headers: {'Referer': '${mp.origin}/'},
              audio: audio,
              type: 'hls',
              subtitles: mp.subtitles,
              intro: mp.intro ?? entry.intro,
              outro: mp.outro ?? entry.outro,
            ));
          }
        }

        // 3. Embed fallback so WebView player always has a working server
        out.add(AnimeVideo(
          url: embedUrl,
          quality: '${entry.item.name} Embed',
          headers: {'Referer': '$embedOrigin/'},
          audio: audio,
          type: 'embed',
          subtitles: mp?.subtitles ?? const [],
          intro: mp?.intro ?? entry.intro,
          outro: mp?.outro ?? entry.outro,
        ));
      }
      // Prioritize direct HLS/MP4 ahead of WebView embed fallbacks.
      out.sort((a, b) {
        int rank(AnimeVideo v) => v.type == 'hls' ? 0 : (v.type == 'mp4' ? 1 : 2);
        return rank(a).compareTo(rank(b));
      });
      return out;
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<List<SEpisode>> resolveEpisodesForTitle({
    required AnimeTitle anime,
    List<String> titles = const [],
    int? expectedEpisodes,
    int? malId,
    int prequelOffset = 0,
  }) async {
    final queries = buildTitleSearchQueries(anime, titles);
    final found = <String, ({SAnime item, double score})>{};
    for (final q in queries.take(4)) {
      final page = await getSearchAnime(1, q);
      for (final item in page.animes) {
        final sc = titleScore(
          queryTitles: queries,
          candidateTitle: item.title,
          targetYear: anime.seasonYear,
        );
        if (sc >= 0.58) {
          final prev = found[item.url];
          if (prev == null || sc > prev.score) {
            found[item.url] = (item: item, score: sc);
          }
        }
      }
      if (found.values.any((c) => c.score >= 0.88)) break;
    }
    if (found.isEmpty) return const [];
    final sorted = found.values.toList()
      ..sort((a, b) => b.score.compareTo(a.score));
    for (final cand in sorted.take(3)) {
      final eps = await getEpisodeList(cand.item);
      if (eps.isNotEmpty) return eps;
    }
    return const [];
  }
}

// ===========================================================================
// 6. AnimeSuge (animesuge.cz — live 43ms mirror, identical AJAX/MegaPlay API)
// ===========================================================================

class AnimeSugeSource extends AniKotoSource {
  AnimeSugeSource({super.client})
      : super(
          hostsOverride: const ['https://animesuge.cz'],
        );

  @override
  String get id => 'animesuge';
  @override
  String get pkg => 'eu.kanade.tachiyomi.animeextension.en.animesuge';
  @override
  String get name => 'AnimeSuge';
  @override
  int get priority => 98;
}

// ===========================================================================
// Source Registry (manages all built-in Aniyomi pure-Dart sources)
// ===========================================================================

class AnimeSourceRegistry {
  AnimeSourceRegistry({
    http.Client? client,
    List<AnimeHttpSource>? sourcesOverride,
  }) : _sources = sourcesOverride ??
            [
              AniKotoSource(client: client),
              AllAnimeSource(client: client),
              HiAnimeSource(client: client),
              AnimePaheSource(client: client),
              AnimeKaiSource(client: client),
              KickAssAnimeSource(client: client),
              GogoanimeSource(client: client),
              NineAnimeTvSource(client: client),
              AnimeSugeSource(client: client),
              AniZoneSource(client: client),
              AnimeSaltSource(client: client),
              AnimeOnsenSource(client: client),
              AnimeHeavenSource(client: client),
            ];

  static AnimeSourceRegistry instance = AnimeSourceRegistry();

  final List<AnimeHttpSource> _sources;

  List<AnimeHttpSource> get allSources => List.unmodifiable(_sources);

  List<AnimeHttpSource> get enabledSources {
    final mgr = AnimeExtensionManager.instance;
    final list = _sources.where((s) => mgr.isSourceEnabled(s.id)).toList();
    final primary = mgr.primarySourceId;
    list.sort((a, b) {
      if (primary != null) {
        if (a.id == primary && b.id != primary) return -1;
        if (b.id == primary && a.id != primary) return 1;
      }
      return b.priority.compareTo(a.priority);
    });
    return list;
  }

  AnimeHttpSource? byId(String idOrName) {
    final key = idOrName.trim().toLowerCase();
    for (final s in _sources) {
      if (s.id.toLowerCase() == key || s.name.toLowerCase() == key) {
        return s;
      }
    }
    return null;
  }

  AnimeHttpSource? forPackage(String pkg) {
    for (final s in _sources) {
      if (s.pkg == pkg) return s;
    }
    return null;
  }
}
