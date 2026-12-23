// Aniyomi Extension Repository Catalog & Source Manager (100% On-Device).
// Pre-configured with https://raw.githubusercontent.com/yuzono/anime-repo/repo/index.min.json
// and compatible with any standard Aniyomi index.min.json repository.

import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

const String kDefaultAniyomiRepoUrl =
    'https://raw.githubusercontent.com/yuzono/anime-repo/repo/index.min.json';

/// Built-in pure-Dart Aniyomi source IDs mapped to yuzono/anime-repo packages.
const Set<String> kBuiltInAniyomiSourceIds = {
  'anikoto', // AniKoto
  'allanime', // AllAnime
  'hianime', // HiAnime
  'animepahe', // AnimePahe
  'animekai', // AnimeKai
  '2081771513481539599', // KickAssAnime
  'gogoanime', // Gogoanime
  '9animetv', // 9AnimeTV
  'animesuge', // AnimeSuge
  '954848840440936266', // AniZone
  '2506580508258452219', // AnimeSalt
  'animeonsen', // AnimeOnsen (dormant mirror)
  '8357740258782507555', // AnimeHeaven
};

/// Active, live built-in sources enabled by default (seized/dormant/CF-gated
/// mirrors remain registered and manually toggleable in Extensions).
const Set<String> kDefaultEnabledAniyomiSourceIds = {
  'anikoto', // anikototv.bz (live 200, Sub & Dub, MegaPlay HLS + VTT)
  'animesuge', // animesuge.cz (live 200, Sub & Dub, MegaPlay HLS + VTT)
  '2506580508258452219', // AnimeSalt (animesalt.cx, live 200, Sub/Dub/Hindi)
  '8357740258782507555', // AnimeHeaven (animeheaven.me, live 200, direct MP4)
  '2081771513481539599', // KickAssAnime (kaa.al, live 200, Sub & Dub)
  'gogoanime', // gogoanime.by (live 200, Sub & Dub)
};

const Set<String> kBuiltInAniyomiPackages = {
  'eu.kanade.tachiyomi.animeextension.en.anikoto',
  'eu.kanade.tachiyomi.animeextension.en.allanime',
  'eu.kanade.tachiyomi.animeextension.en.hianime',
  'eu.kanade.tachiyomi.animeextension.en.animepahe',
  'eu.kanade.tachiyomi.animeextension.en.animekai',
  'eu.kanade.tachiyomi.animeextension.en.kickassanime',
  'eu.kanade.tachiyomi.animeextension.en.gogoanime',
  'eu.kanade.tachiyomi.animeextension.en.nineanimetv',
  'eu.kanade.tachiyomi.animeextension.en.animesuge',
  'eu.kanade.tachiyomi.animeextension.all.anizone',
  'eu.kanade.tachiyomi.animeextension.en.animesalt',
  'eu.kanade.tachiyomi.animeextension.en.animeonsen',
  'eu.kanade.tachiyomi.animeextension.en.animeheaven',
};

const Map<String, String> kPkgToBuiltInSourceId = {
  'eu.kanade.tachiyomi.animeextension.en.anikoto': 'anikoto',
  'eu.kanade.tachiyomi.animeextension.en.allanime': 'allanime',
  'eu.kanade.tachiyomi.animeextension.en.hianime': 'hianime',
  'eu.kanade.tachiyomi.animeextension.en.animepahe': 'animepahe',
  'eu.kanade.tachiyomi.animeextension.en.animekai': 'animekai',
  'eu.kanade.tachiyomi.animeextension.en.kickassanime': '2081771513481539599',
  'eu.kanade.tachiyomi.animeextension.en.gogoanime': 'gogoanime',
  'eu.kanade.tachiyomi.animeextension.en.nineanimetv': '9animetv',
  'eu.kanade.tachiyomi.animeextension.en.animesuge': 'animesuge',
  'eu.kanade.tachiyomi.animeextension.all.anizone': '954848840440936266',
  'eu.kanade.tachiyomi.animeextension.en.animesalt': '2506580508258452219',
  'eu.kanade.tachiyomi.animeextension.en.animeonsen': 'animeonsen',
  'eu.kanade.tachiyomi.animeextension.en.animeheaven': '8357740258782507555',
};

