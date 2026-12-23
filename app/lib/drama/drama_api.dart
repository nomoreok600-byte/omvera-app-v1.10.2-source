// Multi-source live API client for Short Dramas / Microdramas:
//  1. ChartDrama (https://chartdrama.com/api) — 64,000+ series, direct HLS .m3u8
//  2. DramaFren v2 / DramaBox Direct (https://v2.dramafren.org) — direct 1080p/720p/540p MP4
//  3. NartoDrama Multi-Site Explorer (https://nartodrama.com) — 59 live platforms
//     (ShortMax, GoodShort, ReelShort, FlickReels, DramaWave, NetShort, StardustTV,
//      MicroDrama, FreeReels, KalosTV, Melolo, MoboReels, JoyReels, CubeTV, etc.)
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'dart:convert';
import 'dart:math';

import 'package:http/http.dart' as http;

import 'drama_models.dart';

class DramaApi {
  DramaApi._();
  static final DramaApi instance = DramaApi._();

  static const String _ua =
      'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36';

  static const String _cdBase = 'https://chartdrama.com/api';
  static const Map<String, String> _cdHeaders = {
    'User-Agent': _ua,
    'Referer': 'https://chartdrama.com/',
    'Origin': 'https://chartdrama.com',
    'Accept': 'application/json',
  };

  static const String _dfBase = 'https://v2.dramafren.org';
  static const Map<String, String> _dfHeaders = {
    'User-Agent': _ua,
    'Referer': 'https://v2.dramafren.org/',
    'Accept': 'text/html,application/json',
  };

  static const String _ndBase = 'https://nartodrama.com';
  static final String _ndCookie = _makeNdCookie();

  static String _makeNdCookie() {
    final rng = Random();
    const chars = 'abcdefghijklmnopqrstuvwxyz0123456789';
    final buf = StringBuffer('nd_ck=m');
    for (var i = 0; i < 12; i++) {
      buf.write(chars[rng.nextInt(chars.length)]);
    }
    return buf.toString();
  }

  static String get nartoCookieHeader => _ndCookie;

  static Map<String, String> get _ndHeaders => {
        'User-Agent': _ua,
        'Cookie': _ndCookie,
        'X-Requested-With': 'XMLHttpRequest',
        'Referer': 'https://nartodrama.com/?lang=en-US',
        'Accept': 'application/json',
      };

  final Map<String, ({DateTime at, DramaItem item})> _detailCache = {};
  final Map<String, ({DateTime at, List<DramaEpisode> eps})> _epCache = {};
  final Map<String, ({DateTime at, List<DramaSection> sections})> _ndCache = {};
  List<DramaProvider>? _providersCache;
  DateTime? _providersCacheAt;
  DramaHomeData? _homeCache;
  DateTime? _homeCacheAt;

  // ---------------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------------

  static String _decodeEntities(String input) {
    if (!input.contains('&')) return input;
    return input
        .replaceAll('&#038;', '&')
        .replaceAll('&amp;', '&')
        .replaceAll('&#039;', "'")
        .replaceAll('&#x27;', "'")
        .replaceAll('&apos;', "'")
        .replaceAll('&quot;', '"')
        .replaceAll('&rsquo;', '\u2019')
        .replaceAll('&lsquo;', '\u2018')
        .replaceAll('&rdquo;', '\u201D')
        .replaceAll('&ldquo;', '\u201C')
        .replaceAll('&ndash;', '\u2013')
        .replaceAll('&mdash;', '\u2014')
        .replaceAll('&hellip;', '\u2026')
        .replaceAll('&nbsp;', ' ')
        .replaceAllMapped(RegExp(r'&#(\d+);'), (m) {
      final code = int.tryParse(m.group(1) ?? '');
      return code != null ? String.fromCharCode(code) : (m.group(0) ?? '');
    });
  }

  static String _stripTags(String html) =>
      _decodeEntities(html.replaceAll(RegExp(r'<[^>]+>'), ' '))
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();

