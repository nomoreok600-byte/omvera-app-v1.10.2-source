// Anime detail: cover hero, synopsis, info grid, characters, trailer,
// and on-device Aniyomi extension episode list with Sub/Dub filter.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../comments.dart';
import '../fx.dart';
import '../theme.dart';
import 'anime_api.dart';
import 'anime_library.dart';
import 'anime_models.dart';
import 'anime_player.dart';
import 'anime_screens.dart' show AnimeBrowseScreen;
import 'anime_sources.dart';
import 'anime_widgets.dart';

class AnimeDetailScreen extends StatefulWidget {
  final AnimeTitle anime;

  /// Test/golden injection: skip network, use these episodes.
  final List<AnimeEpisode>? episodesOverride;
  final bool loadRemote;
  const AnimeDetailScreen({
    super.key,
    required this.anime,
    this.episodesOverride,
    this.loadRemote = true,
  });

  @override
  State<AnimeDetailScreen> createState() => _AnimeDetailScreenState();
}

class _AnimeDetailScreenState extends State<AnimeDetailScreen> {
  late AnimeTitle _anime;
  List<AnimeEpisode> _episodes = const [];
  bool _loadingEpisodes = true;
  String? _episodesError;
  String _selectedAudio = 'sub';
  String? _preferredSourceId;

  final TextEditingController _epSearchCtrl = TextEditingController();
  String _epQuery = '';
  bool _newestFirst = false;
  bool _hideFiller = false;
  int _epPage = 0;
  int _epPageSize = kEpisodePageSize;

  @override
  void initState() {
    super.initState();
    _anime = widget.anime;
    _preferredSourceId =
        widget.anime.sourceId.isNotEmpty ? widget.anime.sourceId : null;
    _episodes = widget.episodesOverride ?? widget.anime.streamingEpisodes;
    unawaited(AnimeLibrary.instance.ensureLoaded());
    if (widget.loadRemote) {
      unawaited(_load());
    } else {
      _loadingEpisodes = false;
    }
  }