class AniyomiSourceMeta {
  final String id;
  final String name;
  final String lang;
  final String baseUrl;

  const AniyomiSourceMeta({
    required this.id,
    required this.name,
    this.lang = 'en',
    this.baseUrl = '',
  });

  bool get hasNativeSupport {
    if (kBuiltInAniyomiSourceIds.contains(id)) return true;
    final lower = name.toLowerCase();
    return lower.contains('kickassanime') ||
        lower.contains('animeheaven') ||
        lower.contains('animesalt') ||
        lower.contains('anizone') ||
        lower.contains('anikoto') ||
        lower.contains('allanime') ||
        lower.contains('hianime') ||
        lower.contains('aniwatch') ||
        lower.contains('animepahe') ||
        lower.contains('gogoanime') ||
        lower.contains('anitaku') ||
        lower.contains('animekai') ||
        lower.contains('9anime') ||
        lower.contains('animeonsen') ||
        lower.contains('animesuge');
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'lang': lang,
        'baseUrl': baseUrl,
      };

  factory AniyomiSourceMeta.fromJson(Map<String, dynamic> j) =>
      AniyomiSourceMeta(
        id: '${j['id'] ?? ''}'.trim(),
        name: '${j['name'] ?? ''}'.trim(),
        lang: '${j['lang'] ?? 'en'}'.trim(),
        baseUrl: '${j['baseUrl'] ?? ''}'.trim(),
      );
}

class AniyomiRepoPackage {
  final String name;
  final String pkg;
  final String apk;
  final String lang;
  final int code;
  final String version;
  final int nsfw;
  final List<AniyomiSourceMeta> sources;
  final String repoUrl;

  const AniyomiRepoPackage({
    required this.name,
    required this.pkg,
    this.apk = '',
    this.lang = 'en',
    this.code = 1,
    this.version = '1.0.0',
    this.nsfw = 0,
    this.sources = const [],
    this.repoUrl = '',
  });

  bool get isNsfw => nsfw == 1;

  String get cleanName {
    var n = name.trim();
    if (n.toLowerCase().startsWith('aniyomi: ')) {
      n = n.substring(9).trim();
    }
    return n;
  }

  String? get builtInSourceId {
    if (kPkgToBuiltInSourceId.containsKey(pkg)) {
      return kPkgToBuiltInSourceId[pkg];
    }
    for (final s in sources) {
      if (kBuiltInAniyomiSourceIds.contains(s.id)) return s.id;
    }
    return null;
  }

  bool get hasNativeSupport =>
      kBuiltInAniyomiPackages.contains(pkg) ||
      sources.any((s) => s.hasNativeSupport);

  String get iconUrl {
    if (repoUrl.isEmpty || pkg.isEmpty) return '';
    final base = repoUrl.replaceFirst(RegExp(r'/index(\.min)?\.json$'), '');
    return '$base/icon/$pkg.png';
  }

  Map<String, dynamic> toJson() => {
        'name': name,
        'pkg': pkg,
        'apk': apk,
        'lang': lang,
        'code': code,
        'version': version,
        'nsfw': nsfw,
        'sources': sources.map((s) => s.toJson()).toList(),
        if (repoUrl.isNotEmpty) 'repoUrl': repoUrl,
      };

  factory AniyomiRepoPackage.fromJson(
    Map<String, dynamic> j, {
    String repoUrl = '',
  }) {
    final rawSources = (j['sources'] as List?) ?? const [];
    final parsedSources = rawSources
        .whereType<Map>()
        .map((m) => AniyomiSourceMeta.fromJson(m.cast<String, dynamic>()))
        .where((s) => s.name.isNotEmpty || s.id.isNotEmpty)
        .toList();
    return AniyomiRepoPackage(
      name: '${j['name'] ?? ''}'.trim(),
      pkg: '${j['pkg'] ?? ''}'.trim(),
      apk: '${j['apk'] ?? ''}'.trim(),
      lang: '${j['lang'] ?? 'en'}'.trim(),
      code: (j['code'] as num?)?.toInt() ??
          int.tryParse('${j['code'] ?? ''}') ??
          1,
      version: '${j['version'] ?? '1.0'}'.trim(),
      nsfw: (j['nsfw'] as num?)?.toInt() ??
          int.tryParse('${j['nsfw'] ?? ''}') ??
          0,
      sources: parsedSources,
      repoUrl: repoUrl.isNotEmpty ? repoUrl : '${j['repoUrl'] ?? ''}'.trim(),
    );
  }
}

