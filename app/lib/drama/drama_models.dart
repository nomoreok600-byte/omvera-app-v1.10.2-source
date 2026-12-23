// Models for multi-source Microdrama (Short Drama Reels):
// ChartDrama (64k+ HLS), DramaFren v2 / DramaBox (1080p MP4), and
// NartoDrama multi-site explorer (59 platforms including ShortMax,
// GoodShort, ReelShort, FlickReels, DramaWave, NetShort, StardustTV,
// MicroDrama, FreeReels, KalosTV, Melolo, MoboReels, and more).

class DramaProvider {
  final String key;
  final String label;
  final String kind; // 'all' | 'dramabox' | 'narto'

  const DramaProvider({
    required this.key,
    required this.label,
    required this.kind,
  });

  bool get isAll => key == 'all';
  bool get isDramaBox => key == 'dramabox';
}

const List<DramaProvider> kFeaturedDramaProviders = [
  DramaProvider(key: 'all', label: 'All Sites', kind: 'all'),
  DramaProvider(key: 'dramabox', label: 'DramaBox', kind: 'dramabox'),
  DramaProvider(key: 'shortmax', label: 'ShortMax', kind: 'narto'),
  DramaProvider(key: 'goodshort', label: 'GoodShort', kind: 'narto'),
  DramaProvider(key: 'reelshort', label: 'ReelShort', kind: 'narto'),
  DramaProvider(key: 'flickreels', label: 'FlickReels', kind: 'narto'),
  DramaProvider(key: 'dramawave', label: 'DramaWave', kind: 'narto'),
  DramaProvider(key: 'netshort', label: 'NetShort', kind: 'narto'),
  DramaProvider(key: 'stardusttv', label: 'StardustTV', kind: 'narto'),
  DramaProvider(key: 'microdrama', label: 'MicroDrama', kind: 'narto'),
  DramaProvider(key: 'freereels', label: 'FreeReels', kind: 'narto'),
  DramaProvider(key: 'kalostv', label: 'KalosTV', kind: 'narto'),
  DramaProvider(key: 'melolo', label: 'Melolo', kind: 'narto'),
  DramaProvider(key: 'moboreels', label: 'MoboReels', kind: 'narto'),
  DramaProvider(key: 'joyreels', label: 'JoyReels', kind: 'narto'),
  DramaProvider(key: 'cubetv', label: 'CubeTV', kind: 'narto'),
];

const Map<int, String> kChartDramaSourceLabels = {
  2: 'ReelShort',
  3: 'DramaPops',
  4: 'DramaShorts',
  5: 'DramaBox',
  6: 'GoodShort',
  7: 'DramaWave',
  8: 'MyDrama',
  9: 'NetShort',
  10: 'ShortMax',
  11: 'SizzleTV',
  12: 'StardustTV',
  13: 'FreeReels',
  14: 'StarShort',
  15: 'Shortical',
  16: 'ShotShort',
  17: 'DramaTV',
  18: 'CandyTV',
  19: '4Drama',
  20: 'FlexTV',
  21: 'Shorts',
  22: 'NovaFlick',
  23: 'ThisReels',
  24: 'SodaTV',
  25: 'KalosTV',
  26: 'MomeShort',
  27: 'MuVpix',
  28: 'Toonory',
  29: 'AuraReels',
  30: 'VenixTV',
  32: 'FlickReels',
  33: 'StarReel',
  34: 'LeapReels',
  35: 'TasteLife',
  36: 'MobeReels',
  37: 'iDrama',
  38: 'ManyShort',
  39: 'MyMuse',
  40: 'PPShort',
  41: 'VibeoShort',
  42: 'anyReel',
  43: 'FlareFlow',
  44: 'RovaShort',
  45: 'VibeShort',
  46: 'JoyReels',
  47: 'ZiptaleTV',
  48: 'Playlet',
  51: 'Vyntage',
  52: 'TopReel',
  53: 'GammaTime',
  54: 'StoryReel',
  55: 'SnapPlay',
  56: 'SwoopReels',
  57: 'Flikso',
  58: 'Vigloo',
  59: 'Plotify',
  60: 'Shortly',
  61: 'Torix',
  62: 'LoopShort',
  63: 'iQIYI',
  64: 'WeTV',
  65: 'Nebuluxe',
  66: 'Lunory',
  67: 'Reel.AI',
  68: 'PlotJoy',
  69: 'ShortWave',
  70: 'SixthShort',
  71: 'ToonShort',
  72: 'DramaBay',
  73: 'PopoVibe',
  74: 'JoyShort',
  75: 'Myrelle',
  76: 'iDramas',
  77: 'MoreShort',
  78: 'Hahip',
  79: 'StoReel',
  80: 'DramaNow',
  81: 'StarReelTV',
  82: 'ReDrama',
  83: 'SarosTV',
  84: 'BlinkDrama',
  85: 'PetaDrama',
  86: 'BeeShort',
  87: 'Sunnyside',
  88: 'PineDrama',
  89: 'YourChannel',
  90: 'RivoShort',
  91: 'VerseVoyage',
  92: 'CubeTV',
  93: 'DramaBite',
  94: 'StoryFlick',
  95: 'RaptDrama',
  96: 'ReadShort',
  97: 'TopFlicks',
  98: 'DramaPro',
  99: 'DramaShine',
  102: 'ToonScroll',
  103: 'Anamana',
  104: 'Loveshots',
  105: 'LumiDrama',
  106: 'OhMyTV',
  107: 'RadReel',
  108: 'GoDramas',
  109: 'SoReel',
  110: 'RedShort',
  111: 'TeraTV',
  112: 'aTwist',
  113: 'Melolo',
  114: 'TaleRush',
  115: 'GoroGoro',
  116: 'HoneyTV',
};

