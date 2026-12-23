// Additional Pure-Dart Aniyomi Anime Extensions (100% On-Device).
// Adds 7 built-in sources alongside AniKoto, AnimeSuge, KickAssAnime,
// AniZone, AnimeSalt, and AnimeHeaven:
//   1. AllAnime    (allanime.day GraphQL — Sub & Dub, direct HLS/MP4)
//   2. HiAnime     (hianime.to / hianimez.to / aniwatchtv.to — Sub & Dub)
//   3. AnimePahe   (animepahe.si / animepahe.ru — Sub & Dub, JSON API)
//   4. Gogoanime   (gogoanime.by / anitaku.to — Sub & Dub)
//   5. AnimeKai    (animekai.to / animekai.bz / animekai.cc — Sub & Dub)
//   6. 9AnimeTV    (9animetv.to — Sub & Dub)
//   7. AnimeOnsen  (animeonsen.xyz — Sub, JSON API)

import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../html.dart';
import 'anime_models.dart';
import 'anime_source.dart';

const String _kExtraUa =
    'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/124.0 Mobile Safari/537.36';

/// Shared helper to resolve an AniList title across an [AnimeHttpSource].
Future<List<SEpisode>> _defaultResolveEpisodes(
  AnimeHttpSource source, {
  required AnimeTitle anime,
  List<String> titles = const [],
  int? expectedEpisodes,
}) async {
  final queries = buildTitleSearchQueries(anime, titles);
  final found = <String, ({SAnime item, double score})>{};
  for (final q in queries.take(3)) {
    final page = await source.getSearchAnime(1, q);
    for (final item in page.animes) {
      final sc = titleScore(
        queryTitles: queries,
        candidateTitle: item.title,
        targetYear: anime.seasonYear,
        candidateYear: item.year,
        targetEpisodes: expectedEpisodes ?? anime.episodes,
        candidateEpisodes: item.episodeCount,
      );
      if (sc >= 0.58) {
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
  for (final cand in sorted.take(2)) {
    final eps = await source.getEpisodeList(cand.item);
    if (eps.isNotEmpty) return eps;
  }
  return const [];
}

/// Decodes AllAnime's XOR-56 hex-encoded `sourceUrl` payloads (starting with `--`).
String decodeAllAnimeSourceUrl(String raw) {
  final trimmed = raw.trim();
  if (!trimmed.startsWith('--')) return trimmed;
  final hex = trimmed.substring(2);
  if (hex.length < 2 || hex.length.isOdd) return '';
  final buf = StringBuffer();
  for (var i = 0; i < hex.length; i += 2) {
    final byte = int.tryParse(hex.substring(i, i + 2), radix: 16);
    if (byte == null) return '';
    buf.writeCharCode(byte ^ 0x38);
  }
  final decoded = buf.toString();
  if (decoded.startsWith('http')) return decoded;
  if (decoded.startsWith('/')) {
    return 'https://allanime.day${decoded.replaceFirst('/clock', '/clock.json')}';
  }
  return decoded;
}

/// Pure-Dart Dean Edwards JS unpacker (`eval(function(p,a,c,k,e,d){...})`).
/// Used to extract direct `.m3u8` URLs from Kwik (AnimePahe), StreamWish, etc.
String unpackDeanEdwards(String html) {
  const digits = '0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ';
  String encodeBase(int value, int radix) {
    if (radix < 2 || radix > digits.length) return value.toString();
    if (value == 0) return '0';
    var n = value;
    final out = StringBuffer();
    while (n > 0) {
      out.write(digits[n % radix]);
      n ~/= radix;
    }
    return out.toString().split('').reversed.join();
  }

  final m = RegExp(
    r"eval\(function\(p,a,c,k,e,[dr]\)\{[\s\S]*?\}\('((?:\\.|[^'\\])*)'\s*,\s*(\d+)\s*,\s*(\d+)\s*,\s*'((?:\\.|[^'\\])*)'\.split\('\|'\)",
  ).firstMatch(html);
  if (m == null) return '';

  var payload = (m.group(1) ?? '')
      .replaceAll(r"\'", "'")
      .replaceAll(r'\"', '"')
      .replaceAll(r'\\', r'\');
  final radix = int.tryParse(m.group(2) ?? '') ?? 36;
  var count = int.tryParse(m.group(3) ?? '') ?? 0;
  final keywords = (m.group(4) ?? '').split('|');
  if (keywords.isEmpty) return '';

  final dict = <String, String>{};
  while (count > 0) {
    count--;
    final key = encodeBase(count, radix);
    final val = (count < keywords.length && keywords[count].isNotEmpty)
        ? keywords[count]
        : key;
    dict[key] = val;
  }

  payload = payload.replaceAllMapped(
    RegExp(r'\b[0-9a-zA-Z]+\b'),
    (wm) => dict[wm.group(0)!] ?? wm.group(0)!,
  );
  return payload;
}

/// Parses HTML anchor blocks from Zoro/HiAnime/9AnimeTV-style episode lists.
List<SEpisode> parseZoroStyleEpisodes(
  String html, {
  bool defaultHasDub = false,
}) {
  final out = <SEpisode>[];
  final seen = <String>{};
  for (final m in RegExp(
    r'<a\b([^>]*class="[^"]*\bep-item\b[^"]*"[^>]*)>([\s\S]*?)</a>',
    caseSensitive: false,
  ).allMatches(html)) {
    final attrs = m.group(1) ?? '';
    final dataId = extractAttr(attrs, 'data-id').trim();
    final dataNum = extractAttr(attrs, 'data-number').trim();
    final title = extractAttr(attrs, 'title').trim();
    final href = extractAttr(attrs, 'href').trim();
    if (dataId.isEmpty || !seen.add(dataId)) continue;
    final numVal =
        double.tryParse(dataNum) ?? parseEpisodeNumFromText(title, fallback: out.length + 1);
    final label = title.isNotEmpty ? decodeEntities(title) : 'Episode ${numVal.round()}';
    out.add(SEpisode(
      url: href.isNotEmpty ? '$dataId|$href' : dataId,
      name: label,
      episodeNumber: numVal,
      hasSub: true,
      hasDub: defaultHasDub,
    ));
  }
  out.sort((a, b) => a.episodeNumber.compareTo(b.episodeNumber));
  return out;
}

/// Parses Zoro/HiAnime/9AnimeTV-style film list items for search/popular/latest.
List<SAnime> parseZoroStyleCards(
  String html, {
  required String base,
  required String sourceId,
  required String sourceName,
}) {
  final out = <SAnime>[];
  final seen = <String>{};
  for (final m in RegExp(
    r'<div\b[^>]*class="[^"]*\bflw-item\b[^"]*"[^>]*>([\s\S]*?)(?=<div\b[^>]*class="[^"]*\bflw-item\b|$)',
    caseSensitive: false,
  ).allMatches(html)) {
    final block = m.group(1) ?? '';
    final link = RegExp(
      r'<a\b[^>]*class="[^"]*\bdynamic-name\b[^"]*"[^>]*>([\s\S]*?)</a>',
      caseSensitive: false,
    ).firstMatch(block);
    final fallbackLink = RegExp(r'<a\b[^>]*href="(/[^"]+)"[^>]*>', caseSensitive: false)
        .firstMatch(block);
    final rawHref = link != null
        ? extractAttr(link.group(0) ?? '', 'href')
        : (fallbackLink?.group(1) ?? '');
    if (rawHref.isEmpty) continue;
    final cleanHref = rawHref.split('?').first.trim();
    if (!seen.add(cleanHref)) continue;
    final rawTitle = link != null
        ? stripTags(link.group(1) ?? '')
        : extractAttr(fallbackLink?.group(0) ?? '', 'title');
    final title = rawTitle.trim().isNotEmpty
        ? rawTitle.trim()
        : cleanHref.split('/').where((s) => s.isNotEmpty).last.replaceAll('-', ' ');
    final imgTag =
        RegExp(r'<img\b([^>]*)>', caseSensitive: false).firstMatch(block)?.group(0) ?? '';
    final img = extractAttr(imgTag, 'data-src').isNotEmpty
        ? extractAttr(imgTag, 'data-src')
        : extractAttr(imgTag, 'src');
    final subCount = int.tryParse(
      RegExp(r'tick-sub[^>]*>(\d+)<', caseSensitive: false).firstMatch(block)?.group(1) ?? '',
    );
    final dubCount = int.tryParse(
      RegExp(r'tick-dub[^>]*>(\d+)<', caseSensitive: false).firstMatch(block)?.group(1) ?? '',
    );
    final epCount = subCount ?? dubCount;
    out.add(SAnime(
      url: cleanHref,
      title: decodeEntities(title),
      thumbnailUrl: img.isNotEmpty ? resolveUrl(base, img) : '',
      sourceId: sourceId,
      sourceName: sourceName,
      episodeCount: epCount,
    ));
  }
  return out;
}

// ===========================================================================
// 1. AllAnime (api.allanime.day/api — Sub & Dub, direct HLS/MP4)
// ===========================================================================

class AllAnimeSource extends AnimeHttpSource {
  AllAnimeSource({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;
  static const String _referer = 'https://allmanga.to';

  @override
  String get id => 'allanime';
  @override
  String get pkg => 'eu.kanade.tachiyomi.animeextension.en.allanime';
  @override
  String get name => 'AllAnime';
  @override
  String get baseUrl => 'https://allanime.day';
  @override
  bool get supportsDub => true;
  @override
  int get priority => 96;

  Map<String, String> get _headers => const {
        'User-Agent': _kExtraUa,
        'Referer': _referer,
        'Origin': _referer,
        'Accept': 'application/json',
      };

  Future<Map<String, dynamic>?> _gql(
    String query,
    Map<String, dynamic> variables,
  ) async {
    const endpoints = [
      'https://api.allanime.day/api',
      'https://api.allanime.to/api',
    ];
    final varsJson = jsonEncode(variables);
    for (final ep in endpoints) {
      try {
        final uri = Uri.parse(ep).replace(queryParameters: {
          'variables': varsJson,
          'query': query,
        });
        final res = await _client
            .get(uri, headers: _headers)
            .timeout(const Duration(seconds: 9));
        if (res.statusCode == 200) {
          final decoded = jsonDecode(res.body);
          if (decoded is Map<String, dynamic> && decoded['data'] != null) {
            return decoded;
          }
        }
      } catch (e) { debugPrint('ignored error: $e'); }
      try {
        final res = await _client
            .post(
              Uri.parse(ep),
              headers: {
                ..._headers,
                'Content-Type': 'application/json',
              },
              body: jsonEncode({
                'variables': variables,
                'query': query,
              }),
            )
            .timeout(const Duration(seconds: 9));
        if (res.statusCode == 200) {
          final decoded = jsonDecode(res.body);
          if (decoded is Map<String, dynamic> && decoded['data'] != null) {
            return decoded;
          }
        }
      } catch (e) { debugPrint('ignored error: $e'); }
    }
    return null;
  }

  List<SAnime> _parseShows(Map<String, dynamic>? json) {
    final edges = (((json?['data'] as Map?)?['shows'] as Map?)?['edges'] as List?) ??
        const [];
    final out = <SAnime>[];
    for (final raw in edges.whereType<Map>()) {
      final m = raw.cast<String, dynamic>();
      final showId = '${m['_id'] ?? ''}'.trim();
      final title = '${m['englishName'] ?? m['name'] ?? ''}'.trim();
      if (showId.isEmpty || title.isEmpty) continue;
      final avail = m['availableEpisodes'] is Map
          ? (m['availableEpisodes'] as Map).cast<String, dynamic>()
          : const <String, dynamic>{};
      final subCount = (avail['sub'] as num?)?.toInt() ?? 0;
      final dubCount = (avail['dub'] as num?)?.toInt() ?? 0;
      final epCount = subCount > dubCount ? subCount : dubCount;
      final thumb = '${m['thumbnail'] ?? ''}'.trim();
      out.add(SAnime(
        url: showId,
        title: title,
        thumbnailUrl: thumb.startsWith('http') ? thumb : '',
        sourceId: id,
        sourceName: name,
        episodeCount: epCount > 0 ? epCount : null,
      ));
    }
    return out;
  }

  @override
  Future<AnimesPage> getPopularAnime(int page) async {
    const q = r'''
      query ($page: Int, $limit: Int) {
        shows(limit: $limit, page: $page, translationType: sub, countryOrigin: ALL) {
          edges { _id name englishName thumbnail availableEpisodes }
        }
      }
    ''';
    final json = await _gql(q, {'page': page, 'limit': 24});
    final items = _parseShows(json);
    return AnimesPage(items, items.length >= 20);
  }

  @override
  Future<AnimesPage> getLatestUpdates(int page) => getPopularAnime(page);

  @override
  Future<AnimesPage> getSearchAnime(int page, String query) async {
    const q = r'''
      query ($search: SearchInput, $limit: Int, $page: Int, $translationType: VaildTranslationTypeEnumType, $countryOrigin: VaildCountryOriginEnumType) {
        shows(search: $search, limit: $limit, page: $page, translationType: $translationType, countryOrigin: $countryOrigin) {
          edges { _id name englishName thumbnail availableEpisodes }
        }
      }
    ''';
    final json = await _gql(q, {
      'search': {'allowAdult': false, 'allowUnknown': false, 'query': query},
      'limit': 20,
      'page': page,
      'translationType': 'sub',
      'countryOrigin': 'ALL',
    });
    final items = _parseShows(json);
    return AnimesPage(items, items.length >= 18);
  }

  @override
  Future<SAnime> getAnimeDetails(SAnime anime) async => anime;

  @override
  Future<List<SEpisode>> getEpisodeList(SAnime anime) async {
    const q = r'''
      query ($showId: String!) {
        show(_id: $showId) {
          _id
          availableEpisodesDetail
        }
      }
    ''';
    final json = await _gql(q, {'showId': anime.url});
    final detail = (((json?['data'] as Map?)?['show'] as Map?)?['availableEpisodesDetail']);
    if (detail is! Map) return const [];
    final subSet = ((detail['sub'] as List?) ?? const []).map((e) => '$e').toSet();
    final dubSet = ((detail['dub'] as List?) ?? const []).map((e) => '$e').toSet();
    final allKeys = <String>{...subSet, ...dubSet}.toList();
    allKeys.sort((a, b) =>
        (double.tryParse(a) ?? 9999).compareTo(double.tryParse(b) ?? 9999));

    final out = <SEpisode>[];
    for (final epKey in allKeys) {
      final numVal = double.tryParse(epKey);
      if (numVal == null) continue;
      final hasSub = subSet.contains(epKey);
      final hasDub = dubSet.contains(epKey);
      out.add(SEpisode(
        url: '${anime.url}|$epKey',
        name: 'Episode ${numVal == numVal.roundToDouble() ? numVal.round() : epKey}',
        episodeNumber: numVal,
        hasSub: hasSub,
        hasDub: hasDub,
      ));
    }
    return out;
  }

  @override
  Future<List<AnimeVideo>> getVideoList(
    SEpisode episode, {
    String audio = 'sub',
  }) async {
    final normAudio = audio == 'dub' ? 'dub' : 'sub';
    if (normAudio == 'dub' && !episode.hasDub) return const [];
    if (normAudio == 'sub' && !episode.hasSub) return const [];
    final parts = episode.url.split('|');
    if (parts.length < 2) return const [];
    final showId = parts[0];
    final epStr = parts[1];

    const q = r'''
      query ($showId: String!, $translationType: VaildTranslationTypeEnumType!, $episodeString: String!) {
        episode(showId: $showId, translationType: $translationType, episodeString: $episodeString) {
          sourceUrls
        }
      }
    ''';
    final json = await _gql(q, {
      'showId': showId,
      'translationType': normAudio,
      'episodeString': epStr,
    });
    final sources = (((json?['data'] as Map?)?['episode'] as Map?)?['sourceUrls'] as List?) ??
        const [];
    if (sources.isEmpty) return const [];

    final out = <AnimeVideo>[];
    final candidates = <({String name, String url})>[];
    for (final raw in sources.whereType<Map>()) {
      final rawUrl = '${raw['sourceUrl'] ?? ''}';
      final srcName = '${raw['sourceName'] ?? 'AllAnime'}'.trim();
      final decoded = decodeAllAnimeSourceUrl(rawUrl);
      if (decoded.isEmpty || !decoded.startsWith('http')) continue;
      candidates.add((name: srcName.isNotEmpty ? srcName : 'AllAnime', url: decoded));
    }

    final resolved = await Future.wait(candidates.take(6).map((c) async {
      final lower = c.url.toLowerCase();
      if (lower.contains('/clock.json') || lower.contains('allanime.day/apivtwo')) {
        try {
          final res = await _client
              .get(Uri.parse(c.url), headers: _headers)
              .timeout(const Duration(seconds: 7));
          if (res.statusCode == 200) {
            final data = jsonDecode(res.body);
            final links = data is Map ? (data['links'] as List? ?? const []) : const [];
            final list = <AnimeVideo>[];
            for (final l in links.whereType<Map>()) {
              final linkUrl = '${l['link'] ?? ''}'.trim();
              if (!linkUrl.startsWith('http')) continue;
              final isHls = l['hls'] == true || linkUrl.toLowerCase().contains('.m3u8');
              final resLabel = '${l['resolutionStr'] ?? c.name}'.trim();
              final subs = <AnimeSubtitle>[];
              for (final s in ((l['subtitles'] as List?) ?? const []).whereType<Map>()) {
                final sUrl = '${s['src'] ?? ''}'.trim();
                if (sUrl.startsWith('http')) {
                  subs.add(AnimeSubtitle(
                    url: sUrl,
                    label: '${s['label'] ?? s['lang'] ?? 'English'}',
                    lang: '${s['lang'] ?? 'en'}',
                    format: sUrl.toLowerCase().contains('.ass') ? 'ass' : 'vtt',
                    isDefault: subs.isEmpty,
                  ));
                }
              }
              list.add(AnimeVideo(
                url: linkUrl,
                quality: resLabel.isNotEmpty ? '${c.name} $resLabel' : c.name,
                headers: const {'Referer': _referer},
                audio: normAudio,
                type: isHls ? 'hls' : 'mp4',
                subtitles: subs,
              ));
            }
            return list;
          }
        } catch (e) { debugPrint('ignored error: $e'); }
        return const <AnimeVideo>[];
      }
      if (lower.contains('.m3u8')) {
        return [
          AnimeVideo(
            url: c.url,
            quality: c.name,
            headers: const {'Referer': _referer},
            audio: normAudio,
            type: 'hls',
          ),
        ];
      }
      if (RegExp(r'\.(mp4|webm)(\?|$)', caseSensitive: false).hasMatch(lower)) {
        return [
          AnimeVideo(
            url: c.url,
            quality: c.name,
            headers: const {'Referer': _referer},
            audio: normAudio,
            type: 'mp4',
          ),
        ];
      }
      return [
        AnimeVideo(
          url: c.url,
          quality: '${c.name} Embed',
          headers: const {'Referer': _referer},
          audio: normAudio,
          type: 'embed',
        ),
      ];
    }));

    for (final batch in resolved) {
      out.addAll(batch);
    }
    // Sort direct HLS/MP4 before embeds.
    out.sort((a, b) {
      int rank(AnimeVideo v) => v.type == 'hls' ? 0 : (v.type == 'mp4' ? 1 : 2);
      return rank(a).compareTo(rank(b));
    });
    return out;
  }

  @override
  Future<List<SEpisode>> resolveEpisodesForTitle({
    required AnimeTitle anime,
    List<String> titles = const [],
    int? expectedEpisodes,
    int? malId,
    int prequelOffset = 0,
  }) =>
      _defaultResolveEpisodes(
        this,
        anime: anime,
        titles: titles,
        expectedEpisodes: expectedEpisodes,
      );
}

// ===========================================================================
// 2. HiAnime (hianime.to / hianimez.to / aniwatchtv.to — Sub & Dub)
// ===========================================================================

class HiAnimeSource extends AnimeHttpSource {
  HiAnimeSource({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;
  static const List<String> _mirrors = [
    'https://hianime.to',
    'https://hianimez.to',
    'https://aniwatchtv.to',
  ];
  String _activeBase = _mirrors.first;

  @override
  String get id => 'hianime';
  @override
  String get pkg => 'eu.kanade.tachiyomi.animeextension.en.hianime';
  @override
  String get name => 'HiAnime';
  @override
  String get baseUrl => _activeBase;
  @override
  bool get supportsDub => true;
  @override
  bool get defaultEnabled => false;
  @override
  int get priority => 94;

  Map<String, String> _headers(String base, {bool ajax = false}) => {
        'User-Agent': _kExtraUa,
        'Referer': '$base/',
        if (ajax) 'X-Requested-With': 'XMLHttpRequest',
        'Accept': ajax ? 'application/json, text/html, */*' : 'text/html,*/*',
      };

  Future<({String base, String body})?> _getWithMirror(
    String path, {
    bool ajax = false,
  }) async {
    final ordered = [
      _activeBase,
      for (final m in _mirrors)
        if (m != _activeBase) m,
    ];
    for (final base in ordered) {
      try {
        final res = await _client
            .get(Uri.parse('$base$path'), headers: _headers(base, ajax: ajax))
            .timeout(const Duration(seconds: 7));
        if (res.statusCode == 200 && res.body.isNotEmpty) {
          _activeBase = base;
          return (base: base, body: res.body);
        }
      } catch (e) { debugPrint('ignored error: $e'); }
    }
    return null;
  }

  @override
  Future<AnimesPage> getPopularAnime(int page) async {
    final res = await _getWithMirror('/most-popular?page=$page');
    if (res == null) return AnimesPage.empty;
    final items = parseZoroStyleCards(
      res.body,
      base: res.base,
      sourceId: id,
      sourceName: name,
    );
    return AnimesPage(items, items.length >= 16);
  }

  @override
  Future<AnimesPage> getLatestUpdates(int page) async {
    final res = await _getWithMirror('/recently-updated?page=$page');
    if (res == null) return AnimesPage.empty;
    final items = parseZoroStyleCards(
      res.body,
      base: res.base,
      sourceId: id,
      sourceName: name,
    );
    return AnimesPage(items, items.length >= 16);
  }

  @override
  Future<AnimesPage> getSearchAnime(int page, String query) async {
    final q = Uri.encodeQueryComponent(query);
    final res = await _getWithMirror('/search?keyword=$q&page=$page');
    if (res == null) return AnimesPage.empty;
    final items = parseZoroStyleCards(
      res.body,
      base: res.base,
      sourceId: id,
      sourceName: name,
    );
    return AnimesPage(items, items.length >= 16);
  }

  @override
  Future<SAnime> getAnimeDetails(SAnime anime) async => anime;

  @override
  Future<List<SEpisode>> getEpisodeList(SAnime anime) async {
    final idMatch = RegExp(r'-(\d+)(?:[/?]|$)').firstMatch(anime.url);
    final numericId = idMatch?.group(1);
    if (numericId == null) return const [];
    final res = await _getWithMirror('/ajax/v2/episode/list/$numericId', ajax: true);
    if (res == null) return const [];
    try {
      final decoded = jsonDecode(res.body);
      final html = decoded is Map ? '${decoded['html'] ?? ''}' : '';
      if (html.isEmpty) return const [];
      return parseZoroStyleEpisodes(html, defaultHasDub: true);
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
    final epId = episode.url.split('|').first.trim();
    if (epId.isEmpty) return const [];
    final srvRes = await _getWithMirror(
      '/ajax/v2/episode/servers?episodeId=$epId',
      ajax: true,
    );
    if (srvRes == null) return const [];

    String html = '';
    try {
      final decoded = jsonDecode(srvRes.body);
      html = decoded is Map ? '${decoded['html'] ?? ''}' : '';
    } catch (_) {
      return const [];
    }
    if (html.isEmpty) return const [];

    final serverItems = <({String id, String name})>[];
    for (final m in RegExp(
      r'<div\b([^>]*class="[^"]*\bserver-item\b[^"]*"[^>]*)>([\s\S]*?)</div>',
      caseSensitive: false,
    ).allMatches(html)) {
      final attrs = m.group(1) ?? '';
      final type = extractAttr(attrs, 'data-type').toLowerCase();
      if (normAudio == 'dub' && type != 'dub') continue;
      if (normAudio == 'sub' && type != 'sub' && type != 'raw') continue;
      final serverId = extractAttr(attrs, 'data-id').trim();
      final label = stripTags(m.group(2) ?? '').trim();
      if (serverId.isEmpty) continue;
      serverItems.add((id: serverId, name: label.isNotEmpty ? label : 'HiAnime'));
    }

    if (serverItems.isEmpty) return const [];

    final out = <AnimeVideo>[];
    final links = await Future.wait(serverItems.take(4).map((item) async {
      final srcRes = await _getWithMirror(
        '/ajax/v2/episode/sources?id=${item.id}',
        ajax: true,
      );
      if (srcRes == null) return null;
      try {
        final decoded = jsonDecode(srcRes.body);
        final link = decoded is Map ? '${decoded['link'] ?? ''}'.trim() : '';
        if (!link.startsWith('http')) return null;
        return (name: item.name, link: link);
      } catch (_) {
        return null;
      }
    }));

    for (final entry in links) {
      if (entry == null) continue;
      final isHls = entry.link.toLowerCase().contains('.m3u8');
      out.add(AnimeVideo(
        url: entry.link,
        quality: '${entry.name} ${normAudio.toUpperCase()}',
        headers: {'Referer': '${Uri.tryParse(entry.link)?.origin ?? _activeBase}/'},
        audio: normAudio,
        type: isHls ? 'hls' : 'embed',
      ));
    }
    return out;
  }

  @override
  Future<List<SEpisode>> resolveEpisodesForTitle({
    required AnimeTitle anime,
    List<String> titles = const [],
    int? expectedEpisodes,
    int? malId,
    int prequelOffset = 0,
  }) =>
      _defaultResolveEpisodes(
        this,
        anime: anime,
        titles: titles,
        expectedEpisodes: expectedEpisodes,
      );
}

// ===========================================================================
// 3. AnimePahe (animepahe.si / animepahe.ru — JSON API, Sub & Dub)
// ===========================================================================

class AnimePaheSource extends AnimeHttpSource {
  AnimePaheSource({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;
  static const List<String> _mirrors = [
    'https://animepahe.si',
    'https://animepahe.ru',
    'https://animepahe.pw',
    'https://animepahe.nl',
    'https://animepahe.com.im',
    'https://animepahe.org',
  ];
  String _activeBase = _mirrors.first;

  @override
  String get id => 'animepahe';
  @override
  String get pkg => 'eu.kanade.tachiyomi.animeextension.en.animepahe';
  @override
  String get name => 'AnimePahe';
  @override
  String get baseUrl => _activeBase;
  @override
  bool get supportsDub => true;
  @override
  int get priority => 92;

  Map<String, String> _headers(String base) => {
        'User-Agent': _kExtraUa,
        'Referer': '$base/',
        'Cookie': '__ddg1_=;__ddg2_=;',
        'Accept': 'application/json, text/html, */*',
      };

  Future<({String base, String body})?> _getWithMirror(String path) async {
    final ordered = [
      _activeBase,
      for (final m in _mirrors)
        if (m != _activeBase) m,
    ];
    for (final base in ordered) {
      try {
        final res = await _client
            .get(Uri.parse('$base$path'), headers: _headers(base))
            .timeout(const Duration(seconds: 7));
        if (res.statusCode == 200 && res.body.isNotEmpty) {
          _activeBase = base;
          return (base: base, body: res.body);
        }
      } catch (e) { debugPrint('ignored error: $e'); }
    }
    return null;
  }

  @override
  Future<AnimesPage> getPopularAnime(int page) => getLatestUpdates(page);

  @override
  Future<AnimesPage> getLatestUpdates(int page) async {
    final res = await _getWithMirror('/api?m=airing&page=$page');
    if (res == null) return AnimesPage.empty;
    try {
      final decoded = jsonDecode(res.body);
      final data = decoded is Map ? (decoded['data'] as List? ?? const []) : const [];
      final out = <SAnime>[];
      final seen = <String>{};
      for (final raw in data.whereType<Map>()) {
        final session = '${raw['anime_session'] ?? raw['session'] ?? ''}'.trim();
        final title = '${raw['anime_title'] ?? raw['title'] ?? ''}'.trim();
        if (session.isEmpty || title.isEmpty || !seen.add(session)) continue;
        out.add(SAnime(
          url: session,
          title: title,
          thumbnailUrl: '${raw['snapshot'] ?? raw['poster'] ?? ''}'.trim(),
          sourceId: id,
          sourceName: name,
          episodeCount: (raw['episode'] as num?)?.toInt(),
        ));
      }
      return AnimesPage(out, out.length >= 10);
    } catch (_) {
      return AnimesPage.empty;
    }
  }

  @override
  Future<AnimesPage> getSearchAnime(int page, String query) async {
    final q = Uri.encodeQueryComponent(query);
    final res = await _getWithMirror('/api?m=search&q=$q');
    if (res == null) return AnimesPage.empty;
    try {
      final decoded = jsonDecode(res.body);
      final data = decoded is Map ? (decoded['data'] as List? ?? const []) : const [];
      final out = <SAnime>[];
      for (final raw in data.whereType<Map>()) {
        final session = '${raw['session'] ?? ''}'.trim();
        final title = '${raw['title'] ?? ''}'.trim();
        if (session.isEmpty || title.isEmpty) continue;
        out.add(SAnime(
          url: session,
          title: title,
          thumbnailUrl: '${raw['poster'] ?? ''}'.trim(),
          year: (raw['year'] as num?)?.toInt(),
          format: '${raw['type'] ?? ''}',
          episodeCount: (raw['episodes'] as num?)?.toInt(),
          sourceId: id,
          sourceName: name,
        ));
      }
      return AnimesPage(out, false);
    } catch (_) {
      return AnimesPage.empty;
    }
  }

  @override
  Future<SAnime> getAnimeDetails(SAnime anime) async => anime;

  @override
  Future<List<SEpisode>> getEpisodeList(SAnime anime) async {
    final session = anime.url.trim();
    if (session.isEmpty) return const [];
    final first = await _getWithMirror(
      '/api?m=release&id=$session&sort=episode_asc&page=1',
    );
    if (first == null) return const [];
    try {
      final decoded = jsonDecode(first.body);
      if (decoded is! Map) return const [];
      final allRaw = <dynamic>[...(decoded['data'] as List? ?? const [])];
      final lastPage = (decoded['last_page'] as num?)?.toInt() ?? 1;
      if (lastPage > 1) {
        final maxPages = lastPage > 4 ? 4 : lastPage;
        final extras = await Future.wait([
          for (var p = 2; p <= maxPages; p++)
            _getWithMirror('/api?m=release&id=$session&sort=episode_asc&page=$p'),
        ]);
        for (final r in extras) {
          if (r == null) continue;
          try {
            final j = jsonDecode(r.body);
            if (j is Map && j['data'] is List) {
              allRaw.addAll(j['data'] as List);
            }
          } catch (e) { debugPrint('ignored error: $e'); }
        }
      }
      final out = <SEpisode>[];
      final seen = <int>{};
      for (final raw in allRaw.whereType<Map>()) {
        final epNum = (raw['episode'] as num?)?.toDouble();
        final epSession = '${raw['session'] ?? ''}'.trim();
        if (epNum == null || epSession.isEmpty) continue;
        final intNum = epNum.round();
        if (!seen.add(intNum)) continue;
        final epTitle = '${raw['title'] ?? ''}'.trim();
        out.add(SEpisode(
          url: '/play/$session/$epSession',
          name: epTitle.isNotEmpty ? epTitle : 'Episode $intNum',
          episodeNumber: epNum,
          thumbnailUrl: '${raw['snapshot'] ?? ''}'.trim(),
          hasSub: true,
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
    final normAudio = audio == 'dub' ? 'dub' : 'sub';
    final res = await _getWithMirror(episode.url);
    if (res == null) return const [];
    final out = <AnimeVideo>[];
    for (final m in RegExp(
      r'<button\b([^>]*data-src="[^"]+"[^>]*)>',
      caseSensitive: false,
    ).allMatches(res.body)) {
      final attrs = m.group(1) ?? '';
      final src = extractAttr(attrs, 'data-src').trim();
      final btnAudio = extractAttr(attrs, 'data-audio').trim().toLowerCase();
      final resolution = extractAttr(attrs, 'data-resolution').trim();
      final fansub = extractAttr(attrs, 'data-fansub').trim();
      if (!src.startsWith('http')) continue;
      final isDub = btnAudio == 'eng' || btnAudio == 'dub';
      if (normAudio == 'dub' && !isDub) continue;
      if (normAudio == 'sub' && isDub) continue;
      final labelParts = <String>[
        if (fansub.isNotEmpty) fansub else 'Kwik',
        if (resolution.isNotEmpty) '${resolution}p',
      ];
      final label = labelParts.join(' ');
      // Try pure-Dart Kwik JS unpacker for direct HLS (.m3u8) first!
      final kwikOrigin = Uri.tryParse(src)?.origin ?? 'https://kwik.cx';
      try {
        final kRes = await _client
            .get(Uri.parse(src), headers: {
              'User-Agent': _kExtraUa,
              'Referer': '${res.base}/',
            })
            .timeout(const Duration(seconds: 6));
        if (kRes.statusCode == 200 && kRes.body.isNotEmpty) {
          final unpacked = unpackDeanEdwards(kRes.body);
          final m3u8Match = RegExp(
            r'''https?://[^"'\s]+\.m3u8[^"'\s]*''',
            caseSensitive: false,
          ).firstMatch(unpacked.isNotEmpty ? unpacked : kRes.body);
          if (m3u8Match != null) {
            out.add(AnimeVideo(
              url: m3u8Match.group(0)!,
              quality: '$label HLS',
              headers: {'Referer': '$kwikOrigin/'},
              audio: normAudio,
              type: 'hls',
            ));
            continue;
          }
        }
      } catch (e) { debugPrint('ignored error: $e'); }
      out.add(AnimeVideo(
        url: src,
        quality: '$label Embed',
        headers: {'Referer': '${res.base}/'},
        audio: normAudio,
        type: 'embed',
      ));
    }
    out.sort((a, b) {
      int rank(AnimeVideo v) => v.type == 'hls' ? 0 : (v.type == 'mp4' ? 1 : 2);
      return rank(a).compareTo(rank(b));
    });
    return out;
  }

  @override
  Future<List<SEpisode>> resolveEpisodesForTitle({
    required AnimeTitle anime,
    List<String> titles = const [],
    int? expectedEpisodes,
    int? malId,
    int prequelOffset = 0,
  }) =>
      _defaultResolveEpisodes(
        this,
        anime: anime,
        titles: titles,
        expectedEpisodes: expectedEpisodes,
      );
}

// ===========================================================================
// 4. Gogoanime (anitaku.bz / gogoanime3.co / anitaku.pe — True Sub & Dub slugs)
// ===========================================================================

class GogoanimeSource extends AnimeHttpSource {
  GogoanimeSource({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;
  static const List<String> _mirrors = [
    'https://gogoanime.by',
    'https://anitaku.to',
    'https://anitaku.pe',
    'https://gogoanime3.co',
    'https://gogoanime3.cc',
  ];
  String _activeBase = _mirrors.first;

  @override
  String get id => 'gogoanime';
  @override
  String get pkg => 'eu.kanade.tachiyomi.animeextension.en.gogoanime';
  @override
  String get name => 'Gogoanime';
  @override
  String get baseUrl => _activeBase;
  @override
  bool get supportsDub => true;
  @override
  int get priority => 88;

  Future<({String base, String body})?> _getWithMirror(String path) async {
    final ordered = [
      _activeBase,
      for (final m in _mirrors)
        if (m != _activeBase) m,
    ];
    for (final base in ordered) {
      try {
        final res = await _client
            .get(Uri.parse('$base$path'), headers: {
              'User-Agent': _kExtraUa,
              'Referer': '$base/',
            })
            .timeout(const Duration(seconds: 7));
        if (res.statusCode == 200 && res.body.isNotEmpty) {
          _activeBase = base;
          return (base: base, body: res.body);
        }
      } catch (e) { debugPrint('ignored error: $e'); }
    }
    return null;
  }

  List<SAnime> _parseList(String html, String base) {
    final out = <SAnime>[];
    final seen = <String>{};
    for (final m in RegExp(
      r'<li\b[^>]*>([\s\S]*?)</li>',
      caseSensitive: false,
    ).allMatches(html)) {
      final block = m.group(1) ?? '';
      final hrefMatch = RegExp(
        r'''href=["'](/category/[^"']+|/[^"']*-episode-\d+[^"']*)["']''',
        caseSensitive: false,
      ).firstMatch(block);
      if (hrefMatch == null) continue;
      final href = hrefMatch.group(1) ?? '';
      final clean = href.contains('/category/')
          ? href
          : '/category/${href.replaceFirst(RegExp(r'^/'), '').replaceFirst(RegExp(r'-episode-\d+.*$'), '')}';
      if (!seen.add(clean)) continue;
      final title = extractAttr(
        RegExp(r'<a\b[^>]*title="[^"]+"[^>]*>', caseSensitive: false)
                .firstMatch(block)
                ?.group(0) ??
            '',
        'title',
      ).trim();
      final img = extractAttr(
        RegExp(r'<img\b[^>]*>', caseSensitive: false).firstMatch(block)?.group(0) ?? '',
        'src',
      ).trim();
      if (title.isEmpty) continue;
      out.add(SAnime(
        url: clean,
        title: decodeEntities(title),
        thumbnailUrl: img.isNotEmpty ? resolveUrl(base, img) : '',
        sourceId: id,
        sourceName: name,
      ));
    }
    return out;
  }

  @override
  Future<AnimesPage> getPopularAnime(int page) async {
    final res = await _getWithMirror('/popular.html?page=$page');
    if (res == null) return AnimesPage.empty;
    final items = _parseList(res.body, res.base);
    return AnimesPage(items, items.length >= 16);
  }

  @override
  Future<AnimesPage> getLatestUpdates(int page) async {
    final res = await _getWithMirror('/home.html?page=$page');
    if (res == null) return AnimesPage.empty;
    final items = _parseList(res.body, res.base);
    return AnimesPage(items, items.length >= 16);
  }

  @override
  Future<AnimesPage> getSearchAnime(int page, String query) async {
    final q = Uri.encodeQueryComponent(query);
    final res = await _getWithMirror('/search.html?keyword=$q&page=$page');
    if (res == null) return AnimesPage.empty;
    final items = _parseList(res.body, res.base);
    return AnimesPage(items, items.length >= 16);
  }

  @override
  Future<SAnime> getAnimeDetails(SAnime anime) async => anime;

  @override
  Future<List<SEpisode>> getEpisodeList(SAnime anime) async {
    final res = await _getWithMirror(anime.url);
    if (res == null) return const [];
    final isDubTitle = anime.url.toLowerCase().endsWith('-dub') ||
        anime.title.toLowerCase().contains('(dub)');
    final epEndMatch =
        RegExp(r'ep_end\s*=\s*["' "'" r'](\d+)["' "'" r']').firstMatch(res.body);
    final aliasMatch =
        RegExp(r'id="alias_anime"\s+value="([^"]+)"').firstMatch(res.body);
    final epEnd = int.tryParse(epEndMatch?.group(1) ?? '') ?? 0;
    final slug = aliasMatch?.group(1)?.trim() ??
        anime.url.replaceFirst(RegExp(r'^/category/'), '').trim();
    if (epEnd <= 0 || slug.isEmpty) return const [];

    return [
      for (var n = 1; n <= epEnd; n++)
        SEpisode(
          url: '/$slug-episode-$n',
          name: 'Episode $n',
          episodeNumber: n.toDouble(),
          hasSub: !isDubTitle,
          hasDub: isDubTitle,
        ),
    ];
  }

  @override
  Future<List<AnimeVideo>> getVideoList(
    SEpisode episode, {
    String audio = 'sub',
  }) async {
    final normAudio = audio == 'dub' ? 'dub' : 'sub';
    var epPath = episode.url;
    if (normAudio == 'dub' && !epPath.contains('-dub-episode-')) {
      epPath = epPath.replaceFirst('-episode-', '-dub-episode-');
    } else if (normAudio == 'sub' && epPath.contains('-dub-episode-')) {
      epPath = epPath.replaceFirst('-dub-episode-', '-episode-');
    }
    final res = await _getWithMirror(epPath);
    if (res == null) return const [];

    final out = <AnimeVideo>[];
    final seen = <String>{};
    for (final m in RegExp(
      r'''data-video=["']([^"']+)["']''',
      caseSensitive: false,
    ).allMatches(res.body)) {
      final rawUrl = resolveUrl(res.base, decodeEntities(m.group(1) ?? ''));
      if (!rawUrl.startsWith('http') || !seen.add(rawUrl)) continue;
      final label = Uri.tryParse(rawUrl)?.host.replaceFirst('www.', '') ?? 'Gogo';
      out.add(AnimeVideo(
        url: rawUrl,
        quality: '$label ${normAudio.toUpperCase()}',
        headers: {'Referer': '${res.base}/'},
        audio: normAudio,
        type: rawUrl.toLowerCase().contains('.m3u8') ? 'hls' : 'embed',
      ));
    }
    return out;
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
    final foundSub = <String, ({SAnime item, double score})>{};
    final foundDub = <String, ({SAnime item, double score})>{};

    for (final q in queries.take(2)) {
      final page = await getSearchAnime(1, q);
      for (final item in page.animes) {
        final isDub = item.url.toLowerCase().endsWith('-dub') ||
            item.title.toLowerCase().contains('(dub)');
        final cleanTitle = item.title.replaceAll(RegExp(r'\s*\(dub\)\s*$', caseSensitive: false), '');
        final sc = titleScore(
          queryTitles: queries,
          candidateTitle: cleanTitle,
          targetYear: anime.seasonYear,
        );
        if (sc >= 0.62) {
          final bucket = isDub ? foundDub : foundSub;
          final prev = bucket[item.url];
          if (prev == null || sc > prev.score) {
            bucket[item.url] = (item: item, score: sc);
          }
        }
      }
      if (foundSub.values.any((c) => c.score >= 0.9)) break;
    }

    if (foundSub.isEmpty && foundDub.isEmpty) return const [];
    final hasDubMatch = foundDub.isNotEmpty;
    final primary = foundSub.isNotEmpty
        ? (foundSub.values.toList()..sort((a, b) => b.score.compareTo(a.score))).first.item
        : (foundDub.values.toList()..sort((a, b) => b.score.compareTo(a.score))).first.item;
    final eps = await getEpisodeList(primary);
    if (eps.isEmpty) return const [];
    return [
      for (final ep in eps)
        SEpisode(
          url: ep.url,
          name: ep.name,
          episodeNumber: ep.episodeNumber,
          hasSub: foundSub.isNotEmpty,
          hasDub: hasDubMatch,
        ),
    ];
  }
}

// ===========================================================================
// 5. AnimeKai (animekai.to / animekai.bz / animekai.cc — Sub & Dub)
// ===========================================================================

class AnimeKaiSource extends AnimeHttpSource {
  AnimeKaiSource({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;
  static const List<String> _mirrors = [
    'https://animekai.to',
    'https://animekai.bz',
    'https://animekai.cc',
    'https://animekai.me',
    'https://animekai.pw',
    'https://animekai.ro',
  ];
  String _activeBase = _mirrors.first;

  @override
  String get id => 'animekai';
  @override
  String get pkg => 'eu.kanade.tachiyomi.animeextension.en.animekai';
  @override
  String get name => 'AnimeKai';
  @override
  String get baseUrl => _activeBase;
  @override
  bool get supportsDub => true;
  @override
  int get priority => 90;

  Future<({String base, String body})?> _getWithMirror(
    String path, {
    bool ajax = false,
  }) async {
    final ordered = [
      _activeBase,
      for (final m in _mirrors)
        if (m != _activeBase) m,
    ];
    for (final base in ordered) {
      try {
        final res = await _client
            .get(Uri.parse('$base$path'), headers: {
              'User-Agent': _kExtraUa,
              'Referer': '$base/',
              if (ajax) 'X-Requested-With': 'XMLHttpRequest',
            })
            .timeout(const Duration(seconds: 7));
        if (res.statusCode == 200 && res.body.isNotEmpty) {
          _activeBase = base;
          return (base: base, body: res.body);
        }
      } catch (e) { debugPrint('ignored error: $e'); }
    }
    return null;
  }

  List<SAnime> _parseCards(String html, String base) {
    final out = <SAnime>[];
    final seen = <String>{};
    for (final m in RegExp(
      r'<div\b[^>]*class="[^"]*\baitem\b[^"]*"[^>]*>([\s\S]*?)</div>\s*</div>',
      caseSensitive: false,
    ).allMatches(html)) {
      final block = m.group(1) ?? '';
      final aMatch = RegExp(
        r'''<a\b[^>]*href=["'](/watch/[^"'?#]+)[^"']*["'][^>]*>([\s\S]*?)</a>''',
        caseSensitive: false,
      ).firstMatch(block);
      if (aMatch == null) continue;
      final href = (aMatch.group(1) ?? '').trim();
      if (href.isEmpty || !seen.add(href)) continue;
      final titleMatch = RegExp(
        r'''class="[^"]*\btitle\b[^"]*"[^>]*>([\s\S]*?)</a>''',
        caseSensitive: false,
      ).firstMatch(block);
      final title = stripTags(titleMatch?.group(1) ?? aMatch.group(2) ?? '').trim();
      if (title.isEmpty) continue;
      final imgTag = RegExp(r'<img\b[^>]*>', caseSensitive: false).firstMatch(block)?.group(0) ?? '';
      final img = extractAttr(imgTag, 'data-src').isNotEmpty
          ? extractAttr(imgTag, 'data-src')
          : extractAttr(imgTag, 'src');
      out.add(SAnime(
        url: href,
        title: title,
        thumbnailUrl: img.isNotEmpty ? resolveUrl(base, img) : '',
        sourceId: id,
        sourceName: name,
      ));
    }
    return out;
  }

  @override
  Future<AnimesPage> getPopularAnime(int page) async {
    final res = await _getWithMirror('/browser?sort=trending&page=$page');
    if (res == null) return AnimesPage.empty;
    final items = _parseCards(res.body, res.base);
    return AnimesPage(items, items.length >= 16);
  }

  @override
  Future<AnimesPage> getLatestUpdates(int page) async {
    final res = await _getWithMirror('/updates?page=$page');
    if (res == null) return AnimesPage.empty;
    final items = _parseCards(res.body, res.base);
    return AnimesPage(items, items.length >= 16);
  }

  @override
  Future<AnimesPage> getSearchAnime(int page, String query) async {
    final q = Uri.encodeQueryComponent(query);
    final res = await _getWithMirror('/browser?keyword=$q&page=$page');
    if (res == null) return AnimesPage.empty;
    final items = _parseCards(res.body, res.base);
    return AnimesPage(items, items.length >= 16);
  }

  @override
  Future<SAnime> getAnimeDetails(SAnime anime) async => anime;

  @override
  Future<List<SEpisode>> getEpisodeList(SAnime anime) async {
    final res = await _getWithMirror(anime.url);
    if (res == null) return const [];
    final out = <SEpisode>[];
    final seen = <String>{};
    for (final m in RegExp(
      r'''<a\b([^>]*\bnum=["']\d+["'][^>]*)>([\s\S]*?)</a>''',
      caseSensitive: false,
    ).allMatches(res.body)) {
      final attrs = m.group(1) ?? '';
      final token = extractAttr(attrs, 'token').trim();
      final numStr = extractAttr(attrs, 'num').trim();
      final langs = extractAttr(attrs, 'langs').trim();
      final key = token.isNotEmpty ? token : numStr;
      if (key.isEmpty || !seen.add(key)) continue;
      final numVal = double.tryParse(numStr) ?? (out.length + 1).toDouble();
      final langMask = int.tryParse(langs) ?? 3;
      out.add(SEpisode(
        url: '${anime.url}|$key',
        name: 'Episode ${numVal.round()}',
        episodeNumber: numVal,
        hasSub: (langMask & 1) != 0 || langMask == 0,
        hasDub: (langMask & 2) != 0,
      ));
    }
    out.sort((a, b) => a.episodeNumber.compareTo(b.episodeNumber));
    return out;
  }

  @override
  Future<List<AnimeVideo>> getVideoList(
    SEpisode episode, {
    String audio = 'sub',
  }) async {
    final normAudio = audio == 'dub' ? 'dub' : 'sub';
    if (normAudio == 'dub' && !episode.hasDub) return const [];
    final parts = episode.url.split('|');
    if (parts.length < 2) return const [];
    final token = parts[1];
    final res = await _getWithMirror('/ajax/links/list?token=$token', ajax: true);
    if (res == null) return const [];
    try {
      final decoded = jsonDecode(res.body);
      final html = decoded is Map ? '${decoded['result'] ?? ''}' : '';
      if (html.isEmpty) return const [];
      final out = <AnimeVideo>[];
      final re = RegExp(
        r'''data-id=["']([^"']+)["'][^>]*data-type=["']([^"']+)["'][^>]*>([\s\S]*?)</span>''',
        caseSensitive: false,
      );
      for (final m in re.allMatches(html)) {
        final linkId = m.group(1) ?? '';
        final type = (m.group(2) ?? '').toLowerCase();
        final serverName = stripTags(m.group(3) ?? '').trim();
        final matches = normAudio == 'dub'
            ? type == 'dub'
            : (type == 'sub' || type == 'softsub' || type == 'hardsub');
        if (!matches || linkId.isEmpty) continue;
        out.add(AnimeVideo(
          url: '${res.base}/ajax/links/view?id=$linkId',
          quality: serverName.isNotEmpty ? serverName : 'AnimeKai',
          headers: {'Referer': '${res.base}/'},
          audio: normAudio,
          type: 'embed',
        ));
      }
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
  }) =>
      _defaultResolveEpisodes(
        this,
        anime: anime,
        titles: titles,
        expectedEpisodes: expectedEpisodes,
      );
}

// ===========================================================================
// 6. 9AnimeTV (9animetv.to — Sub & Dub)
// ===========================================================================

class NineAnimeTvSource extends AnimeHttpSource {
  NineAnimeTvSource({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;
  static const String _base = 'https://9animetv.to';

  @override
  String get id => '9animetv';
  @override
  String get pkg => 'eu.kanade.tachiyomi.animeextension.en.nineanimetv';
  @override
  String get name => '9AnimeTV';
  @override
  String get baseUrl => _base;
  @override
  bool get supportsDub => true;
  @override
  bool get defaultEnabled => false;
  @override
  int get priority => 84;

  Map<String, String> _headers({bool ajax = false}) => {
        'User-Agent': _kExtraUa,
        'Referer': '$_base/',
        if (ajax) 'X-Requested-With': 'XMLHttpRequest',
      };

  @override
  Future<AnimesPage> getPopularAnime(int page) async {
    try {
      final res = await _client
          .get(Uri.parse('$_base/filter?sort=most_watched&page=$page'), headers: _headers())
          .timeout(const Duration(seconds: 7));
      if (res.statusCode != 200) return AnimesPage.empty;
      final items = parseZoroStyleCards(res.body, base: _base, sourceId: id, sourceName: name);
      return AnimesPage(items, items.length >= 16);
    } catch (_) {
      return AnimesPage.empty;
    }
  }

  @override
  Future<AnimesPage> getLatestUpdates(int page) async {
    try {
      final res = await _client
          .get(Uri.parse('$_base/recently-updated?page=$page'), headers: _headers())
          .timeout(const Duration(seconds: 7));
      if (res.statusCode != 200) return AnimesPage.empty;
      final items = parseZoroStyleCards(res.body, base: _base, sourceId: id, sourceName: name);
      return AnimesPage(items, items.length >= 16);
    } catch (_) {
      return AnimesPage.empty;
    }
  }

  @override
  Future<AnimesPage> getSearchAnime(int page, String query) async {
    try {
      final q = Uri.encodeQueryComponent(query);
      final res = await _client
          .get(Uri.parse('$_base/search?keyword=$q&page=$page'), headers: _headers())
          .timeout(const Duration(seconds: 7));
      if (res.statusCode != 200) return AnimesPage.empty;
      final items = parseZoroStyleCards(res.body, base: _base, sourceId: id, sourceName: name);
      return AnimesPage(items, items.length >= 16);
    } catch (_) {
      return AnimesPage.empty;
    }
  }

  @override
  Future<SAnime> getAnimeDetails(SAnime anime) async => anime;

  @override
  Future<List<SEpisode>> getEpisodeList(SAnime anime) async {
    final numericId = RegExp(r'-(\d+)(?:[/?]|$)').firstMatch(anime.url)?.group(1);
    if (numericId == null) return const [];
    try {
      final res = await _client
          .get(Uri.parse('$_base/ajax/episode/list/$numericId'), headers: _headers(ajax: true))
          .timeout(const Duration(seconds: 7));
      if (res.statusCode != 200) return const [];
      final decoded = jsonDecode(res.body);
      final html = decoded is Map ? '${decoded['html'] ?? ''}' : '';
      return html.isEmpty ? const [] : parseZoroStyleEpisodes(html, defaultHasDub: true);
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
    final epId = episode.url.split('|').first.trim();
    if (epId.isEmpty) return const [];
    try {
      final srvRes = await _client
          .get(Uri.parse('$_base/ajax/episode/servers?episodeId=$epId'),
              headers: _headers(ajax: true))
          .timeout(const Duration(seconds: 7));
      if (srvRes.statusCode != 200) return const [];
      final html = ((jsonDecode(srvRes.body) as Map)['html'] ?? '').toString();
      if (html.isEmpty) return const [];

      final servers = <({String id, String name})>[];
      for (final m in RegExp(
        r'<div\b([^>]*class="[^"]*\bserver-item\b[^"]*"[^>]*)>([\s\S]*?)</div>',
        caseSensitive: false,
      ).allMatches(html)) {
        final attrs = m.group(1) ?? '';
        final type = extractAttr(attrs, 'data-type').toLowerCase();
        if (normAudio == 'dub' && type != 'dub') continue;
        if (normAudio == 'sub' && type != 'sub' && type != 'raw') continue;
        final sid = extractAttr(attrs, 'data-id').trim();
        final label = stripTags(m.group(2) ?? '').trim();
        if (sid.isNotEmpty) servers.add((id: sid, name: label.isNotEmpty ? label : '9Anime'));
      }
      if (servers.isEmpty) return const [];

      final out = <AnimeVideo>[];
      final results = await Future.wait(servers.take(4).map((s) async {
        try {
          final r = await _client
              .get(Uri.parse('$_base/ajax/episode/sources?id=${s.id}'),
                  headers: _headers(ajax: true))
              .timeout(const Duration(seconds: 6));
          if (r.statusCode != 200) return null;
          final link = '${(jsonDecode(r.body) as Map)['link'] ?? ''}'.trim();
          return link.startsWith('http') ? (name: s.name, link: link) : null;
        } catch (_) {
          return null;
        }
      }));
      for (final e in results) {
        if (e == null) continue;
        out.add(AnimeVideo(
          url: e.link,
          quality: '${e.name} ${normAudio.toUpperCase()}',
          headers: {'Referer': '${Uri.tryParse(e.link)?.origin ?? _base}/'},
          audio: normAudio,
          type: e.link.toLowerCase().contains('.m3u8') ? 'hls' : 'embed',
        ));
      }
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
  }) =>
      _defaultResolveEpisodes(
        this,
        anime: anime,
        titles: titles,
        expectedEpisodes: expectedEpisodes,
      );
}

// ===========================================================================
// 7. AnimeOnsen (api.animeonsen.xyz — Sub, JSON API)
// ===========================================================================

class AnimeOnsenSource extends AnimeHttpSource {
  AnimeOnsenSource({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;
  static const String _base = 'https://www.animeonsen.xyz';
  static const String _api = 'https://api.animeonsen.xyz/v4';
  String? _token;
  DateTime? _tokenExpiry;

  @override
  String get id => 'animeonsen';
  @override
  String get pkg => 'eu.kanade.tachiyomi.animeextension.en.animeonsen';
  @override
  String get name => 'AnimeOnsen';
  @override
  String get baseUrl => _base;
  @override
  bool get supportsDub => false;
  @override
  bool get defaultEnabled => false;
  @override
  int get priority => 78;

  Future<String?> _ensureToken() async {
    if (_token != null &&
        _tokenExpiry != null &&
        _tokenExpiry!.isAfter(DateTime.now())) {
      return _token;
    }
    try {
      final res = await _client
          .get(Uri.parse('$_api/access/guest'), headers: {
            'User-Agent': _kExtraUa,
            'Referer': '$_base/',
          })
          .timeout(const Duration(seconds: 6));
      if (res.statusCode == 200) {
        final j = jsonDecode(res.body);
        final tok = j is Map ? '${j['token'] ?? ''}'.trim() : '';
        if (tok.isNotEmpty) {
          _token = tok;
          _tokenExpiry = DateTime.now().add(const Duration(minutes: 25));
          return tok;
        }
      }
    } catch (e) { debugPrint('ignored error: $e'); }
    return null;
  }

  Future<Map<String, String>> _headers() async {
    final tok = await _ensureToken();
    return {
      'User-Agent': _kExtraUa,
      'Referer': '$_base/',
      if (tok != null) 'Authorization': 'Bearer $tok',
      'Accept': 'application/json',
    };
  }

  @override
  Future<AnimesPage> getPopularAnime(int page) async {
    try {
      final skip = (page - 1) * 20;
      final res = await _client
          .get(Uri.parse('$_api/content/index?start=$skip&limit=20'),
              headers: await _headers())
          .timeout(const Duration(seconds: 7));
      if (res.statusCode != 200) return AnimesPage.empty;
      final j = jsonDecode(res.body);
      final list = j is Map ? (j['content'] as List? ?? const []) : const [];
      final out = <SAnime>[];
      for (final raw in list.whereType<Map>()) {
        final cid = '${raw['content_id'] ?? ''}'.trim();
        final title = '${raw['content_title_en'] ?? raw['content_title'] ?? ''}'.trim();
        if (cid.isEmpty || title.isEmpty) continue;
        out.add(SAnime(
          url: cid,
          title: title,
          thumbnailUrl: 'https://api.animeonsen.xyz/v4/image/210x300/$cid',
          sourceId: id,
          sourceName: name,
        ));
      }
      return AnimesPage(out, out.length >= 20);
    } catch (_) {
      return AnimesPage.empty;
    }
  }

  @override
  Future<AnimesPage> getLatestUpdates(int page) => getPopularAnime(page);

  @override
  Future<AnimesPage> getSearchAnime(int page, String query) async {
    try {
      final q = Uri.encodeQueryComponent(query);
      final res = await _client
          .get(Uri.parse('$_api/search/$q'), headers: await _headers())
          .timeout(const Duration(seconds: 7));
      if (res.statusCode != 200) return AnimesPage.empty;
      final j = jsonDecode(res.body);
      final list = j is Map ? (j['result'] as List? ?? const []) : const [];
      final out = <SAnime>[];
      for (final raw in list.whereType<Map>()) {
        final cid = '${raw['content_id'] ?? ''}'.trim();
        final title = '${raw['content_title_en'] ?? raw['content_title'] ?? ''}'.trim();
        if (cid.isEmpty || title.isEmpty) continue;
        out.add(SAnime(
          url: cid,
          title: title,
          thumbnailUrl: 'https://api.animeonsen.xyz/v4/image/210x300/$cid',
          sourceId: id,
          sourceName: name,
        ));
      }
      return AnimesPage(out, false);
    } catch (_) {
      return AnimesPage.empty;
    }
  }

  @override
  Future<SAnime> getAnimeDetails(SAnime anime) async => anime;

  @override
  Future<List<SEpisode>> getEpisodeList(SAnime anime) async {
    try {
      final res = await _client
          .get(Uri.parse('$_api/content/${anime.url}/episodes'),
              headers: await _headers())
          .timeout(const Duration(seconds: 7));
      if (res.statusCode != 200) return const [];
      final j = jsonDecode(res.body);
      if (j is! Map) return const [];
      final out = <SEpisode>[];
      j.forEach((k, v) {
        final numVal = double.tryParse('$k');
        if (numVal == null) return;
        final title = v is Map ? '${v['episodeTitle_en'] ?? ''}'.trim() : '';
        out.add(SEpisode(
          url: '${anime.url}/$k',
          name: title.isNotEmpty ? title : 'Episode ${numVal.round()}',
          episodeNumber: numVal,
          hasSub: true,
          hasDub: false,
        ));
      });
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
    if (audio == 'dub') return const [];
    final parts = episode.url.split('/');
    if (parts.length < 2) return const [];
    final cid = parts[0];
    final epNum = parts[1];
    try {
      final res = await _client
          .get(Uri.parse('$_api/content/$cid/video/$epNum'),
              headers: await _headers())
          .timeout(const Duration(seconds: 7));
      if (res.statusCode != 200) return const [];
      final j = jsonDecode(res.body);
      final uri = j is Map ? j['uri'] : null;
      final stream = uri is Map ? '${uri['stream'] ?? ''}'.trim() : '';
      if (!stream.startsWith('http')) return const [];
      final subs = <AnimeSubtitle>[];
      final rawSubs = uri is Map ? uri['subtitles'] : null;
      if (rawSubs is Map) {
        rawSubs.forEach((k, v) {
          final sUrl = '$v'.trim();
          if (sUrl.startsWith('http')) {
            subs.add(AnimeSubtitle(
              url: sUrl,
              label: k == 'en-US' ? 'English' : '$k',
              lang: '$k',
              format: 'ass',
              isDefault: k == 'en-US',
            ));
          }
        });
      }
      return [
        AnimeVideo(
          url: stream,
          quality: 'AnimeOnsen HD',
          headers: const {'Referer': '$_base/'},
          audio: 'sub',
          type: stream.toLowerCase().contains('.m3u8') ? 'hls' : 'mp4',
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
  }) =>
      _defaultResolveEpisodes(
        this,
        anime: anime,
        titles: titles,
        expectedEpisodes: expectedEpisodes,
      );
}