class AniyomiRepo {
  final String url;
  final String name;
  final int addedAtMs;

  const AniyomiRepo({
    required this.url,
    required this.name,
    this.addedAtMs = 0,
  });

  bool get isDefault => url == kDefaultAniyomiRepoUrl;

  Map<String, dynamic> toJson() => {
        'url': url,
        'name': name,
        'addedAtMs': addedAtMs,
      };

  factory AniyomiRepo.fromJson(Map<String, dynamic> j) => AniyomiRepo(
        url: '${j['url'] ?? ''}'.trim(),
        name: '${j['name'] ?? 'Anime Repository'}'.trim(),
        addedAtMs: (j['addedAtMs'] as num?)?.toInt() ?? 0,
      );
}

/// Parses an Aniyomi `index.min.json` or `index.json` payload into packages.
List<AniyomiRepoPackage> parseAniyomiRepoIndex(
  String rawJson, {
  String repoUrl = '',
}) {
  final dynamic decoded = jsonDecode(rawJson);
  if (decoded is! List) return const [];
  final out = <AniyomiRepoPackage>[];
  for (final item in decoded) {
    if (item is! Map) continue;
    final pkg = AniyomiRepoPackage.fromJson(
      item.cast<String, dynamic>(),
      repoUrl: repoUrl,
    );
    if (pkg.name.isEmpty && pkg.pkg.isEmpty) continue;
    out.add(pkg);
  }
  return out;
}

String normalizeAniyomiRepoUrl(String raw) {
  var u = raw.trim();
  if (u.isEmpty) return '';
  if (!u.startsWith('http://') && !u.startsWith('https://')) {
    u = 'https://$u';
  }
  // Convert github.com blob/tree links into raw.githubusercontent.com.
  final ghBlob = RegExp(
    r'^https?://github\.com/([^/]+)/([^/]+)/(?:blob|raw)/([^/]+)/(.*)$',
    caseSensitive: false,
  ).firstMatch(u);
  if (ghBlob != null) {
    u = 'https://raw.githubusercontent.com/${ghBlob.group(1)}/${ghBlob.group(2)}/${ghBlob.group(3)}/${ghBlob.group(4)}';
  }
  if (!u.endsWith('.json')) {
    u = '${u.replaceFirst(RegExp(r'/+$'), '')}/index.min.json';
  }
  return u;
}

String deriveRepoDisplayName(String url) {
  if (url == kDefaultAniyomiRepoUrl) return 'yuzono/anime-repo (Official)';
  try {
    final uri = Uri.parse(url);
    final segs = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (uri.host == 'raw.githubusercontent.com' && segs.length >= 2) {
      return '${segs[0]}/${segs[1]}';
    }
    return uri.host;
  } catch (_) {
    return 'Custom Repository';
  }
}