class DramaEpisode {
  final int ep;
  final String url;

  const DramaEpisode({
    required this.ep,
    required this.url,
  });

  bool get isHls => url.toLowerCase().contains('.m3u8');
  String get label => 'EP $ep';

  Map<String, dynamic> toJson() => {
        'ep': ep,
        'url': url,
      };

  factory DramaEpisode.fromJson(Map<String, dynamic> j) => DramaEpisode(
        ep: (j['ep'] as num?)?.toInt() ?? 1,
        url: '${j['url'] ?? ''}'.trim(),
      );
}

class DramaSection {
  final String title;
  final List<DramaItem> items;

  const DramaSection({
    required this.title,
    required this.items,
  });
}

class DramaItem {
  final String dramaId;
  final String slug;
  final String title;
  final String cover;
  final String synopsis;
  final List<String> tags;
  final String latestEpisodeLabel;
  final int likeCount;
  final int playCount;
  final int heatIndex;
  final int source;
  final String sourceBookId;
  final String providerKey;
  final String providerLabel;
  final String webWatchUrl;
  final String starring;
  final String updatedAt;
  final int rank;
  final String embedUrl;
  final List<DramaEpisode> episodes;

  const DramaItem({
    this.dramaId = '',
    required this.slug,
    required this.title,
    this.cover = '',
    this.synopsis = '',
    this.tags = const [],
    this.latestEpisodeLabel = '',
    this.likeCount = 0,
    this.playCount = 0,
    this.heatIndex = 0,
    this.source = 0,
    this.sourceBookId = '',
    this.providerKey = '',
    this.providerLabel = '',
    this.webWatchUrl = '',
    this.starring = '',
    this.updatedAt = '',
    this.rank = 0,
    this.embedUrl = '',
    this.episodes = const [],
  });

  String get id => dramaId.isNotEmpty ? dramaId : slug;

  /// Source/platform names are never shown to readers.
  String get platformLabel => '';

  /// Adult flag from tags/title markers; Drama is Safe-only, so adult
  /// items are filtered out at the API layer.
  bool get isAdult {
    final hay = '${tags.join(' ')} $title'.toLowerCase();
    return hay.contains('18+') ||
        hay.contains('adult') ||
        hay.contains('erotic') ||
        hay.contains('hentai');
  }

  /// Optimized cover URL for fast grid scrolling on res.chartdrama.com.
  String get displayCover {
    final c = cover.trim();
    if (c.isEmpty) return '';
    final lower = c.toLowerCase();
    if (lower.contains('res.chartdrama.com') &&
        !lower.contains('x-oss-process=') &&
        !lower.endsWith('.svg') &&
        !lower.endsWith('.bin')) {
      final sep = c.contains('?') ? '&' : '?';
      return '$c${sep}x-oss-process=image/resize,w_640,m_lfit/format,webp/quality,q_84';
    }
    return c;
  }

  /// Extracts integer episode hint from labels like "EP62 TV" or "50 episodes".
  int get episodeCountHint {
    if (episodes.isNotEmpty) return episodes.length;
    final m = RegExp(r'(\d+)').firstMatch(latestEpisodeLabel);
    return m != null ? (int.tryParse(m.group(1) ?? '') ?? 0) : 0;
  }

  String get cleanEpisodeBadge {
    final n = episodeCountHint;
    if (n > 0) return '$n Eps';
    final raw = latestEpisodeLabel
        .replaceAll(RegExp(r'\s*TV\s*$', caseSensitive: false), '')
        .trim();
    return raw;
  }

  String get playsLabel {
    final n = playCount > 0 ? playCount : heatIndex;
    if (n <= 0) return '';
    if (n >= 1000000) return '${(n / 1000000).toStringAsFixed(1)}M';
    if (n >= 1000) return '${(n / 1000).toStringAsFixed(n >= 100000 ? 0 : 1)}K';
    return '$n';
  }

  bool get isDramaBoxSource =>
      providerKey == 'dramabox' || source == 5 || slug.startsWith('dramabox:');