  static String _cleanSearchTitle(String title) {
    return title
        .replaceAll(RegExp(r'^\s*\([^)]*\)\s*'), '')
        .replaceAll(RegExp(r'\s*\[[^\]]*\]\s*'), ' ')
        .replaceAll(
            RegExp(r'\s*\((?:Dub|Dubbed|Sub|Eng|Full|New)[^)]*\)',
                caseSensitive: false),
            '')
        .replaceAll(RegExp(r'[\u2010-\u2015]'), '-')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  static String _normTitle(String s) => _cleanSearchTitle(s)
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
      .trim();

  static int _titleScore(String target, String candidate) {
    final a = _normTitle(target);
    final b = _normTitle(candidate);
    if (a.isEmpty || b.isEmpty) return 0;
    if (a == b) return 100;
    if (b.contains(a) || a.contains(b)) return 82;
    final wa = a.split(' ').where((w) => w.length > 2).toSet();
    final wb = b.split(' ').where((w) => w.length > 2).toSet();
    if (wa.isEmpty || wb.isEmpty) return 0;
    final hit = wa.intersection(wb).length;
    final ratio = hit / max(wa.length, wb.length);
    return (ratio * 75).round();
  }

  Future<Map<String, dynamic>?> _getCdJson(
    String path, {
    Map<String, String>? query,
    Duration timeout = const Duration(seconds: 12),
  }) async {
    final uri = Uri.parse('$_cdBase$path').replace(
      queryParameters: query != null && query.isNotEmpty ? query : null,
    );
    try {
      final res = await http.get(uri, headers: _cdHeaders).timeout(timeout);
      if (res.statusCode < 200 || res.statusCode >= 300) return null;
      final decoded = jsonDecode(utf8.decode(res.bodyBytes));
      if (decoded is Map<String, dynamic>) return decoded;
      if (decoded is Map) return decoded.cast<String, dynamic>();
    } catch (e) {
      debugPrint('ignored error: $e');
    }
    return null;
  }

  List<DramaItem> _parseCdList(dynamic raw) {
    if (raw is! List) return const [];
    final out = <DramaItem>[];
    for (final entry in raw) {
      if (entry is Map) {
        final item = DramaItem.fromJson(entry.cast<String, dynamic>());
        if (item.slug.isNotEmpty &&
            item.title.isNotEmpty &&
            !item.isAdult &&
            !out.any((e) => e.slug == item.slug)) {
          out.add(item);
        }
      }
    }
    return out;
  }

  // ---------------------------------------------------------------------------
  // ChartDrama (64,000+ series, direct HLS .m3u8)
  // ---------------------------------------------------------------------------

  Future<List<DramaItem>> fetchTrending() async {
    final json = await _getCdJson('/trending');
    return _parseCdList(json?['items']);
  }

  Future<({List<DramaItem> items, int total, bool hasMore})> fetchSeries({
    int page = 1,
    int limit = 24,
    String sort = 'hot',
    String q = '',
    String tag = '',
  }) async {
    final query = <String, String>{
      'page': '$page',
      'limit': '$limit',
      if (sort.trim().isNotEmpty) 'sort': sort.trim(),
      if (q.trim().isNotEmpty) 'q': q.trim(),
      if (tag.trim().isNotEmpty) 'tag': tag.trim(),
    };
    final json = await _getCdJson('/series', query: query);
    if (json == null) {
      return (items: const <DramaItem>[], total: 0, hasMore: false);
    }
    final items = _parseCdList(json['items']);
    final total = (json['total'] as num?)?.toInt() ?? items.length;
    final hasMore = items.isNotEmpty && (page * limit) < total;
    return (items: items, total: total, hasMore: hasMore);
  }

  Future<List<DramaItem>> fetchRandom({int limit = 16}) async {
    final json = await _getCdJson('/random', query: {'limit': '$limit'});
    return _parseCdList(json?['items']);
  }

  Future<List<String>> fetchTags({int limit = 30}) async {
    final json = await _getCdJson('/tags', query: {'limit': '$limit'});
    final raw = json?['items'];
    if (raw is! List) return const [];
    final seenTags = <String>{};
    return raw
        .map((e) => '$e'.trim())
        .where((s) =>
            s.isNotEmpty &&
            !s.toLowerCase().contains('adult') &&
            !s.contains('18+') &&
            seenTags.add(s.toLowerCase()))
        .toList(growable: false);
  }

  Future<DramaItem> fetchDetail(DramaItem base, {bool force = false}) async {
    if (base.isDramaBoxSource && base.sourceBookId.isNotEmpty) {
      return fetchDramaboxDetail(base.sourceBookId, base: base, force: force);
    }
    if (base.isNartoSource && base.dramaId.isEmpty) {
      return base;
    }
    final slug = base.slug.trim();
    if (slug.isEmpty) return base;
    if (!force) {
      final cached = _detailCache[slug];
      if (cached != null &&
          DateTime.now().difference(cached.at).inMinutes < 10) {
        return cached.item;
      }
    }
    final encoded = Uri.encodeComponent(slug);
    final json = await _getCdJson('/watch/$encoded');
    if (json == null) return base;
    final parsed = DramaItem.fromJson(json);
    final merged = base.copyWith(
      dramaId: parsed.dramaId.isNotEmpty ? parsed.dramaId : base.dramaId,
      slug: parsed.slug.isNotEmpty ? parsed.slug : base.slug,
      title: parsed.title.isNotEmpty ? parsed.title : base.title,
      cover: parsed.cover.isNotEmpty ? parsed.cover : base.cover,
      synopsis: parsed.synopsis.isNotEmpty ? parsed.synopsis : base.synopsis,
      tags: parsed.tags.isNotEmpty ? parsed.tags : base.tags,
      likeCount: parsed.likeCount > 0 ? parsed.likeCount : base.likeCount,
      source: parsed.source > 0 ? parsed.source : base.source,
      sourceBookId: parsed.sourceBookId.isNotEmpty
          ? parsed.sourceBookId
          : base.sourceBookId,
      updatedAt:
          parsed.updatedAt.isNotEmpty ? parsed.updatedAt : base.updatedAt,
      embedUrl: parsed.embedUrl.isNotEmpty ? parsed.embedUrl : base.embedUrl,
    );
    _detailCache[slug] = (at: DateTime.now(), item: merged);
    if (_detailCache.length > 200) {
      _detailCache.remove(_detailCache.keys.first);
    }
    return merged;
  }

  Future<List<DramaEpisode>> fetchEpisodes(
    String dramaId, {
    bool force = false,
  }) async {
    final id = dramaId.trim();
    if (id.isEmpty) return const [];
    if (!force) {
      final cached = _epCache[id];
      if (cached != null &&
          DateTime.now().difference(cached.at).inMinutes < 5) {
        return cached.eps;
      }
    }
    final json = await _getCdJson(
      '/drama/${Uri.encodeComponent(id)}/episodes',
      timeout: const Duration(seconds: 15),
    );
    final raw = json?['items'];
    if (raw is! List) return const [];
    final eps = <DramaEpisode>[];
    for (final entry in raw) {
      if (entry is Map) {
        final ep = DramaEpisode.fromJson(entry.cast<String, dynamic>());
        if (ep.url.isNotEmpty) eps.add(ep);
      }
    }
    eps.sort((a, b) => a.ep.compareTo(b.ep));
    if (eps.isNotEmpty) {
      _epCache[id] = (at: DateTime.now(), eps: eps);
      if (_epCache.length > 100) {
        _epCache.remove(_epCache.keys.first);
      }
    }
    return eps;
  }

  /// Refreshes a single episode's signed playback URL if it expired.
  Future<String?> refreshEpisodeUrl(String dramaId, int ep) async {
    final id = dramaId.trim();
    if (id.isEmpty || ep <= 0) return null;
    final json = await _getCdJson(
      '/drama/${Uri.encodeComponent(id)}/refresh-episode',
      query: {'ep': '$ep'},
      timeout: const Duration(seconds: 20),
    );
    if (json == null) return null;
    final candidate = '${json['url'] ?? json['embedUrl'] ?? ''}'.trim();
    return candidate.startsWith('http') ? candidate : null;
  }

  // ---------------------------------------------------------------------------
  // DramaFren v2 / DramaBox Direct (1080p / 720p / 540p H264 MP4)
  // ---------------------------------------------------------------------------

  Future<({List<DramaItem> items, bool hasMore})> fetchDramaboxCatalog({
    int page = 1,
    String q = '',
  }) async {
    final query = <String, String>{
      'msdb_catalog': '1',
      'msdb_lang': 'en',
      'msdb_page': '$page',
      if (q.trim().isNotEmpty) 's': q.trim(),
    };
    final uri = Uri.parse('$_dfBase/').replace(queryParameters: query);
    try {
      final res = await http
          .get(uri, headers: _dfHeaders)
          .timeout(const Duration(seconds: 14));
      if (res.statusCode < 200 || res.statusCode >= 300) {
        return (items: const <DramaItem>[], hasMore: false);
      }
      final html = utf8.decode(res.bodyBytes, allowMalformed: true);
      final items = _parseDramaboxCards(html);
      final hasMore = html.contains('msdb_page=${page + 1}');
      return (items: items, hasMore: hasMore);
    } catch (_) {
      return (items: const <DramaItem>[], hasMore: false);
    }
  }

  List<DramaItem> _parseDramaboxCards(String html) {
    final out = <DramaItem>[];
    final seen = <String>{};
    final cardRe = RegExp(
      r'<article\s+class="msdb-card"[^>]*>(.*?)</article>',
      dotAll: true,
    );
    final bookRe = RegExp(r'msdb_book=(\d+)');
    final imgRe = RegExp(r'<img[^>]+src="([^"]+)"');
    final badgeRe =
        RegExp(r'<span\s+class="msdb-badge"[^>]*>(.*?)</span>', dotAll: true);
    final titleRe = RegExp(r'<h2[^>]*>(.*?)</h2>', dotAll: true);
    final tagsRe = RegExp(r'<p[^>]*>(.*?)</p>', dotAll: true);

    for (final m in cardRe.allMatches(html)) {
      final block = m.group(1) ?? '';
      final bookId = bookRe.firstMatch(block)?.group(1) ?? '';
      if (bookId.isEmpty || !seen.add(bookId)) continue;
      final title = _stripTags(titleRe.firstMatch(block)?.group(1) ?? '');
      if (title.isEmpty) continue;
      final cover =
          _decodeEntities(imgRe.firstMatch(block)?.group(1) ?? '').trim();
      final badge = _stripTags(badgeRe.firstMatch(block)?.group(1) ?? '');
      final rawTags = _stripTags(tagsRe.firstMatch(block)?.group(1) ?? '');
      final tags = rawTags
          .split(RegExp(r'[·•,|]'))
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList(growable: false);
      final item = DramaItem(
        slug: 'dramabox:$bookId',
        title: title,
        cover: cover,
        tags: tags,
        latestEpisodeLabel: badge,
        source: 5,
        sourceBookId: bookId,
        providerKey: 'dramabox',
        providerLabel: 'DramaBox',
        webWatchUrl: '$_dfBase/?msdb_book=$bookId&msdb_lang=en',
      );
      if (!item.isAdult) out.add(item);
    }
    return out;
  }

  Future<DramaItem> fetchDramaboxDetail(
    String bookId, {
    DramaItem? base,
    bool force = false,
  }) async {
    final key = 'dramabox:$bookId';
    if (!force) {
      final cached = _detailCache[key];
      if (cached != null &&
          DateTime.now().difference(cached.at).inMinutes < 10) {
        return cached.item;
      }
    }
    final fallback = base ??
        DramaItem(
          slug: key,
          title: 'DramaBox Series',
          source: 5,
          sourceBookId: bookId,
          providerKey: 'dramabox',
          providerLabel: 'DramaBox',
          webWatchUrl: '$_dfBase/?msdb_book=$bookId&msdb_lang=en',
        );
    try {
      final uri = Uri.parse('$_dfBase/?msdb_book=$bookId&msdb_lang=en');
      final res = await http
          .get(uri, headers: _dfHeaders)
          .timeout(const Duration(seconds: 12));
      if (res.statusCode < 200 || res.statusCode >= 300) return fallback;
      final html = utf8.decode(res.bodyBytes, allowMalformed: true);
      final titleMatch = RegExp(
        r'<div\s+class="msdb-detail".*?<h1[^>]*>(.*?)</h1>',
        dotAll: true,
      ).firstMatch(html);
      final posterMatch = RegExp(
        r'<div\s+class="msdb-detail-poster">\s*<img[^>]+src="([^"]+)"',
        dotAll: true,
      ).firstMatch(html);
      final eyebrowMatch = RegExp(
        r'<p\s+class="msdb-eyebrow"[^>]*>(.*?)</p>',
        dotAll: true,
      ).firstMatch(html);
      final synMatch = RegExp(
        r'<div\s+class="msdb-synopsis"[^>]*>(.*?)</div>',
        dotAll: true,
      ).firstMatch(html);
      final tagsBlock = RegExp(
            r'<div\s+class="msdb-tags"[^>]*>(.*?)</div>',
            dotAll: true,
          ).firstMatch(html)?.group(1) ??
          '';
      final tags = RegExp(r'<span[^>]*>(.*?)</span>', dotAll: true)
          .allMatches(tagsBlock)
          .map((m) => _stripTags(m.group(1) ?? ''))
          .where((s) => s.isNotEmpty)
          .toList(growable: false);
      final title = _stripTags(titleMatch?.group(1) ?? '');
      final cover = _decodeEntities(posterMatch?.group(1) ?? '').trim();
      final eyebrow = _stripTags(eyebrowMatch?.group(1) ?? '');
      final synopsis = _stripTags(synMatch?.group(1) ?? '');
      final merged = fallback.copyWith(
        title: title.isNotEmpty ? title : fallback.title,
        cover: cover.isNotEmpty ? cover : fallback.cover,
        synopsis: synopsis.isNotEmpty ? synopsis : fallback.synopsis,
        tags: tags.isNotEmpty ? tags : fallback.tags,
        latestEpisodeLabel: eyebrow.isNotEmpty
            ? eyebrow.replaceAll(
                RegExp(r'^DRAMABOX\s*·?\s*', caseSensitive: false), '')
            : fallback.latestEpisodeLabel,
        source: 5,
        sourceBookId: bookId,
        providerKey: 'dramabox',
        providerLabel: 'DramaBox',
        webWatchUrl: '$_dfBase/?msdb_book=$bookId&msdb_lang=en',
      );
      _detailCache[key] = (at: DateTime.now(), item: merged);
      return merged;
    } catch (_) {
      return fallback;
    }
  }

  Future<List<DramaEpisode>> fetchDramaboxEpisodes(
    String bookId, {
    bool force = false,
  }) async {
    final id = bookId.trim();
    if (id.isEmpty || !RegExp(r'^\d+$').hasMatch(id)) return const [];
    final cacheKey = 'db:$id';
    if (!force) {
      final cached = _epCache[cacheKey];
      if (cached != null &&
          DateTime.now().difference(cached.at).inMinutes < 15) {
        return cached.eps;
      }
    }
    try {
      final res = await http.post(
        Uri.parse('$_dfBase/wp-admin/admin-ajax.php'),
        headers: {
          'User-Agent': _ua,
          'Referer': '$_dfBase/?msdb_book=$id&msdb_lang=en',
          'Origin': _dfBase,
          'Content-Type': 'application/x-www-form-urlencoded',
        },
        body: {
          'action': 'msdb_playlist',
          'book': id,
          'lang': 'en',
        },
      ).timeout(const Duration(seconds: 15));
      if (res.statusCode < 200 || res.statusCode >= 300) return const [];
      final decoded = jsonDecode(utf8.decode(res.bodyBytes));
      if (decoded is! Map || decoded['success'] != true) return const [];
      final data = decoded['data'];
      if (data is! Map) return const [];
      final rawEps = data['episodes'];
      if (rawEps is! List) return const [];
      final out = <DramaEpisode>[];
      for (var i = 0; i < rawEps.length; i++) {
        final e = rawEps[i];
        if (e is! Map) continue;
        final sources = e['sources'];
        if (sources is! Map) continue;
        // Prefer 1080p -> 720p -> auto -> 540p direct MP4.
        String url = '';
        for (final q in const ['1080', '720', 'auto', '540']) {
          final cand = '${sources[q] ?? ''}'.trim();
          if (cand.startsWith('https://')) {
            url = cand;
            break;
          }
        }
        if (url.isEmpty) continue;
        final name = '${e['name'] ?? ''}'.trim();
        final epNum =
            int.tryParse(RegExp(r'(\d+)').firstMatch(name)?.group(1) ?? '') ??
                (i + 1);
        out.add(DramaEpisode(ep: epNum, url: url));
      }
      if (out.isNotEmpty) {
        _epCache[cacheKey] = (at: DateTime.now(), eps: out);
        if (_epCache.length > 100) {
          _epCache.remove(_epCache.keys.first);
        }
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  // ---------------------------------------------------------------------------
  // NartoDrama Multi-Site Explorer (59 live short drama platforms)
  // ---------------------------------------------------------------------------

  Future<List<DramaProvider>> fetchAllProviders({bool force = false}) async {
    if (!force &&
        _providersCache != null &&
        _providersCacheAt != null &&
        DateTime.now().difference(_providersCacheAt!).inHours < 1) {
      return _providersCache!;
    }
    final res = await fetchProviderSections('shortmax');
    if (_providersCache != null && _providersCache!.isNotEmpty) {
      return _providersCache!;
    }
    if (res.isEmpty) return kFeaturedDramaProviders;
    return _providersCache ?? kFeaturedDramaProviders;
  }

  Future<List<DramaSection>> fetchProviderSections(
    String providerKey, {
    bool force = false,
  }) async {
    final key = providerKey.trim().toLowerCase();
    if (key.isEmpty || key == 'all') return const [];
    if (!force) {
      final cached = _ndCache[key];
      if (cached != null &&
          DateTime.now().difference(cached.at).inMinutes < 10) {
        return cached.sections;
      }
    }
    final uri = Uri.parse('$_ndBase/home/providers/sections').replace(
      queryParameters: {
        'lang': 'en-US',
        'provider': key,
      },
    );
    try {
      final res = await http
          .get(uri, headers: _ndHeaders)
          .timeout(const Duration(seconds: 15));
      if (res.statusCode < 200 || res.statusCode >= 300) return const [];
      final decoded = jsonDecode(utf8.decode(res.bodyBytes));
      if (decoded is! Map || decoded['ok'] != true) return const [];

      // Cache full live provider directory (59+ platforms).
      final rawProviders = decoded['providers'];
      if (rawProviders is List && rawProviders.isNotEmpty) {
        final list = <DramaProvider>[
          const DramaProvider(key: 'all', label: 'All Sites', kind: 'all'),
        ];
        final seenKeys = <String>{'all'};
        for (final p in rawProviders) {
          if (p is! Map) continue;
          final pk = '${p['key'] ?? ''}'.trim().toLowerCase();
          final pl = '${p['label'] ?? pk}'.trim();
          if (pk.isEmpty || !seenKeys.add(pk)) continue;
          list.add(DramaProvider(
            key: pk,
            label: pl,
            kind: pk == 'dramabox' ? 'dramabox' : 'narto',
          ));
        }
        _providersCache = list;
        _providersCacheAt = DateTime.now();
      }

      // Build human label for this provider.
      String label = key;
      for (final p in (_providersCache ?? kFeaturedDramaProviders)) {
        if (p.key == key) {
          label = p.label;
          break;
        }
      }

      final rawSections = decoded['sections'];
      if (rawSections is! List) return const [];
      final sections = <DramaSection>[];
      for (final s in rawSections) {
        if (s is! Map) continue;
        final secTitle = '${s['tab_label'] ?? ''}'.trim();
        final rawItems = s['items'];
        if (rawItems is! List || rawItems.isEmpty) continue;
        final items = <DramaItem>[];
        for (final entry in rawItems) {
          if (entry is! Map) continue;
          final bookId = '${entry['book_id'] ?? ''}'.trim();
          final title = _decodeEntities('${entry['title'] ?? ''}'.trim());
          if (title.isEmpty) continue;
          final cover = '${entry['poster_url'] ?? ''}'.trim();
          final synopsis =
              _decodeEntities('${entry['description'] ?? ''}'.trim());
          final watchUrl = '${entry['watch_url'] ?? ''}'.trim();
          final rawTags = entry['tag_names'];
          final tags = <String>[];
          if (rawTags is List) {
            for (final t in rawTags) {
              final ts = '$t'.trim();
              if (ts.isNotEmpty) tags.add(ts);
            }
          }
          final cat = '${entry['category_name'] ?? ''}'.trim();
          if (tags.isEmpty && cat.isNotEmpty) tags.add(cat);
          final candidate = DramaItem(
            slug: '$key:${bookId.isNotEmpty ? bookId : _normTitle(title)}',
            title: title,
            cover: cover,
            synopsis: synopsis,
            tags: tags,
            source: key == 'dramabox' ? 5 : 0,
            sourceBookId: bookId,
            providerKey: key,
            providerLabel: label,
            webWatchUrl: watchUrl.startsWith('http') ? watchUrl : '',
          );
          if (!candidate.isAdult &&
              !items.any((e) => e.slug == candidate.slug)) {
            items.add(candidate);
          }
        }
        if (items.isNotEmpty) {
          sections.add(DramaSection(
            title: secTitle.isNotEmpty ? secTitle : label,
            items: items,
          ));
        }
      }
      if (sections.isNotEmpty) {
        _ndCache[key] = (at: DateTime.now(), sections: sections);
      }
      return sections;
    } catch (_) {
      return const [];
    }
  }

  // ---------------------------------------------------------------------------
  // Smart Cross-Provider Resolver (always prefers direct 1080p MP4 / HLS .m3u8)
  // ---------------------------------------------------------------------------

  Future<({DramaItem item, List<DramaEpisode> episodes})> resolvePlayable(
    DramaItem base, {
    bool force = false,
  }) async {
    DramaItem current = base;

    // 1. Direct DramaBox book ID -> DramaFren v2 1080p/720p/540p MP4.
    if (current.isDramaBoxSource &&
        RegExp(r'^\d+$').hasMatch(current.sourceBookId)) {
      final results = await Future.wait<dynamic>([
        fetchDramaboxDetail(current.sourceBookId, base: current, force: force),
        fetchDramaboxEpisodes(current.sourceBookId, force: force),
      ]);
      current = results[0] as DramaItem;
      final dbEps = results[1] as List<DramaEpisode>;
      if (dbEps.isNotEmpty) {
        return (item: current, episodes: dbEps);
      }
    }

    // 2. Direct ChartDrama dramaId -> HLS .m3u8 episodes.
    if (current.dramaId.isNotEmpty && !current.isNartoSource) {
      current = await fetchDetail(current, force: force);
      final cdEps = await fetchEpisodes(current.dramaId, force: force);
      if (cdEps.isNotEmpty) {
        return (item: current, episodes: cdEps);
      }
      if (current.embedUrl.isNotEmpty) {
        return (
          item: current,
          episodes: [DramaEpisode(ep: 1, url: current.embedUrl)],
        );
      }
    }

    // 3. Cross-match ANY platform (ShortMax, GoodShort, FlickReels, DramaWave,
    //    ReelShort, NetShort, StardustTV, MicroDrama, etc.) on ChartDrama HLS
    //    and DramaFren v2 DramaBox 1080p MP4.
    final cleanTitle = _cleanSearchTitle(current.title);
    if (cleanTitle.isNotEmpty) {
      final cdSearch =
          await fetchSeries(page: 1, limit: 6, sort: 'hot', q: cleanTitle);
      DramaItem? bestCd;
      var bestScore = 0;
      for (final cand in cdSearch.items) {
        final sc = _titleScore(cleanTitle, cand.title);
        if (sc > bestScore) {
          bestScore = sc;
          bestCd = cand;
        }
      }
      if (bestCd != null && bestScore >= 72) {
        final detail = await fetchDetail(bestCd, force: force);
        if (detail.dramaId.isNotEmpty) {
          final eps = await fetchEpisodes(detail.dramaId, force: force);
          if (eps.isNotEmpty) {
            return (
              item: current.copyWith(
                dramaId: detail.dramaId,
                synopsis: current.synopsis.isNotEmpty
                    ? current.synopsis
                    : detail.synopsis,
                tags: current.tags.isNotEmpty ? current.tags : detail.tags,
                latestEpisodeLabel: detail.latestEpisodeLabel.isNotEmpty
                    ? detail.latestEpisodeLabel
                    : current.latestEpisodeLabel,
                likeCount:
                    detail.likeCount > 0 ? detail.likeCount : current.likeCount,
                embedUrl: detail.embedUrl,
              ),
              episodes: eps,
            );
          }
        }
      }

      // Secondary fallback: try DramaFren v2 search by title.
      final dfRes = await fetchDramaboxCatalog(page: 1, q: cleanTitle);
      DramaItem? bestDf;
      var bestDfScore = 0;
      for (final cand in dfRes.items) {
        final sc = _titleScore(cleanTitle, cand.title);
        if (sc > bestDfScore) {
          bestDfScore = sc;
          bestDf = cand;
        }
      }
      if (bestDf != null && bestDfScore >= 76) {
        final dbEps =
            await fetchDramaboxEpisodes(bestDf.sourceBookId, force: force);
        if (dbEps.isNotEmpty) {
          return (
            item: current.copyWith(
              sourceBookId: bestDf.sourceBookId,
              latestEpisodeLabel: current.latestEpisodeLabel.isNotEmpty
                  ? current.latestEpisodeLabel
                  : bestDf.latestEpisodeLabel,
            ),
            episodes: dbEps,
          );
        }
      }
    }

    // 4. Last fallback: keep webWatchUrl for clean ad-blocked WebView playback.
    if (current.dramaId.isEmpty &&
        current.slug.isNotEmpty &&
        !current.slug.contains(':')) {
      current = await fetchDetail(current, force: force);
      if (current.dramaId.isNotEmpty) {
        final eps = await fetchEpisodes(current.dramaId, force: force);
        if (eps.isNotEmpty) return (item: current, episodes: eps);
      }
    }
    return (item: current, episodes: const <DramaEpisode>[]);
  }

  /// Fetches unified Home screen data concurrently with a short memory cache.
  Future<DramaHomeData> fetchHome({bool force = false}) async {
    if (!force &&
        _homeCache != null &&
        _homeCacheAt != null &&
        DateTime.now().difference(_homeCacheAt!).inMinutes < 5) {
      return _homeCache!;
    }
    final results = await Future.wait<dynamic>([
      fetchTrending(),
      fetchSeries(page: 1, limit: 20, sort: 'hot'),
      fetchSeries(page: 1, limit: 20, sort: 'latest'),
      fetchRandom(limit: 16),
      fetchTags(limit: 24),
      fetchDramaboxCatalog(page: 1),
    ]);
    final trending = results[0] as List<DramaItem>;
    final hotRes =
        results[1] as ({List<DramaItem> items, int total, bool hasMore});
    final latestRes =
        results[2] as ({List<DramaItem> items, int total, bool hasMore});
    final reels = results[3] as List<DramaItem>;
    final tags = results[4] as List<String>;
    final dbRes = results[5] as ({List<DramaItem> items, bool hasMore});

    final spot = <DramaItem>[];
    final seen = <String>{};
    for (final src in [
      ...trending.take(5),
      ...dbRes.items.take(2),
      ...hotRes.items.take(3),
    ]) {
      if (src.cover.isNotEmpty && seen.add(src.slug)) {
        spot.add(src);
      }
      if (spot.length >= 8) break;
    }

    final data = DramaHomeData(
      spotlight: spot,
      trending: trending,
      hot: hotRes.items,
      latest: latestRes.items,
      reels: reels,
      dramabox: dbRes.items,
      tags: tags.isNotEmpty
          ? tags
          : const [
              'Romance',
              'Billionaire',
              'Revenge',
              'Modern',
              'Alpha',
              'Ancient',
              'Identity Twist',
              'Action',
            ],
    );
    if (!data.isEmpty) {
      _homeCache = data;
      _homeCacheAt = DateTime.now();
    }
    return data;
  }

  /// Searches ChartDrama HLS + DramaBox 1080p MP4 concurrently and merges.
  Future<List<DramaItem>> searchAll(String q) async {
    final trimmed = q.trim();
    if (trimmed.isEmpty) return const [];
    final results = await Future.wait<dynamic>([
      fetchSeries(page: 1, limit: 24, q: trimmed),
      fetchDramaboxCatalog(page: 1, q: trimmed),
    ]);
    final cdItems =
        (results[0] as ({List<DramaItem> items, int total, bool hasMore}))
            .items;
    final dbItems =
        (results[1] as ({List<DramaItem> items, bool hasMore})).items;
    final out = <DramaItem>[];
    final seen = <String>{};
    for (final item in [...dbItems, ...cdItems]) {
      if (item.isAdult) continue;
      final k = '${item.providerKey}|${_normTitle(item.title)}';
      if (seen.add(k) && seen.add('slug:${item.slug}')) out.add(item);
    }
    return out;
  }
}