bool isValidAnimeHttpUrlTemplate(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return false;
  if (!trimmed.startsWith('http://') && !trimmed.startsWith('https://')) {
    return false;
  }
  try {
    final uri = Uri.parse(trimmed.replaceAll(RegExp(r'\{[^}]+\}'), 'test'));
    return (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty;
  } catch (_) {
    return false;
  }
}

/// User-defined Anime URL-template source stored locally in SharedPreferences.
class CustomAnimeSource {
  final String id;
  final String name;
  final String baseUrl;
  final String searchUrlTemplate;
  final String popularUrl;
  final String lang;

  const CustomAnimeSource({
    required this.id,
    required this.name,
    required this.baseUrl,
    this.searchUrlTemplate = '',
    this.popularUrl = '',
    this.lang = 'en',
  });

  String get openUrl =>
      popularUrl.trim().isNotEmpty ? popularUrl.trim() : baseUrl.trim();

  String buildSearchUrl(String query) {
    final tpl = searchUrlTemplate.trim();
    if (tpl.isEmpty) return openUrl;
    final encoded = Uri.encodeComponent(query.trim());
    if (tpl.contains('{query}')) {
      return tpl.replaceAll('{query}', encoded);
    }
    return '$tpl$encoded';
  }

  static String generateId(String name) {
    final slug = name
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    final prefix =
        slug.isEmpty ? 'source' : (slug.length > 20 ? slug.substring(0, 20) : slug);
    return 'custom_anime_${prefix}_${DateTime.now().millisecondsSinceEpoch}';
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'baseUrl': baseUrl,
        'searchUrl': searchUrlTemplate,
        'popularUrl': popularUrl,
        'lang': lang,
      };

  factory CustomAnimeSource.fromJson(Map<String, dynamic> j) {
    final name = '${j['name'] ?? ''}'.trim();
    final baseUrl = '${j['baseUrl'] ?? j['url'] ?? ''}'.trim();
    final searchUrl =
        '${j['searchUrl'] ?? j['searchUrlTemplate'] ?? ''}'.trim();
    final popularUrl = '${j['popularUrl'] ?? ''}'.trim();
    final rawId = '${j['id'] ?? ''}'.trim();
    final id = rawId.isNotEmpty
        ? (rawId.startsWith('custom_anime_') ? rawId : 'custom_anime_$rawId')
        : generateId(name);
    return CustomAnimeSource(
      id: id,
      name: name,
      baseUrl: baseUrl,
      searchUrlTemplate: searchUrl,
      popularUrl: popularUrl,
      lang: '${j['lang'] ?? 'en'}'.trim().isEmpty
          ? 'en'
          : '${j['lang'] ?? 'en'}'.trim(),
    );
  }
}

List<CustomAnimeSource> parseCustomAnimeSourcesJson(String raw) {
  final decoded = jsonDecode(raw);
  final List<dynamic> list;
  if (decoded is List) {
    list = decoded;
  } else if (decoded is Map) {
    final candidate = decoded['sources'] ?? decoded['items'];
    if (candidate is List) {
      list = candidate;
    } else {
      list = [decoded];
    }
  } else {
    return const [];
  }
  final out = <CustomAnimeSource>[];
  for (final item in list) {
    if (item is! Map) continue;
    final cfg = CustomAnimeSource.fromJson(item.cast<String, dynamic>());
    if (cfg.name.isEmpty) continue;
    if (!isValidAnimeHttpUrlTemplate(cfg.baseUrl)) continue;
    if (cfg.searchUrlTemplate.isNotEmpty &&
        !isValidAnimeHttpUrlTemplate(cfg.searchUrlTemplate)) {
      continue;
    }
    if (cfg.popularUrl.isNotEmpty &&
        !isValidAnimeHttpUrlTemplate(cfg.popularUrl)) {
      continue;
    }
    out.add(cfg);
  }
  return out;
}

class AnimeExtensionManager extends ChangeNotifier {
  AnimeExtensionManager({http.Client? client})
      : _client = client ?? http.Client();

  static AnimeExtensionManager instance = AnimeExtensionManager();

  static const String _reposKey = 'xcomix_aniyomi_repos_v1';
  static const String _cacheKey = 'xcomix_aniyomi_repo_cache_v1';
  static const String _enabledKey = 'xcomix_aniyomi_enabled_v3';
  static const String _primaryKey = 'xcomix_aniyomi_primary_v1';
  static const String _customSourcesKey = 'xcomix_custom_anime_sources_v1';
  static const String _ua =
      'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/124.0 Mobile Safari/537.36';

  final http.Client _client;

  bool _loaded = false;
  bool _refreshing = false;
  String? _lastError;
  DateTime? _lastSyncedAt;

  List<AniyomiRepo> _repos = const [
    AniyomiRepo(
      url: kDefaultAniyomiRepoUrl,
      name: 'yuzono/anime-repo (Official)',
    ),
  ];

  List<CustomAnimeSource> _customSources = [];
  final Map<String, List<AniyomiRepoPackage>> _repoPackages = {};
  Set<String> _enabledSourceIds =
      Set<String>.from(kDefaultEnabledAniyomiSourceIds);
  String? _primarySourceId;

  bool get isLoaded => _loaded;
  bool get isRefreshing => _refreshing;
  String? get lastError => _lastError;
  DateTime? get lastSyncedAt => _lastSyncedAt;
  List<AniyomiRepo> get repos => List.unmodifiable(_repos);
  List<CustomAnimeSource> get customSources =>
      List.unmodifiable(_customSources);
  Set<String> get enabledSourceIds => Set.unmodifiable(_enabledSourceIds);
  String? get primarySourceId => _primarySourceId;

  List<AniyomiRepoPackage> get allPackages {
    final seenPkg = <String>{};
    final out = <AniyomiRepoPackage>[];
    for (final r in _repos) {
      final list = _repoPackages[r.url] ?? const [];
      for (final p in list) {
        if (seenPkg.add(p.pkg)) out.add(p);
      }
    }
    return out;
  }

  bool isSourceEnabled(String sourceId) => _enabledSourceIds.contains(sourceId);

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final rawRepos = prefs.getString(_reposKey);
      if (rawRepos != null && rawRepos.isNotEmpty) {
        final decoded = jsonDecode(rawRepos);
        if (decoded is List) {
          final parsed = decoded
              .whereType<Map>()
              .map((m) => AniyomiRepo.fromJson(m.cast<String, dynamic>()))
              .where((r) => r.url.isNotEmpty)
              .toList();
          if (parsed.isNotEmpty) _repos = parsed;
        }
      }
      // Guarantee the pre-configured yuzono repo is always present if user didn't clear it.
      if (!_repos.any((r) => r.url == kDefaultAniyomiRepoUrl) &&
          rawRepos == null) {
        _repos = [
          const AniyomiRepo(
            url: kDefaultAniyomiRepoUrl,
            name: 'yuzono/anime-repo (Official)',
          ),
          ..._repos,
        ];
      }

      final rawEnabled = prefs.getStringList(_enabledKey);
      if (rawEnabled != null) {
        _enabledSourceIds = rawEnabled.toSet();
      } else {
        _enabledSourceIds = Set<String>.from(kDefaultEnabledAniyomiSourceIds);
      }

      final prim = prefs.getString(_primaryKey);
      if (prim != null && prim.trim().isNotEmpty) {
        _primarySourceId = prim.trim();
      }

      final rawCache = prefs.getString(_cacheKey);
      if (rawCache != null && rawCache.isNotEmpty) {
        final decoded = jsonDecode(rawCache);
        if (decoded is Map) {
          decoded.forEach((k, v) {
            if (v is List) {
              _repoPackages['$k'] = v
                  .whereType<Map>()
                  .map((m) => AniyomiRepoPackage.fromJson(
                        m.cast<String, dynamic>(),
                        repoUrl: '$k',
                      ))
                  .toList();
            }
          });
        }
      }
      final rawCustom = prefs.getString(_customSourcesKey);
      if (rawCustom != null && rawCustom.isNotEmpty) {
        _customSources = parseCustomAnimeSourcesJson(rawCustom);
      }
    } catch (e) { debugPrint('ignored error: $e'); }
    notifyListeners();
  }

  Future<void> refreshRepos({bool force = false}) async {
    await ensureLoaded();
    if (_refreshing && !force) return;
    _refreshing = true;
    _lastError = null;
    notifyListeners();

    String? firstError;
    for (final repo in _repos) {
      try {
        final res = await _client
            .get(Uri.parse(repo.url), headers: {'User-Agent': _ua})
            .timeout(const Duration(seconds: 20));
        if (res.statusCode == 200 && res.body.isNotEmpty) {
          final parsed = parseAniyomiRepoIndex(res.body, repoUrl: repo.url);
          if (parsed.isNotEmpty) {
            _repoPackages[repo.url] = parsed;
          }
        } else {
          firstError ??= 'HTTP ${res.statusCode} from ${repo.name}';
        }
      } catch (e) {
        firstError ??= 'Could not reach ${repo.name}';
      }
    }

    _refreshing = false;
    _lastError = firstError;
    if (firstError == null) {
      _lastSyncedAt = DateTime.now();
    }
    await _persistCache();
    notifyListeners();
  }

  Future<bool> addRepo(String rawUrl) async {
    await ensureLoaded();
    final url = normalizeAniyomiRepoUrl(rawUrl);
    if (url.isEmpty) return false;
    if (!_repos.any((r) => r.url == url)) {
      _repos = [
        ..._repos,
        AniyomiRepo(
          url: url,
          name: deriveRepoDisplayName(url),
          addedAtMs: DateTime.now().millisecondsSinceEpoch,
        ),
      ];
      await _persistRepos();
      notifyListeners();
    }
    await refreshRepos(force: true);
    return _repoPackages.containsKey(url);
  }

  Future<void> removeRepo(String url) async {
    await ensureLoaded();
    _repos = _repos.where((r) => r.url != url).toList();
    _repoPackages.remove(url);
    await _persistRepos();
    await _persistCache();
    notifyListeners();
  }

  Future<void> resetDefaultRepo() async {
    await ensureLoaded();
    if (!_repos.any((r) => r.url == kDefaultAniyomiRepoUrl)) {
      _repos = [
        const AniyomiRepo(
          url: kDefaultAniyomiRepoUrl,
          name: 'yuzono/anime-repo (Official)',
        ),
        ..._repos,
      ];
      await _persistRepos();
    }
    await refreshRepos(force: true);
  }

  Future<void> toggleSource(String sourceId, bool enabled) async {
    await ensureLoaded();
    if (enabled) {
      _enabledSourceIds.add(sourceId);
    } else {
      _enabledSourceIds.remove(sourceId);
      if (_primarySourceId == sourceId) {
        _primarySourceId = null;
      }
    }
    await _persistEnabled();
    notifyListeners();
  }

  Future<void> setPrimarySource(String? sourceId) async {
    await ensureLoaded();
    _primarySourceId = sourceId;
    if (sourceId != null) {
      _enabledSourceIds.add(sourceId);
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      if (sourceId == null || sourceId.isEmpty) {
        await prefs.remove(_primaryKey);
      } else {
        await prefs.setString(_primaryKey, sourceId);
      }
    } catch (e) { debugPrint('ignored error: $e'); }
    await _persistEnabled();
    notifyListeners();
  }

  List<AniyomiRepoPackage> filterPackages({
    String query = '',
    String lang = '',
    bool includeNsfw = false,
    bool builtInOnly = false,
  }) {
    final q = query.trim().toLowerCase();
    final l = lang.trim().toLowerCase();
    return allPackages.where((p) {
      if (!includeNsfw && p.isNsfw) return false;
      if (builtInOnly && !p.hasNativeSupport) return false;
      if (l.isNotEmpty && p.lang.toLowerCase() != l) return false;
      if (q.isNotEmpty) {
        final inName = p.cleanName.toLowerCase().contains(q);
        final inPkg = p.pkg.toLowerCase().contains(q);
        final inSrc = p.sources.any((s) => s.name.toLowerCase().contains(q));
        if (!inName && !inPkg && !inSrc) return false;
      }
      return true;
    }).toList();
  }

  Future<void> _persistRepos() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _reposKey,
        jsonEncode(_repos.map((r) => r.toJson()).toList()),
      );
    } catch (e) { debugPrint('ignored error: $e'); }
  }

  Future<void> _persistEnabled() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_enabledKey, _enabledSourceIds.toList());
    } catch (e) { debugPrint('ignored error: $e'); }
  }

  Future<bool> addCustomSource(CustomAnimeSource src) async {
    await ensureLoaded();
    if (src.name.trim().isEmpty) return false;
    if (!isValidAnimeHttpUrlTemplate(src.baseUrl)) return false;
    if (src.searchUrlTemplate.isNotEmpty &&
        !isValidAnimeHttpUrlTemplate(src.searchUrlTemplate)) {
      return false;
    }
    if (src.popularUrl.isNotEmpty &&
        !isValidAnimeHttpUrlTemplate(src.popularUrl)) {
      return false;
    }
    final normalized = CustomAnimeSource(
      id: src.id.isNotEmpty
          ? src.id
          : CustomAnimeSource.generateId(src.name),
      name: src.name.trim(),
      baseUrl: src.baseUrl.trim(),
      searchUrlTemplate: src.searchUrlTemplate.trim(),
      popularUrl: src.popularUrl.trim(),
      lang: src.lang.trim().isEmpty ? 'en' : src.lang.trim(),
    );
    _customSources = [
      ..._customSources.where((s) => s.id != normalized.id),
      normalized,
    ];
    await _persistCustomSources();
    notifyListeners();
    return true;
  }

  Future<bool> updateCustomSource(CustomAnimeSource src) async {
    await ensureLoaded();
    final idx = _customSources.indexWhere((s) => s.id == src.id);
    if (idx < 0) return addCustomSource(src);
    if (src.name.trim().isEmpty) return false;
    if (!isValidAnimeHttpUrlTemplate(src.baseUrl)) return false;
    if (src.searchUrlTemplate.isNotEmpty &&
        !isValidAnimeHttpUrlTemplate(src.searchUrlTemplate)) {
      return false;
    }
    if (src.popularUrl.isNotEmpty &&
        !isValidAnimeHttpUrlTemplate(src.popularUrl)) {
      return false;
    }
    final normalized = CustomAnimeSource(
      id: src.id,
      name: src.name.trim(),
      baseUrl: src.baseUrl.trim(),
      searchUrlTemplate: src.searchUrlTemplate.trim(),
      popularUrl: src.popularUrl.trim(),
      lang: src.lang.trim().isEmpty ? 'en' : src.lang.trim(),
    );
    final updated = List<CustomAnimeSource>.from(_customSources);
    updated[idx] = normalized;
    _customSources = updated;
    await _persistCustomSources();
    notifyListeners();
    return true;
  }

  Future<void> removeCustomSource(String id) async {
    await ensureLoaded();
    _customSources = _customSources.where((s) => s.id != id).toList();
    await _persistCustomSources();
    notifyListeners();
  }

  Future<int> importCustomSourcesJson(String raw) async {
    await ensureLoaded();
    final parsed = parseCustomAnimeSourcesJson(raw);
    if (parsed.isEmpty) return 0;
    final byId = {for (final s in _customSources) s.id: s};
    for (final s in parsed) {
      byId[s.id] = s;
    }
    _customSources = byId.values.toList();
    await _persistCustomSources();
    notifyListeners();
    return parsed.length;
  }

  Future<int> importCustomSourcesFromUrl(String rawUrl) async {
    var u = rawUrl.trim();
    if (!u.startsWith('http://') && !u.startsWith('https://')) {
      u = 'https://$u';
    }
    final res = await _client
        .get(Uri.parse(u), headers: {'User-Agent': _ua})
        .timeout(const Duration(seconds: 15));
    if (res.statusCode != 200 || res.body.isEmpty) return 0;
    return importCustomSourcesJson(res.body);
  }

  String exportCustomSourcesJson() {
    return const JsonEncoder.withIndent('  ')
        .convert(_customSources.map((s) => s.toJson()).toList());
  }

  Future<void> _persistCustomSources() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _customSourcesKey,
        jsonEncode(_customSources.map((s) => s.toJson()).toList()),
      );
    } catch (e) { debugPrint('ignored error: $e'); }
  }

  Future<void> _persistCache() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final mapped = <String, dynamic>{
        for (final entry in _repoPackages.entries)
          entry.key: entry.value.map((p) => p.toJson()).toList(),
      };
      await prefs.setString(_cacheKey, jsonEncode(mapped));
    } catch (e) { debugPrint('ignored error: $e'); }
  }

  @visibleForTesting
  void resetForTest({
    List<AniyomiRepo>? repos,
    Set<String>? enabledSourceIds,
    Map<String, List<AniyomiRepoPackage>>? packages,
  }) {
    _loaded = true;
    _refreshing = false;
    _lastError = null;
    _primarySourceId = null;
    _repos = repos ??
        const [
          AniyomiRepo(
            url: kDefaultAniyomiRepoUrl,
            name: 'yuzono/anime-repo (Official)',
          ),
        ];
    _enabledSourceIds =
        enabledSourceIds ?? Set<String>.from(kBuiltInAniyomiSourceIds);
    _repoPackages
      ..clear()
      ..addAll(packages ?? const {});
  }
}
