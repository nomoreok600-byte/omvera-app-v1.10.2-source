// Movie & TV Detail Screen — matches AnimeDetailScreen structure & polish:
// hero backdrop, clickable genre pills, 3-button action row (Play + Bookmark +
// Status), expandable synopsis, Anime-style GlassPanel info grid, circular cast
// slider, thumbnail episode rows with search/sort, More Like This rail,
// comments, and Entrance/PressScale animations.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../comments.dart';
import '../fx.dart';
import '../theme.dart';
import 'movie_api.dart';
import 'movie_availability.dart';
import 'movie_library.dart';
import 'movie_models.dart';
import 'movie_player.dart';
import 'movie_screens.dart' show MoviesBrowseScreen;
import 'movie_sources.dart';

IconData movieWatchStatusIcon(String status) =>
    switch (normalizeMovieWatchStatus(status)) {
      'plan' => Icons.schedule_outlined,
      'complete' => Icons.check_circle_outline,
      'dropped' => Icons.cancel_outlined,
      _ => Icons.play_circle_outline,
    };

class MovieDetailScreen extends StatefulWidget {
  final MovieItem item;
  const MovieDetailScreen({super.key, required this.item});

  @override
  State<MovieDetailScreen> createState() => _MovieDetailScreenState();
}

class _MovieDetailScreenState extends State<MovieDetailScreen> {
  final TextEditingController _epSearch = TextEditingController();
  late MovieItem _item;
  bool _loading = true;
  bool _expandSynopsis = false;
  bool _newestFirst = false;
  int _selectedSeason = 1;
  String _epQuery = '';
  List<MovieItem> _similar = const [];

  @override
  void initState() {
    super.initState();
    _item = widget.item;
    unawaited(MovieLibrary.instance.ensureLoaded());
    unawaited(MovieExtensionManager.instance.ensureLoaded());
    unawaited(_load());
  }

  @override
  void dispose() {
    _epSearch.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final full = await MovieApi.instance.detail(widget.item);
    if (!mounted) return;
    final hist = MovieLibrary.instance.historyFor(full.id);
    final seasons = full.seasons;
    setState(() {
      _item = full;
      if (hist != null && seasons.contains(hist.season)) {
        _selectedSeason = hist.season;
      } else if (seasons.isNotEmpty) {
        _selectedSeason = seasons.first;
      }
      _loading = false;
    });
    final sim = await MovieApi.instance.similar(full);
    if (!mounted) return;
    setState(() => _similar = sim);

    // Silently check HDPlay4u metadata so verified audio tracks appear before play.
    final seasonEps = full.isSeries
        ? full.episodesForSeason(_selectedSeason)
        : const <MovieEpisode>[];
    final probeSeason = hist?.season ?? _selectedSeason;
    final probeEp =
        hist?.episode ?? (seasonEps.isNotEmpty ? seasonEps.first.episode : 1);
    final hdList = MovieExtensionManager.instance
        .streamsFor(
          full,
          season: probeSeason,
          episode: probeEp,
        )
        .where((s) => s.sourceId == 'hdplay4u')
        .toList();
    if (hdList.isNotEmpty) {
      unawaited(MovieAvailabilityChecker.instance.checkSingle(
        full,
        hdList.first,
        season: probeSeason,
        episode: probeEp,
      ));
    }
  }