  @override
  void dispose() {
    _epSearchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load({bool bypassCache = false}) async {
    final detailRes = await AnimeApi.instance.detailWithEpisodes(
      widget.anime,
      preferredSourceId: _preferredSourceId,
      bypassCache: bypassCache,
    );
    if (!mounted) return;
    setState(() {
      if (detailRes.title != null) {
        final incomingEps = detailRes.title!.streamingEpisodes;
        if (incomingEps.isNotEmpty || _episodes.isEmpty) {
          _anime = detailRes.title!;
          _episodes = incomingEps;
        } else {
          _anime = detailRes.title!.copyWithEpisodes(_episodes);
        }
      }
      if (_episodes.isNotEmpty) {
        _episodesError = null;
      } else {
        _episodesError = detailRes.error;
      }
      if ((_selectedAudio == 'dub' && !_hasDub) ||
          (_selectedAudio == 'hindi' && !_hasHindi)) {
        _selectedAudio = 'sub';
      }
      _loadingEpisodes = false;
    });
  }

  List<AnimeEpisode> get _allOfficialEpisodes =>
      _episodes.where((e) => e.isEpisode).toList();

  bool get _hasDub => _allOfficialEpisodes.any((e) => e.supportsDub);

  bool get _hasHindi => _allOfficialEpisodes.any((e) => e.supportsHindi);

  List<AnimeEpisode> get _officialEpisodes {
    final all = _allOfficialEpisodes;
    if (_selectedAudio == 'dub' && _hasDub) {
      final dubEps = all.where((e) => e.supportsDub).toList();
      if (dubEps.isNotEmpty) return dubEps;
    }
    if (_selectedAudio == 'hindi' && _hasHindi) {
      final hiEps = all.where((e) => e.supportsHindi).toList();
      if (hiEps.isNotEmpty) return hiEps;
    }
    return all;
  }

  List<AnimeEpisode> get _extras =>
      _episodes.where((e) => !e.isEpisode).toList();

  void _play(int index, [List<AnimeEpisode>? list]) {
    final episodes = list ?? _officialEpisodes;
    if (episodes.isEmpty) return;
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => AnimePlayerScreen(
        anime: _anime,
        episodes: episodes,
        startIndex: index.clamp(0, episodes.length - 1),
        fromDetail: true,
        preferredAudio: _selectedAudio,
      ),
    ));
  }

  String get _shareUrl {
    final id = _anime.id.split(':').last;
    if (_anime.id.startsWith('anilist:')) {
      return 'https://anilist.co/anime/$id';
    }
    if (_anime.id.startsWith('jikan:')) {
      return 'https://myanimelist.net/anime/$id';
    }
    return '';
  }

  Future<void> _share() async {
    final url = _shareUrl;
    if (url.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('No link to share for this title.')));
      return;
    }
    try {
      await Clipboard.setData(ClipboardData(text: url));
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not copy the link.')));
      return;
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('Link copied')));
  }

  Future<void> _pickStatus() async {
    final lib = AnimeLibrary.instance;
    final picked = await showWatchStatusPicker(context,
        anime: _anime,
        currentStatus: lib.statusFor(_anime.id),
        bookmarked: lib.isWatchlisted(_anime.id));
    final msg = await applyWatchStatusPick(_anime, picked);
    if (msg != null && mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(msg)));
    }
  }

  void _playTrailer() {
    if (_anime.trailerYoutubeId.isEmpty) return;
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => AnimePlayerScreen(
        anime: _anime,
        episodes: [
          AnimeEpisode(
            title: 'Trailer',
            kind: kVideoTrailer,
            youtubeId: _anime.trailerYoutubeId,
            thumbnail:
                'https://i.ytimg.com/vi/${_anime.trailerYoutubeId}/hqdefault.jpg',
          ),
        ],
        fromDetail: true,
      ),
    ));
  }

  Future<void> _pickExtensionSource() async {
    final sources = AnimeSourceRegistry.instance.allSources;
    final picked = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: XcomixTheme.background2,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Switch option',
                    style: XcomixTheme.titleMedium),
                const SizedBox(height: 4),
                const Text(
                  'Choose a server for this title or leave on Auto.',
                  style: TextStyle(color: XcomixTheme.dimText, fontSize: 12),
                ),
                const SizedBox(height: 12),
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    _preferredSourceId == null
                        ? Icons.radio_button_checked
                        : Icons.radio_button_off,
                    color: XcomixTheme.violet,
                  ),
                  title: const Text('Auto (Recommended)',
                      style: TextStyle(
                          color: XcomixTheme.text,
                          fontWeight: FontWeight.w700)),
                  subtitle: const Text(
                    'Automatically picks the fastest working server',
                    style: TextStyle(color: XcomixTheme.dimText, fontSize: 12),
                  ),
                  onTap: () => Navigator.of(ctx).pop('__auto__'),
                ),
                for (var idx = 0; idx < sources.length; idx++) ...[
                  () {
                    final src = sources[idx];
                    final st = AnimeApi.instance.performance.statsFor(src.id);
                    final offline = st.lastPingOk == false ||
                        (st.successes == 0 && st.failures > 0);
                    return ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        _preferredSourceId == src.id
                            ? Icons.radio_button_checked
                            : Icons.radio_button_off,
                        color: XcomixTheme.violet,
                      ),
                      title: Text('Option ${idx + 1}',
                          style: const TextStyle(
                              color: XcomixTheme.text,
                              fontWeight: FontWeight.w700)),
                      subtitle: Text(
                        offline ? 'Unavailable' : 'Ready',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            color: offline
                                ? Color(0xFFE93A5E)
                                : XcomixTheme.dimText,
                            fontSize: 12),
                      ),
                      trailing: src.supportsDub
                          ? const Text('SUB/DUB',
                              style: TextStyle(
                                  color: XcomixTheme.violet,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700))
                          : const Text('SUB',
                              style: TextStyle(
                                  color: XcomixTheme.dimText,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700)),
                      onTap: () => Navigator.of(ctx).pop(src.id),
                    );
                  }(),
                ],
              ],
            ),
          ),
        );
      },
    );
    if (!mounted || picked == null) return;
    final nextId = picked == '__auto__' ? null : picked;
    setState(() {
      _preferredSourceId = nextId;
      _loadingEpisodes = true;
      _episodesError = null;
    });
    await _load(bypassCache: true);
  }

  @override
  Widget build(BuildContext context) {
    final a = _anime;
    return Scaffold(
      backgroundColor: XcomixTheme.background,
      body: AuroraBackground(
        child: CustomScrollView(
          slivers: [
            SliverAppBar(
              expandedHeight: 300,
              pinned: true,
              backgroundColor: Colors.transparent,
              elevation: 0,
              actions: [
                Padding(
                  key: const Key('anime-detail-share-button'),
                  padding: const EdgeInsets.only(right: 12),
                  child: IconButton(
                    tooltip: 'Share',
                    onPressed: _share,
                    icon: const Icon(Icons.share_outlined),
                    style: IconButton.styleFrom(
                      backgroundColor: Colors.black.withOpacity(0.45),
                      foregroundColor: Colors.white,
                    ),
                  ),
                ),
              ],
              flexibleSpace: FlexibleSpaceBar(
                background: Stack(
                  fit: StackFit.expand,
                  children: [
                    AnimeCover(
                        url: a.bannerUrl.isNotEmpty ? a.bannerUrl : a.coverUrl,
                        title: a.title),
                    const DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [Colors.transparent, Color(0xFF070812)],
                          stops: [0.35, 1],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                    16, 4, 16, 24 + kFloatingNavClearance),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          width: 104,
                          child: AspectRatio(
                            aspectRatio: 0.72,
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(14),
                              child:
                                  AnimeCover(url: a.coverUrl, title: a.title),
                            ),
                          ),
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(a.title,
                                  style: const TextStyle(
                                      color: XcomixTheme.text,
                                      fontSize: 21,
                                      fontWeight: FontWeight.w800,
                                      height: 1.15)),
                              if (a.romaji.isNotEmpty &&
                                  a.romaji != a.title) ...[
                                const SizedBox(height: 4),
                                Text(a.romaji,
                                    style: const TextStyle(
                                        color: XcomixTheme.dimText,
                                        fontSize: 13)),
                              ],
                              const SizedBox(height: 8),
                              if (a.metaLine.isNotEmpty)
                                Text(a.metaLine,
                                    style: const TextStyle(
                                        color: XcomixTheme.violet,
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w700)),
                              if (a.genres.isNotEmpty) ...[
                                const SizedBox(height: 10),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  children: [
                                    for (final g in a.genres.take(5))
                                      InkWell(
                                        onTap: () =>
                                            Navigator.of(context).push(
                                          MaterialPageRoute(
                                            builder: (_) => Scaffold(
                                              backgroundColor:
                                                  XcomixTheme.background,
                                              appBar: AppBar(
                                                backgroundColor:
                                                    Colors.transparent,
                                                elevation: 0,
                                                title: Text(g,
                                                    style: XcomixTheme
                                                        .titleMedium),
                                              ),
                                              body: AuroraBackground(
                                                child: AnimeBrowseScreen(
                                                    initialGenres: {g}),
                                              ),
                                            ),
                                          ),
                                        ),
                                        borderRadius:
                                            BorderRadius.circular(999),
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 9, vertical: 4),
                                          decoration: BoxDecoration(
                                            color:
                                                Colors.white.withOpacity(0.06),
                                            borderRadius:
                                                BorderRadius.circular(999),
                                            border: Border.all(
                                                color:
                                                    XcomixTheme.glassBorder),
                                          ),
                                          child: Text(g,
                                              style: const TextStyle(
                                                  color: XcomixTheme.dimText,
                                                  fontSize: 11,
                                                  fontWeight:
                                                      FontWeight.w600)),
                                        ),
                                      ),
                                  ],
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 18),
                    _actionRow(context),
                    if (cleanSynopsis(a.description).isNotEmpty) ...[
                      const SizedBox(height: 20),
                      const Text('Synopsis', style: XcomixTheme.titleMedium),
                      const SizedBox(height: 8),
                      Text(cleanSynopsis(a.description),
                          style: const TextStyle(
                              color: Color(0xFFC9CEDE),
                              fontSize: 14,
                              height: 1.5)),
                    ],
                    const SizedBox(height: 20),
                    _infoGrid(a),
                    if (a.castMembers.isNotEmpty) ...[
                      const SizedBox(height: 20),
                      const Text('Cast', style: XcomixTheme.titleMedium),
                      const SizedBox(height: 12),
                      _castSlider(context, a),
                    ],
                    const SizedBox(height: 8),
                    _episodesSection(context),
                    if (a.related.isNotEmpty) _relatedSection(context, a),
                    const SizedBox(height: 24),
                    CommentsWidget(
                      mangaId: animeCommentKey(a),
                      emptyHint:
                          'Be the first to share your thoughts on this anime.',
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _relatedSection(BuildContext context, AnimeTitle a) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        animeSectionHeader('Related series'),
        SizedBox(
          height: 248,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: a.related.length,
            separatorBuilder: (_, __) => const SizedBox(width: 12),
            itemBuilder: (_, i) {
              final rel = a.related[i];
              return AnimeCard(
                anime: rel,
                onTap: () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => AnimeDetailScreen(anime: rel))),
                onLongPress: () async {
                  final lib = AnimeLibrary.instance;
                  final picked = await showWatchStatusPicker(context,
                      anime: rel,
                      currentStatus: lib.statusFor(rel.id),
                      bookmarked: lib.isWatchlisted(rel.id));
                  await applyWatchStatusPick(rel, picked);
                },
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _actionRow(BuildContext context) {
    return ListenableBuilder(
      listenable: AnimeLibrary.instance,
      builder: (context, _) {
        final lib = AnimeLibrary.instance;
        final saved = lib.isWatchlisted(_anime.id);
        final history = lib.historyFor(_anime.id);
        final eps = _officialEpisodes;
        final resumeIndex = history == null
            ? 0
            : eps.indexWhere((e) =>
                e.watchedKey == history.youtubeId ||
                e.youtubeId == history.youtubeId ||
                (history.episodeNumber != null &&
                    e.number == history.episodeNumber));
        final canPlay = eps.isNotEmpty;
        return Row(
          children: [
            Expanded(
              child: FilledButton.icon(
                onPressed: canPlay
                    ? () => _play(resumeIndex < 0 ? 0 : resumeIndex, eps)
                    : (_anime.trailerYoutubeId.isNotEmpty
                        ? _playTrailer
                        : null),
                icon: Icon(canPlay || _anime.trailerYoutubeId.isNotEmpty
                    ? Icons.play_arrow
                    : Icons.play_disabled_outlined),
                label: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    canPlay
                        ? (history != null
                            ? 'Resume${history.episodeNumber != null ? ' Ep ${history.episodeNumber}' : ''}'
                            : 'Start watching')
                        : (_anime.trailerYoutubeId.isNotEmpty
                            ? 'Watch trailer'
                            : 'No episode'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        color: Color(0xFF0B0D1A),
                        fontWeight: FontWeight.w800,
                        fontSize: 14),
                  ),
                ),
                style: FilledButton.styleFrom(
                  backgroundColor: XcomixTheme.violet,
                  foregroundColor: const Color(0xFF0B0D1A),
                  padding:
                      const EdgeInsets.symmetric(vertical: 14, horizontal: 8),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14)),
                ),
              ),
            ),
            const SizedBox(width: 10),
            // Icon-only bookmark (v1.9.4): three labelled buttons
            // overflowed phone width; primary stays wide.
            OutlinedButton(
              onPressed: () async {
                final added =
                    await AnimeLibrary.instance.toggleWatchlist(_anime);
                if (!context.mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                    content: Text(added
                        ? 'Added to your watchlist'
                        : 'Removed from your watchlist')));
              },
              style: OutlinedButton.styleFrom(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14)),
              ),
              child: Icon(saved ? Icons.bookmark : Icons.bookmark_border,
                  size: 19),
            ),
            const SizedBox(width: 10),
            OutlinedButton.icon(
              key: const Key('anime-detail-status-button'),
              onPressed: _pickStatus,
              icon: Icon(
                  saved
                      ? watchStatusIcon(lib.statusFor(_anime.id))
                      : Icons.playlist_add_outlined,
                  size: 18),
              label: Text(saved
                  ? watchStatusLabel(lib.statusFor(_anime.id))
                  : 'Status'),
              style: OutlinedButton.styleFrom(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 14),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14)),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _infoGrid(AnimeTitle a) {
    final items = <(String, String)>[
      if (a.format.isNotEmpty) ('Format', a.format.replaceAll('_', ' ')),
      if (a.episodes != null) ('Episodes', '${a.episodes}'),
      if (a.durationMin != null) ('Duration', '${a.durationMin} min'),
      if (a.season.isNotEmpty)
        (
          'Season',
          '${a.season[0]}${a.season.substring(1).toLowerCase()}${a.seasonYear != null ? ' ${a.seasonYear}' : ''}'
        ),
      if (a.studio.isNotEmpty) ('Studio', a.studio),
      if (a.score != null)
        ('Score', '${(a.score! / 10).toStringAsFixed(1)} / 10'),
      if (a.status.isNotEmpty)
        ('Status', a.status.replaceAll('_', ' ').toLowerCase()),
    ];
    if (items.isEmpty) return const SizedBox.shrink();
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.04),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: XcomixTheme.glassBorder),
      ),
      child: Wrap(
        spacing: 22,
        runSpacing: 14,
        children: [
          for (final (label, value) in items)
            SizedBox(
              width: 96,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label.toUpperCase(),
                      style: const TextStyle(
                          color: XcomixTheme.dimText,
                          fontSize: 10,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 1.4)),
                  const SizedBox(height: 3),
                  Text(value,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          color: XcomixTheme.text,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700)),
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// Round cast slider (v1.9.4, user request): small circular
  /// character image, name below, horizontal scroll. Tap opens
  /// role / voice-actor detail.
  Widget _castSlider(BuildContext context, AnimeTitle a) {
    final cast = a.castMembers.take(24).toList();
    return SizedBox(
      height: 104,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: cast.length,
        separatorBuilder: (_, __) => const SizedBox(width: 14),
        itemBuilder: (_, i) {
          final c = cast[i];
          return InkWell(
            key: ValueKey('anime-cast-${c.name}'),
            onTap: () => _showCharacterSheet(context, c),
            borderRadius: BorderRadius.circular(16),
            child: SizedBox(
              width: 68,
              child: Column(
                children: [
                  Container(
                    padding: const EdgeInsets.all(2),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                          color: XcomixTheme.violet.withOpacity(0.55),
                          width: 1.6),
                    ),
                    child: CircleAvatar(
                      radius: 29,
                      backgroundColor: XcomixTheme.panel,
                      backgroundImage:
                          c.imageUrl.isNotEmpty ? NetworkImage(c.imageUrl) : null,
                      child: c.imageUrl.isEmpty
                          ? Text(
                              c.name.isNotEmpty
                                  ? c.name[0].toUpperCase()
                                  : '?',
                              style: const TextStyle(
                                  color: XcomixTheme.violet,
                                  fontSize: 20,
                                  fontWeight: FontWeight.w800))
                          : null,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(c.name,
                      maxLines: 2,
                      textAlign: TextAlign.center,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          color: XcomixTheme.text,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          height: 1.15)),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  void _showCharacterSheet(BuildContext context, AnimeCharacter c) {
    showModalBottomSheet(
      context: context,
      backgroundColor: XcomixTheme.background2,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              CircleAvatar(
                radius: 34,
                backgroundColor: XcomixTheme.panel,
                backgroundImage:
                    c.imageUrl.isNotEmpty ? NetworkImage(c.imageUrl) : null,
                child: c.imageUrl.isEmpty
                    ? Text(c.name.isNotEmpty ? c.name[0].toUpperCase() : '?',
                        style: const TextStyle(
                            color: XcomixTheme.violet,
                            fontSize: 24,
                            fontWeight: FontWeight.w800))
                    : null,
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(c.name, style: XcomixTheme.titleMedium),
                    if (c.role.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                          c.role[0].toUpperCase() +
                              c.role.substring(1).toLowerCase(),
                          style: const TextStyle(
                              color: XcomixTheme.violet,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700)),
                    ],
                    if (c.voiceActor.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      const Text('VOICE ACTOR',
                          style: TextStyle(
                              color: XcomixTheme.dimText,
                              fontSize: 10,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 1.4)),
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          if (c.voiceActorImage.isNotEmpty) ...[
                            CircleAvatar(
                              radius: 14,
                              backgroundColor: XcomixTheme.panel,
                              backgroundImage:
                                  NetworkImage(c.voiceActorImage),
                            ),
                            const SizedBox(width: 8),
                          ],
                          Expanded(
                            child: Text(c.voiceActor,
                                style: const TextStyle(
                                    color: XcomixTheme.text,
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600)),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _videoRow(BuildContext context, AnimeEpisode ep, VoidCallback onTap) {
    final descriptive =
        ep.descriptiveTitle(seriesTitle: _anime.title, romaji: _anime.romaji);
    final watched = AnimeLibrary.instance.hasWatchedVideo(ep.watchedKey);
    final thumb = ep.thumbnail.isNotEmpty ? ep.thumbnail : _anime.coverUrl;
    final subtitleText = ep.isStreamEpisode
        ? [
            if (ep.audioTracks.isNotEmpty)
              ep.audioTracks.map((a) => a.toUpperCase()).join(' / '),
            if (ep.filler) 'Filler',
            if (watched) 'Watched',
          ].join(' · ')
        : (ep.site.contains('Muse') ? 'Muse Asia on YouTube' : 'YouTube');
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: Colors.white.withOpacity(0.04),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: XcomixTheme.glassBorder),
          ),
          child: Row(
            children: [
              SizedBox(
                width: 92,
                child: AspectRatio(
                  aspectRatio: 16 / 9,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(9),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        AnimeCover(url: thumb, title: _anime.title),
                        const Center(
                          child: Icon(Icons.play_circle_fill,
                              size: 28, color: Colors.white),
                        ),
                        if (watched)
                          const Positioned(
                            right: 4,
                            top: 4,
                            child: Icon(Icons.check_circle,
                                size: 16, color: XcomixTheme.violet),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(ep.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            color: XcomixTheme.text,
                            fontSize: 14,
                            fontWeight: FontWeight.w800)),
                    if (descriptive.isNotEmpty &&
                        descriptive != ep.label) ...[
                      const SizedBox(height: 2),
                      Text(descriptive,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              color: Color(0xFFC9CEDE), fontSize: 12.5)),
                    ],
                    const SizedBox(height: 3),
                    Text(
                      subtitleText,
                      style: const TextStyle(
                          color: XcomixTheme.dimText, fontSize: 12),
                    ),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right, color: XcomixTheme.dimText),
            ],
          ),
        ),
      ),
    );
  }

  Widget _audioChip(String value, String label) {
    final active = _selectedAudio == value;
    return ChoiceChip(
      label: Text(label),
      selected: active,
      selectedColor: XcomixTheme.violet.withOpacity(0.24),
      visualDensity: VisualDensity.compact,
      onSelected: (_) => setState(() {
        _selectedAudio = value;
        _epPage = 0;
      }),
    );
  }

  Widget _episodesSection(BuildContext context) {
    final episodes = _officialEpisodes;
    final extras = _extras;
    final showControls = episodes.length > 6;
    final hasFiller = showControls && episodes.any((e) => e.filler);
    final filtered = showControls
        ? filterAndOrderEpisodes(
            episodes,
            query: _epQuery,
            seriesTitle: _anime.title,
            romaji: _anime.romaji,
            newestFirst: _newestFirst,
            hideFiller: hasFiller && _hideFiller,
          )
        : [
            for (var i = 0; i < episodes.length; i++)
              (originalIndex: i, episode: episodes[i]),
          ];
    final paged = showControls
        ? paginateEpisodeList(
            filtered,
            page: _epPage,
            pageSize: _epPageSize,
          )
        : paginateEpisodeList(
            filtered,
            page: 0,
            pageSize: filtered.isEmpty ? kEpisodePageSize : filtered.length,
          );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 14, bottom: 6),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  episodes.length > 6
                      ? 'Episodes (${episodes.length})'
                      : 'Episodes',
                  style: XcomixTheme.titleMedium,
                ),
              ),
              if (widget.loadRemote) ...[
                IconButton(
                  tooltip: 'Switch server',
                  icon: const Icon(Icons.dns_outlined, size: 19),
                  onPressed: _pickExtensionSource,
                ),
              ],
              if (_hasDub || _hasHindi) ...[
                _audioChip('sub', 'SUB'),
                if (_hasDub) ...[
                  const SizedBox(width: 6),
                  _audioChip('dub', 'DUB'),
                ],
                if (_hasHindi) ...[
                  const SizedBox(width: 6),
                  _audioChip('hindi', 'HINDI'),
                ],
              ],
              if (_anime.trailerYoutubeId.isNotEmpty)
                TextButton.icon(
                  onPressed: _playTrailer,
                  icon: const Icon(Icons.movie_outlined, size: 16),
                  label: const Text('Trailer'),
                ),
            ],
          ),
        ),
        if (_loadingEpisodes)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 18),
            child: Center(
                child: CircularProgressIndicator(color: XcomixTheme.violet)),
          )
        else if (episodes.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              color: Colors.white.withOpacity(0.04),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: XcomixTheme.glassBorder),
            ),
            child: Column(
              children: [
                Icon(
                  _episodesError != null
                      ? Icons.cloud_off_outlined
                      : Icons.tv_off_outlined,
                  size: 30,
                  color: _episodesError != null
                      ? XcomixTheme.violet
                      : XcomixTheme.dimText,
                ),
                const SizedBox(height: 10),
                Text(
                  _episodesError != null
                      ? 'Could not load episodes'
                      : 'No episodes available',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      color: XcomixTheme.text,
                      fontSize: 15,
                      fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 6),
                Text(
                  _episodesError != null
                      ? '$_episodesError. Try switching server or check your connection.'
                      : (extras.isNotEmpty
                          ? 'No full episodes are available right now — highlights and trailers are below.'
                          : (_anime.trailerYoutubeId.isNotEmpty
                              ? 'No episodes are available right now. Watch the trailer, or save it to your watchlist.'
                              : 'No episodes are available right now. Save it to your watchlist and check back later.')),
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      color: XcomixTheme.dimText, fontSize: 13, height: 1.4),
                ),
                if (widget.loadRemote) ...[
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    alignment: WrapAlignment.center,
                    children: [
                      OutlinedButton.icon(
                        onPressed: () {
                          setState(() {
                            _loadingEpisodes = true;
                            _episodesError = null;
                          });
                          unawaited(_load(bypassCache: true));
                        },
                        icon: const Icon(Icons.refresh, size: 16),
                        label: const Text('Retry'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _pickExtensionSource,
                        icon: const Icon(Icons.dns_outlined, size: 16),
                        label: const Text('Switch option'),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          )
        else ...[
          if (showControls)
            AnimeEpisodeControlsBar(
              controller: _epSearchCtrl,
              query: _epQuery,
              onQueryChanged: (val) => setState(() {
                _epQuery = val;
                _epPage = 0;
              }),
              onClearQuery: () => setState(() {
                _epSearchCtrl.clear();
                _epQuery = '';
                _epPage = 0;
              }),
              newestFirst: _newestFirst,
              onToggleSort: () => setState(() {
                _newestFirst = !_newestFirst;
                _epPage = 0;
              }),
              hasFiller: hasFiller,
              hideFiller: _hideFiller,
              onToggleFiller: () => setState(() {
                _hideFiller = !_hideFiller;
                _epPage = 0;
              }),
              filteredCount: filtered.length,
              totalCount: episodes.length,
            ),
          if (showControls && paged.totalPages > 1)
            AnimeEpisodePaginationBar(
              filtered: filtered,
              currentPage: paged.page,
              totalPages: paged.totalPages,
              pageSize: _epPageSize,
              onPageChanged: (p) => setState(() => _epPage = p),
              onPageSizeChanged: (sz) => setState(() {
                _epPageSize = sz;
                _epPage = 0;
              }),
            ),
          if (paged.items.isEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.white.withOpacity(0.04),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: XcomixTheme.glassBorder),
              ),
              child: Column(
                children: [
                  const Text(
                    'No matching episodes',
                    style: TextStyle(
                      color: XcomixTheme.text,
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton(
                    onPressed: () => setState(() {
                      _epSearchCtrl.clear();
                      _epQuery = '';
                      _hideFiller = false;
                      _epPage = 0;
                    }),
                    child: const Text('Clear filters'),
                  ),
                ],
              ),
            )
          else ...[
            for (final item in paged.items)
              _videoRow(
                context,
                item.episode,
                () => _play(item.originalIndex, episodes),
              ),
            if (showControls && paged.totalPages > 1)
              AnimeEpisodePaginationFooter(
                currentPage: paged.page,
                totalPages: paged.totalPages,
                onPageChanged: (p) => setState(() => _epPage = p),
              ),
          ],
        ],
        if (!_loadingEpisodes && extras.isNotEmpty) ...[
          const Padding(
            padding: EdgeInsets.only(top: 14, bottom: 6),
            child: Text('Highlights & trailers',
                style: XcomixTheme.titleMedium),
          ),
          for (var i = 0; i < extras.length; i++)
            _videoRow(context, extras[i], () => _play(i, extras)),
        ],
      ],
    );
  }
}