  bool get isNartoSource =>
      webWatchUrl.contains('nartodrama.com') ||
      (providerKey.isNotEmpty &&
          providerKey != 'chartdrama' &&
          providerKey != 'dramabox');

  DramaItem copyWith({
    String? dramaId,
    String? slug,
    String? title,
    String? cover,
    String? synopsis,
    List<String>? tags,
    String? latestEpisodeLabel,
    int? likeCount,
    int? playCount,
    int? heatIndex,
    int? source,
    String? sourceBookId,
    String? providerKey,
    String? providerLabel,
    String? webWatchUrl,
    String? starring,
    String? updatedAt,
    int? rank,
    String? embedUrl,
    List<DramaEpisode>? episodes,
  }) =>
      DramaItem(
        dramaId: dramaId ?? this.dramaId,
        slug: slug ?? this.slug,
        title: title ?? this.title,
        cover: cover ?? this.cover,
        synopsis: synopsis ?? this.synopsis,
        tags: tags ?? this.tags,
        latestEpisodeLabel: latestEpisodeLabel ?? this.latestEpisodeLabel,
        likeCount: likeCount ?? this.likeCount,
        playCount: playCount ?? this.playCount,
        heatIndex: heatIndex ?? this.heatIndex,
        source: source ?? this.source,
        sourceBookId: sourceBookId ?? this.sourceBookId,
        providerKey: providerKey ?? this.providerKey,
        providerLabel: providerLabel ?? this.providerLabel,
        webWatchUrl: webWatchUrl ?? this.webWatchUrl,
        starring: starring ?? this.starring,
        updatedAt: updatedAt ?? this.updatedAt,
        rank: rank ?? this.rank,
        embedUrl: embedUrl ?? this.embedUrl,
        episodes: episodes ?? this.episodes,
      );

  Map<String, dynamic> toJson() => {
        'dramaId': dramaId,
        'slug': slug,
        'title': title,
        'cover': cover,
        'synopsis': synopsis,
        'tags': tags,
        'latestEpisodeLabel': latestEpisodeLabel,
        'likeCount': likeCount,
        'playCount': playCount,
        'heatIndex': heatIndex,
        'source': source,
        'sourceBookId': sourceBookId,
        'providerKey': providerKey,
        'providerLabel': providerLabel,
        'webWatchUrl': webWatchUrl,
        'starring': starring,
        'updatedAt': updatedAt,
        'rank': rank,
        'embedUrl': embedUrl,
      };

  factory DramaItem.fromJson(Map<String, dynamic> j) {
    final rawTags = j['tags'];
    final tags = <String>[];
    if (rawTags is List) {
      for (final t in rawTags) {
        final s = '$t'.trim();
        if (s.isNotEmpty) tags.add(s);
      }
    }
    final starringRaw = '${j['starring'] ?? ''}'.trim();
    return DramaItem(
      dramaId: '${j['dramaId'] ?? j['dramaID'] ?? ''}'.trim(),
      slug: '${j['slug'] ?? ''}'.trim(),
      title: '${j['title'] ?? ''}'.trim(),
      cover: '${j['cover'] ?? ''}'.trim(),
      synopsis: '${j['synopsis'] ?? ''}'.trim(),
      tags: tags,
      latestEpisodeLabel: '${j['latestEpisodeLabel'] ?? ''}'.trim(),
      likeCount: (j['likeCount'] as num?)?.toInt() ?? 0,
      playCount: (j['playCount'] as num?)?.toInt() ?? 0,
      heatIndex: (j['heatIndex'] as num?)?.toInt() ?? 0,
      source: (j['source'] as num?)?.toInt() ?? 0,
      sourceBookId: '${j['sourceBookId'] ?? ''}'.trim(),
      providerKey: '${j['providerKey'] ?? ''}'.trim(),
      providerLabel: '${j['providerLabel'] ?? ''}'.trim(),
      webWatchUrl: '${j['webWatchUrl'] ?? ''}'.trim(),
      starring: starringRaw == '-' ? '' : starringRaw,
      updatedAt: '${j['updatedAt'] ?? ''}'.trim(),
      rank: (j['rank'] as num?)?.toInt() ?? 0,
      embedUrl: '${j['embedUrl'] ?? ''}'.trim(),
    );
  }
}

class DramaHomeData {
  final List<DramaItem> spotlight;
  final List<DramaItem> trending;
  final List<DramaItem> hot;
  final List<DramaItem> latest;
  final List<DramaItem> reels;
  final List<DramaItem> dramabox;
  final List<String> tags;

  const DramaHomeData({
    this.spotlight = const [],
    this.trending = const [],
    this.hot = const [],
    this.latest = const [],
    this.reels = const [],
    this.dramabox = const [],
    this.tags = const [],
  });

  bool get isEmpty =>
      spotlight.isEmpty &&
      trending.isEmpty &&
      hot.isEmpty &&
      latest.isEmpty &&
      dramabox.isEmpty;
}