  void _watch({
    int season = 1,
    int episode = 1,
    String? serverName,
    String? langCode,
  }) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => MoviePlayerScreen(
          item: _item,
          season: season,
          episode: episode,
          initialServerName: serverName,
          initialLangCode: langCode,
        ),
      ),
    );
  }

  void _copyShare() {
    final link = _item.imdbId.startsWith('tt')
        ? '\nhttps://www.imdb.com/title/${_item.imdbId}/'
        : '';
    unawaited(Clipboard.setData(ClipboardData(text: '${_item.title}$link')));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Link copied'),
        duration: Duration(seconds: 2),
      ),
    );
  }

  void _openGenre(String genre) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => Scaffold(
          backgroundColor: XcomixTheme.background,
          appBar: AppBar(
            backgroundColor: Colors.transparent,
            elevation: 0,
            title: Text(genre, style: XcomixTheme.titleMedium),
          ),
          body: AuroraBackground(
            child: MoviesBrowseScreen(initialGenre: genre),
          ),
        ),
      ),
    );
  }

  void _openTrailerSheet(String youtubeId) {
    final ctrl = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(Colors.black)
      ..loadRequest(Uri.parse(
          'https://www.youtube.com/embed/$youtubeId?autoplay=1&rel=0'));
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: XcomixTheme.background2,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '${_item.title} · Trailer',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: XcomixTheme.titleMedium,
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, color: XcomixTheme.text),
                    onPressed: () => Navigator.pop(ctx),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: AspectRatio(
                  aspectRatio: 16 / 9,
                  child: WebViewWidget(controller: ctrl),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _pickStatusSheet() {
    final lib = MovieLibrary.instance;
    final current = lib.statusFor(_item.id);
    final bookmarked = lib.isWatchlisted(_item.id);
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: XcomixTheme.background2,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.white.withOpacity(0.2),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Text(
                _item.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: XcomixTheme.titleMedium,
              ),
              const SizedBox(height: 4),
              const Text(
                'Watch status',
                style: TextStyle(fontSize: 12, color: XcomixTheme.dimText),
              ),
              const SizedBox(height: 8),
              for (final st in kMovieWatchStatuses)
                ListTile(
                  leading: Icon(
                    movieWatchStatusIcon(st),
                    color: bookmarked && current == st
                        ? XcomixTheme.violet
                        : XcomixTheme.dimText,
                  ),
                  title: Text(
                    movieStatusLabel(st),
                    style: const TextStyle(
                      color: XcomixTheme.text,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  trailing: bookmarked && current == st
                      ? const Icon(Icons.check, color: XcomixTheme.violet)
                      : null,
                  onTap: () {
                    Navigator.pop(ctx);
                    unawaited(lib.setStatus(_item, st));
                  },
                ),
              if (bookmarked)
                ListTile(
                  leading: const Icon(Icons.bookmark_remove_outlined,
                      color: XcomixTheme.crimson),
                  title: const Text(
                    'Remove from bookmarks',
                    style: TextStyle(
                      color: XcomixTheme.crimson,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  onTap: () {
                    Navigator.pop(ctx);
                    unawaited(lib.removeBookmark(_item.id));
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  void _pickQuickServerAndPlay({required int season, required int episode}) {
    final mgr = MovieExtensionManager.instance;
    final streams = mgr.streamsFor(
      _item,
      season: season,
      episode: episode,
    );
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: XcomixTheme.background2,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.65,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 16, 18, 8),
                child: Text(
                  'Watch options (${streams.length})',
                  style: XcomixTheme.titleMedium,
                ),
              ),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                  itemCount: streams.length,
                  itemBuilder: (_, i) {
                    final s = streams[i];
                    final ping = mgr.pingFor(s.sourceId);
                    final ms = ping.latencyMs;
                    return ListTile(
                      dense: true,
                      leading: const Icon(Icons.play_circle_outline,
                          color: XcomixTheme.violet),
                      title: Text(
                        s.serverName,
                        style: const TextStyle(
                          color: XcomixTheme.text,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      subtitle: Text(
                        s.quality,
                        style: const TextStyle(
                            color: XcomixTheme.dimText, fontSize: 11),
                      ),
                      trailing: ping.ok == true && ms != null
                          ? Text(
                              '${ms}ms',
                              style: const TextStyle(
                                color: Color(0xFF3FBF7F),
                                fontSize: 11,
                                fontWeight: FontWeight.w800,
                              ),
                            )
                          : null,
                      onTap: () {
                        Navigator.pop(ctx);
                        _watch(
                          season: season,
                          episode: episode,
                          serverName: s.serverName,
                        );
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showCastSheet(String name) {
    final initial = name.isNotEmpty ? name[0].toUpperCase() : '?';
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: XcomixTheme.background2,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
          child: Row(
            children: [
              CircleAvatar(
                radius: 32,
                backgroundColor: XcomixTheme.panel,
                child: Text(
                  initial,
                  style: const TextStyle(
                    color: XcomixTheme.violet,
                    fontSize: 24,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(name, style: XcomixTheme.titleMedium),
                    const SizedBox(height: 4),
                    Text(
                      'Cast · ${_item.title}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: XcomixTheme.violet,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sectionHeader(String title, {Widget? trailing}) {
    return Padding(
      padding: const EdgeInsets.only(top: 22, bottom: 10),
      child: Row(
        children: [
          Container(
            width: 4,
            height: 20,
            decoration: BoxDecoration(
              color: XcomixTheme.violet,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: XcomixTheme.titleMedium,
            ),
          ),
          if (trailing != null) trailing,
        ],
      ),
    );
  }

  Widget _infoGrid(MovieItem m) {
    final items = <(String, String)>[
      ('Format', m.isSeries ? 'TV SERIES' : 'MOVIE'),
      if (m.year.isNotEmpty) ('Year', m.year),
      if (m.runtime.isNotEmpty) ('Duration', m.runtime),
      if (m.isSeries && m.seasons.isNotEmpty) ('Seasons', '${m.seasons.length}'),
      if (m.isSeries && m.episodes.isNotEmpty)
        ('Episodes', '${m.episodes.length}'),
      if (m.rating.isNotEmpty) ('Score', '${m.rating} / 10'),
      if (m.imdbVotes.isNotEmpty) ('Votes', m.imdbVotes),
      if (m.status.isNotEmpty) ('Status', m.status),
      if (m.country.isNotEmpty) ('Country', m.country),
      if (m.language.isNotEmpty) ('Language', m.language),
      if (m.director.isNotEmpty) ('Director', m.director.join(', ')),
      if (m.writer.isNotEmpty) ('Writer', m.writer.take(2).join(', ')),
      if (m.awards.isNotEmpty && m.awards.toLowerCase() != 'n/a')
        ('Awards', m.awards),
      if (m.imdbId.isNotEmpty) ('IMDb ID', m.imdbId),
    ];
    if (items.isEmpty) return const SizedBox.shrink();
    return GlassPanel(
      radius: 16,
      padding: const EdgeInsets.all(14),
      child: SizedBox(
        width: double.infinity,
        child: Wrap(
          spacing: 20,
          runSpacing: 14,
          children: [
            for (final (label, value) in items)
              SizedBox(
                width: 98,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label.toUpperCase(),
                      style: const TextStyle(
                        color: XcomixTheme.dimText,
                        fontSize: 10,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 1.4,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      value,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: XcomixTheme.text,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _castSlider(MovieItem m) {
    final cast = m.cast.take(20).toList();
    return SizedBox(
      height: 104,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: cast.length,
        separatorBuilder: (_, __) => const SizedBox(width: 14),
        itemBuilder: (_, i) {
          final name = cast[i];
          final initial = name.isNotEmpty ? name[0].toUpperCase() : '?';
          return PressScale(
            child: InkWell(
              onTap: () => _showCastSheet(name),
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
                          width: 1.6,
                        ),
                      ),
                      child: CircleAvatar(
                        radius: 28,
                        backgroundColor: XcomixTheme.panel,
                        child: Text(
                          initial,
                          style: const TextStyle(
                            color: XcomixTheme.violet,
                            fontSize: 19,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      name,
                      maxLines: 2,
                      textAlign: TextAlign.center,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: XcomixTheme.text,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        height: 1.15,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _episodeRow(MovieEpisode ep, bool watched) {
    final thumb = ep.thumbnail.isNotEmpty
        ? ep.thumbnail
        : (_item.bannerUrl.isNotEmpty ? _item.bannerUrl : _item.posterUrl);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: PressScale(
        child: GlassPanel(
          radius: 14,
          padding: const EdgeInsets.all(10),
          onTap: () => _watch(season: ep.season, episode: ep.episode),
          child: Row(
            children: [
              SizedBox(
                width: 96,
                child: AspectRatio(
                  aspectRatio: 16 / 9,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(9),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        if (thumb.isNotEmpty)
                          Image.network(
                            thumb,
                            fit: BoxFit.cover,
                            cacheWidth: 280,
                            errorBuilder: (_, __, ___) =>
                                Container(color: XcomixTheme.panel),
                          )
                        else
                          Container(color: XcomixTheme.panel),
                        Container(color: Colors.black.withOpacity(0.25)),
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
                    Text(
                      '${ep.label} · ${ep.title}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: XcomixTheme.text,
                        fontWeight: FontWeight.w800,
                        fontSize: 13.5,
                      ),
                    ),
                    if (ep.overview.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        ep.overview,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: XcomixTheme.dimText,
                          fontSize: 11.5,
                          height: 1.3,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              IconButton(
                tooltip: watched ? 'Mark unwatched' : 'Mark watched',
                icon: Icon(
                  watched ? Icons.check_circle_rounded : Icons.circle_outlined,
                  color: watched ? XcomixTheme.violet : XcomixTheme.dimText,
                  size: 20,
                ),
                onPressed: () => MovieLibrary.instance
                    .toggleEpisodeWatched(_item.id, ep.season, ep.episode),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final seasons = _item.seasons;
    final allSeasonEps = _item.isSeries
        ? _item.episodesForSeason(_selectedSeason)
        : const <MovieEpisode>[];
    final q = _epQuery.trim().toLowerCase();
    var eps = q.isEmpty
        ? allSeasonEps
        : allSeasonEps
            .where((e) =>
                e.title.toLowerCase().contains(q) ||
                e.label.toLowerCase().contains(q) ||
                e.overview.toLowerCase().contains(q))
            .toList();
    if (_newestFirst) {
      eps = eps.reversed.toList();
    }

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
                  padding: const EdgeInsets.only(right: 12),
                  child: IconButton(
                    tooltip: 'Share',
                    icon: const Icon(Icons.share_outlined),
                    onPressed: _copyShare,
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
                    if (_item.bannerUrl.isNotEmpty ||
                        _item.posterUrl.isNotEmpty)
                      Image.network(
                        _item.bannerUrl.isNotEmpty
                            ? _item.bannerUrl
                            : _item.posterUrl,
                        fit: BoxFit.cover,
                        cacheWidth: 960,
                        errorBuilder: (_, __, ___) =>
                            Container(color: XcomixTheme.panel),
                      )
                    else
                      Container(color: XcomixTheme.panel),
                    const DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [Colors.transparent, Color(0xFF070812)],
                          stops: [0.35, 1.0],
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
                    FadeSlideIn(
                      index: 0,
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                            width: 104,
                            child: AspectRatio(
                              aspectRatio: 0.70,
                              child: Container(
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(14),
                                  border: Border.all(
                                      color: Colors.white.withOpacity(0.12)),
                                  boxShadow: [
                                    BoxShadow(
                                      color: Colors.black.withOpacity(0.45),
                                      blurRadius: 16,
                                      offset: const Offset(0, 6),
                                    ),
                                  ],
                                ),
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(13),
                                  child: _item.posterUrl.isNotEmpty
                                      ? Image.network(
                                          _item.posterUrl,
                                          fit: BoxFit.cover,
                                          cacheWidth: 360,
                                          errorBuilder: (_, __, ___) =>
                                              Container(
                                                  color: XcomixTheme.panel),
                                        )
                                      : Container(color: XcomixTheme.panel),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _item.title,
                                  style: const TextStyle(
                                    color: XcomixTheme.text,
                                    fontSize: 21,
                                    fontWeight: FontWeight.w800,
                                    height: 1.15,
                                  ),
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  _item.metaLine,
                                  style: const TextStyle(
                                    color: XcomixTheme.violet,
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                if (_item.genres.isNotEmpty) ...[
                                  const SizedBox(height: 10),
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 6,
                                    children: [
                                      for (final g in _item.genres.take(5))
                                        InkWell(
                                          onTap: () => _openGenre(g),
                                          borderRadius:
                                              BorderRadius.circular(999),
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 9, vertical: 4),
                                            decoration: BoxDecoration(
                                              color: Colors.white
                                                  .withOpacity(0.06),
                                              borderRadius:
                                                  BorderRadius.circular(999),
                                              border: Border.all(
                                                  color:
                                                      XcomixTheme.glassBorder),
                                            ),
                                            child: Text(
                                              g,
                                              style: const TextStyle(
                                                color: XcomixTheme.dimText,
                                                fontSize: 11,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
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
                    ),
                    const SizedBox(height: 18),
                    FadeSlideIn(
                      index: 1,
                      child: ListenableBuilder(
                        listenable: MovieLibrary.instance,
                        builder: (_, __) {
                          final lib = MovieLibrary.instance;
                          final saved = lib.isWatchlisted(_item.id);
                          final hist = lib.historyFor(_item.id);
                          final statusLabel = saved
                              ? movieStatusLabel(lib.statusFor(_item.id))
                              : 'Status';
                          final playSeason = hist?.season ?? _selectedSeason;
                          final playEp = hist?.episode ??
                              (allSeasonEps.isNotEmpty
                                  ? allSeasonEps.first.episode
                                  : 1);
                          final playLabel = _item.isSeries
                              ? (hist != null
                                  ? 'Resume ${hist.epBadge}'
                                  : 'Watch S${_selectedSeason.toString().padLeft(2, '0')}E01')
                              : (hist != null ? 'Watch Again' : 'Start watching');
                          final watchedTotal = lib.watchedCountFor(_item.id);
                          final epTotal = _item.episodes.length;

                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: FilledButton.icon(
                                      onPressed: () => _watch(
                                        season: playSeason,
                                        episode: playEp,
                                        serverName: hist?.serverName,
                                      ),
                                      style: FilledButton.styleFrom(
                                        backgroundColor: XcomixTheme.violet,
                                        foregroundColor:
                                            const Color(0xFF0B0D1A),
                                        padding: const EdgeInsets.symmetric(
                                            vertical: 14, horizontal: 8),
                                        shape: RoundedRectangleBorder(
                                          borderRadius:
                                              BorderRadius.circular(14),
                                        ),
                                      ),
                                      icon: const Icon(
                                          Icons.play_arrow_rounded),
                                      label: FittedBox(
                                        fit: BoxFit.scaleDown,
                                        child: Text(
                                          playLabel,
                                          maxLines: 1,
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w800,
                                            fontSize: 14,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  OutlinedButton(
                                    onPressed: () async {
                                      final added =
                                          await lib.toggleWatchlist(_item);
                                      if (!context.mounted) return;
                                      ScaffoldMessenger.of(context)
                                          .showSnackBar(
                                        SnackBar(
                                          content: Text(added
                                              ? 'Added to your watchlist'
                                              : 'Removed from your watchlist'),
                                        ),
                                      );
                                    },
                                    style: OutlinedButton.styleFrom(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 12, vertical: 14),
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(14),
                                      ),
                                    ),
                                    child: Icon(
                                      saved
                                          ? Icons.bookmark
                                          : Icons.bookmark_border,
                                      size: 19,
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  OutlinedButton.icon(
                                    onPressed: _pickStatusSheet,
                                    icon: Icon(
                                      saved
                                          ? movieWatchStatusIcon(
                                              lib.statusFor(_item.id))
                                          : Icons.playlist_add_outlined,
                                      size: 18,
                                    ),
                                    label: Text(statusLabel),
                                    style: OutlinedButton.styleFrom(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 10, vertical: 14),
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(14),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 10),
                              Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                children: [
                                  ActionChip(
                                    avatar: const Icon(Icons.dns_outlined,
                                        size: 15, color: XcomixTheme.violet),
                                    label: const Text('Watch options'),
                                    onPressed: () => _pickQuickServerAndPlay(
                                      season: playSeason,
                                      episode: playEp,
                                    ),
                                  ),
                                  if (_item.trailerYoutubeId.isNotEmpty)
                                    ActionChip(
                                      avatar: const Icon(
                                          Icons.smart_display_outlined,
                                          size: 16,
                                          color: XcomixTheme.violet),
                                      label: const Text('Watch Trailer'),
                                      onPressed: () => _openTrailerSheet(
                                          _item.trailerYoutubeId),
                                    ),
                                  if (hist != null &&
                                      hist.serverName.isNotEmpty)
                                    Chip(
                                      avatar: const Icon(Icons.history_rounded,
                                          size: 14, color: XcomixTheme.dimText),
                                      label: Text('Last: ${hist.serverName}'),
                                      visualDensity: VisualDensity.compact,
                                    ),
                                ],
                              ),
                              ListenableBuilder(
                                listenable: MovieAvailabilityChecker.instance,
                                builder: (_, __) {
                                  final langs = MovieAvailabilityChecker
                                      .instance
                                      .verifiedLanguagesFor(
                                          _item.id, playSeason, playEp);
                                  final hdCheck = MovieAvailabilityChecker
                                      .instance
                                      .resultFor(_item.id, playSeason, playEp,
                                          'hdplay4u');
                                  if (langs.isNotEmpty) {
                                    return Padding(
                                      padding: const EdgeInsets.only(top: 10),
                                      child: Wrap(
                                        spacing: 6,
                                        runSpacing: 6,
                                        children: [
                                          for (final l in langs)
                                            ActionChip(
                                              avatar: const Icon(
                                                  Icons.graphic_eq_rounded,
                                                  size: 14,
                                                  color: Color(0xFF3FBF7F)),
                                              label: Text(l.name),
                                              visualDensity:
                                                  VisualDensity.compact,
                                              onPressed: () => _watch(
                                                season: playSeason,
                                                episode: playEp,
                                                serverName:
                                                    'HDPlay4u (4KHDHub)',
                                                langCode: l.code,
                                              ),
                                            ),
                                        ],
                                      ),
                                    );
                                  }
                                  if (hdCheck?.isConfirmedMissing == true) {
                                    return const Padding(
                                      padding: EdgeInsets.only(top: 8),
                                      child: Text(
                                        'HDPlay4u doesn\'t list this title — player will auto-select a live backup server.',
                                        style: TextStyle(
                                          color: XcomixTheme.dimText,
                                          fontSize: 11.5,
                                        ),
                                      ),
                                    );
                                  }
                                  return const SizedBox.shrink();
                                },
                              ),
                              if (_item.isSeries &&
                                  epTotal > 0 &&
                                  watchedTotal > 0) ...[
                                const SizedBox(height: 12),
                                Row(
                                  children: [
                                    Expanded(
                                      child: ClipRRect(
                                        borderRadius:
                                            BorderRadius.circular(999),
                                        child: LinearProgressIndicator(
                                          value: (watchedTotal / epTotal)
                                              .clamp(0.0, 1.0),
                                          minHeight: 5,
                                          backgroundColor:
                                              Colors.white.withOpacity(0.1),
                                          color: XcomixTheme.violet,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 10),
                                    Text(
                                      '$watchedTotal / $epTotal watched',
                                      style: const TextStyle(
                                        color: XcomixTheme.dimText,
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ],
                          );
                        },
                      ),
                    ),
                    if (_item.description.isNotEmpty) ...[
                      _sectionHeader('Synopsis'),
                      FadeSlideIn(
                        index: 2,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _item.description,
                              maxLines: _expandSynopsis ? null : 4,
                              overflow: _expandSynopsis
                                  ? TextOverflow.visible
                                  : TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Color(0xFFC9CEDE),
                                fontSize: 14,
                                height: 1.5,
                              ),
                            ),
                            if (_item.description.length > 200)
                              TextButton(
                                onPressed: () => setState(
                                    () => _expandSynopsis = !_expandSynopsis),
                                style: TextButton.styleFrom(
                                  padding: EdgeInsets.zero,
                                  minimumSize: const Size(0, 30),
                                  foregroundColor: XcomixTheme.violet,
                                ),
                                child: Text(
                                    _expandSynopsis ? 'Show less' : 'Read more'),
                              ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 18),
                    FadeSlideIn(
                      index: 3,
                      child: _infoGrid(_item),
                    ),
                    if (_item.cast.isNotEmpty) ...[
                      _sectionHeader('Cast'),
                      _castSlider(_item),
                    ],
                    if (_item.isSeries) ...[
                      _sectionHeader(
                        'Episodes (${allSeasonEps.length})',
                        trailing: allSeasonEps.length > 1
                            ? TextButton.icon(
                                onPressed: () => setState(
                                    () => _newestFirst = !_newestFirst),
                                icon: Icon(
                                  _newestFirst
                                      ? Icons.arrow_downward_rounded
                                      : Icons.arrow_upward_rounded,
                                  size: 16,
                                ),
                                label: Text(_newestFirst ? 'Newest' : 'Oldest'),
                              )
                            : null,
                      ),
                      if (seasons.length > 1) ...[
                        SizedBox(
                          height: 40,
                          child: ListView.separated(
                            scrollDirection: Axis.horizontal,
                            itemCount: seasons.length,
                            separatorBuilder: (_, __) =>
                                const SizedBox(width: 8),
                            itemBuilder: (_, i) {
                              final s = seasons[i];
                              return NeonPill(
                                label: 'Season $s',
                                selected: s == _selectedSeason,
                                onTap: () =>
                                    setState(() => _selectedSeason = s),
                              );
                            },
                          ),
                        ),
                        const SizedBox(height: 10),
                      ],
                      if (allSeasonEps.length > 6) ...[
                        TextField(
                          controller: _epSearch,
                          onChanged: (v) => setState(() => _epQuery = v),
                          decoration: InputDecoration(
                            hintText: 'Filter episodes by title or number…',
                            prefixIcon: const Icon(Icons.search, size: 18),
                            suffixIcon: _epQuery.isNotEmpty
                                ? IconButton(
                                    icon: const Icon(Icons.clear, size: 18),
                                    onPressed: () {
                                      _epSearch.clear();
                                      setState(() => _epQuery = '');
                                    },
                                  )
                                : null,
                            filled: true,
                            fillColor: Colors.white.withOpacity(0.05),
                            contentPadding: const EdgeInsets.symmetric(
                                horizontal: 14, vertical: 10),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: const BorderSide(
                                  color: XcomixTheme.glassBorder),
                            ),
                          ),
                        ),
                        const SizedBox(height: 10),
                      ],
                      if (_loading && allSeasonEps.isEmpty)
                        Column(
                          children: [
                            for (var i = 0; i < 4; i++)
                              const Padding(
                                padding: EdgeInsets.only(bottom: 10),
                                child: ShimmerBox(
                                    width: double.infinity,
                                    height: 70,
                                    radius: 14),
                              ),
                          ],
                        )
                      else if (eps.isEmpty)
                        const Text(
                          'No matching episodes found.',
                          style: TextStyle(color: XcomixTheme.dimText),
                        )
                      else
                        ListenableBuilder(
                          listenable: MovieLibrary.instance,
                          builder: (_, __) => Column(
                            children: [
                              for (final ep in eps)
                                _episodeRow(
                                  ep,
                                  MovieLibrary.instance.isEpisodeWatched(
                                      _item.id, ep.season, ep.episode),
                                ),
                            ],
                          ),
                        ),
                    ],
                    if (_similar.isNotEmpty) ...[
                      _sectionHeader('More Like This'),
                      SizedBox(
                        height: 230,
                        child: ListView.separated(
                          scrollDirection: Axis.horizontal,
                          itemCount: _similar.length,
                          separatorBuilder: (_, __) =>
                              const SizedBox(width: 12),
                          itemBuilder: (_, i) {
                            final sim = _similar[i];
                            return PressScale(
                              child: InkWell(
                                borderRadius: BorderRadius.circular(14),
                                onTap: () => Navigator.of(context).push(
                                  MaterialPageRoute(
                                    builder: (_) =>
                                        MovieDetailScreen(item: sim),
                                  ),
                                ),
                                child: SizedBox(
                                  width: 118,
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      AspectRatio(
                                        aspectRatio: 0.68,
                                        child: Container(
                                          decoration: BoxDecoration(
                                            borderRadius:
                                                BorderRadius.circular(14),
                                            border: Border.all(
                                              color: Colors.white
                                                  .withOpacity(0.10),
                                            ),
                                          ),
                                          child: ClipRRect(
                                            borderRadius:
                                                BorderRadius.circular(13),
                                            child: sim.posterUrl.isNotEmpty
                                                ? Image.network(
                                                    sim.posterUrl,
                                                    fit: BoxFit.cover,
                                                    cacheWidth: 360,
                                                    errorBuilder:
                                                        (_, __, ___) =>
                                                            Container(
                                                      color: XcomixTheme.panel,
                                                    ),
                                                  )
                                                : Container(
                                                    color: XcomixTheme.panel,
                                                  ),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 6),
                                      Text(
                                        sim.title,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          color: XcomixTheme.text,
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w700,
                                          height: 1.2,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                    const SizedBox(height: 24),
                    CommentsWidget(
                      mangaId: 'movie:${_item.id}',
                      emptyHint:
                          'Be the first to share your thoughts on this title.',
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
}
