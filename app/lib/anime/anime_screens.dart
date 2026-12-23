// Anime Home / Browse / Search / Library (v1.9.2+).
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../fx.dart';
import '../novels/media_switcher.dart';
import '../search_ui.dart';
import '../store.dart';
import '../theme.dart';
import '../widgets.dart' show AuthForm;
import 'anime_api.dart';
import 'anime_detail.dart';
import 'anime_extensions.dart';
import 'anime_library.dart';
import 'anime_models.dart';
import 'anime_player.dart';
import 'anime_widgets.dart';

void openAnimeDetail(BuildContext context, AnimeTitle anime) {
  Navigator.of(context)
      .push(MaterialPageRoute(builder: (_) => AnimeDetailScreen(anime: anime)));
}

// ---------------- Home ----------------

class AnimeHomeScreen extends StatefulWidget {
  final VoidCallback? onGoBrowse;

  /// Golden/test injection.
  final bool loadRemote;
  const AnimeHomeScreen({super.key, this.onGoBrowse, this.loadRemote = true});

  @override
  State<AnimeHomeScreen> createState() => _AnimeHomeScreenState();
}

class _AnimeHomeScreenState extends State<AnimeHomeScreen> {
  final _scroll = ScrollController();
  final _heroController = PageController(viewportFraction: 1.0);
  int _heroIndex = 0;
  Timer? _heroTimer;

  List<AnimeTitle> _trending = const [];
  List<AnimeTitle> _airing = const [];
  List<AnimeTitle> _seasonal = const [];
  List<AnimeTitle> _movies = const [];
  List<AnimeTitle> _top = const [];
  List<AnimeGenreItem> _genres = const [];
  List<AiringItem> _schedule = const [];
  List<AiringItem> _recentEpisodes = const [];
  List<Map<String, dynamic>> _upcomingRaw = const [];
  DateTime _scheduleDay = DateTime.now();
  bool _loading = true;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    TabScrollTop.register(0, _scroll);
    unawaited(AnimeLibrary.instance.ensureLoaded());
    unawaited(AnimeExtensionManager.instance.ensureLoaded());
    if (widget.loadRemote) {
      unawaited(_load());
      _startHeroAutoScroll();
    } else {
      _loading = false;
      _trending = _airing = _seasonal = _movies = _top = const [];
    }
  }

  void _startHeroAutoScroll() {
    _heroTimer?.cancel();
    _heroTimer = Timer.periodic(const Duration(seconds: 6), (_) {
      if (!mounted || !_heroController.hasClients) return;
      final count = _spotlightItems.length;
      if (count <= 1) return;
      final next = (_heroIndex + 1) % count;
      _heroController.animateToPage(
        next,
        duration: const Duration(milliseconds: 500),
        curve: Curves.easeOutCubic,
      );
    });
  }

  @override
  void dispose() {
    _heroTimer?.cancel();
    _heroController.dispose();
    TabScrollTop.unregister(0, _scroll);
    _scroll.dispose();
    super.dispose();
  }

  List<AnimeTitle> get _spotlightItems {
    final pool = _trending.isNotEmpty
        ? _trending
        : (_airing.isNotEmpty ? _airing : _seasonal);
    return pool.take(6).toList();
  }

  Future<void> _load() async {
    final api = AnimeApi.instance;

    // 1. Paint cached rails immediately on cold start.
    if (_trending.isEmpty && _seasonal.isEmpty && _top.isEmpty) {
      final cached = await api.cachedHome();
      if (!mounted) return;
      final ch = cached.home;
      if (ch.trending.isNotEmpty ||
          ch.seasonal.isNotEmpty ||
          ch.airing.isNotEmpty ||
          cached.top.isNotEmpty) {
        setState(() {
          if (ch.trending.isNotEmpty) _trending = ch.trending;
          if (ch.airing.isNotEmpty) {
            _airing = ch.airing;
          } else if (ch.latest.isNotEmpty) {
            _airing = ch.latest;
          }
          if (ch.seasonal.isNotEmpty) _seasonal = ch.seasonal;
          if (ch.movies.isNotEmpty) _movies = ch.movies;
          if (ch.genres.isNotEmpty) _genres = ch.genres;
          if (ch.upcomingRaw.isNotEmpty) {
            _upcomingRaw = ch.upcomingRaw;
            _schedule = ch.scheduleForDay(_scheduleDay);
          }
          final cachedRecent = ch.recentEpisodes(limit: 12);
          if (cachedRecent.isNotEmpty) _recentEpisodes = cachedRecent;
          if (cached.top.isNotEmpty) _top = cached.top;
          _loading = false;
          _failed = false;
        });
      }
    }

    // 2. Fetch combined home rails in a single batched GraphQL query.
    final homeResFuture = api.home();
    final topFuture = api.topRated().catchError((_) => AnimePage.empty);
    final homeRes = await homeResFuture;
    final topPage = await topFuture;
    if (!mounted) return;

    if (homeRes.ok && homeRes.data != null) {
      final data = homeRes.data!;
      final daySchedule = data.scheduleForDay(_scheduleDay);
      final nextTrending =
          data.trending.where((a) => a.isReleasedAndPlayable).toList();
      final nextAiring =
          data.airing.where((a) => a.isReleasedAndPlayable).toList();
      final nextSeasonal =
          data.seasonal.where((a) => a.isReleasedAndPlayable).toList();
      final nextMovies =
          data.movies.where((a) => a.isReleasedAndPlayable).toList();
      final nextTop =
          topPage.items.where((a) => a.isReleasedAndPlayable).toList();
      final nextPopular =
          data.popular.where((a) => a.isReleasedAndPlayable).toList();

      setState(() {
        if (nextTrending.isNotEmpty) _trending = nextTrending;
        if (nextAiring.isNotEmpty) {
          _airing = nextAiring;
        } else if (_airing.isEmpty && nextSeasonal.isNotEmpty) {
          _airing = nextSeasonal;
        }
        if (nextSeasonal.isNotEmpty) {
          _seasonal = nextSeasonal;
        } else if (_seasonal.isEmpty && nextPopular.isNotEmpty) {
          _seasonal = nextPopular;
        }
        if (nextMovies.isNotEmpty) _movies = nextMovies;
        if (data.genres.isNotEmpty) _genres = data.genres;
        if (data.upcomingRaw.isNotEmpty) {
          _upcomingRaw = data.upcomingRaw;
          _schedule = daySchedule;
        }
        final freshRecent = data.recentEpisodes(limit: 12);
        if (freshRecent.isNotEmpty) _recentEpisodes = freshRecent;
        if (nextTop.isNotEmpty) {
          _top = nextTop;
        } else if (_top.isEmpty && nextPopular.isNotEmpty) {
          _top = nextPopular;
        }
        _loading = false;
        _failed = _trending.isEmpty &&
            _airing.isEmpty &&
            _seasonal.isEmpty &&
            _top.isEmpty;
      });
      if (_genres.isEmpty) {
        final fbGenres = await api
            .genresCatalog()
            .catchError((_) => const <AnimeGenreItem>[]);
        if (mounted && fbGenres.isNotEmpty) {
          setState(() => _genres = fbGenres);
        }
      }
      if (_schedule.isEmpty) {
        final fallbackSched = await api.scheduleForDay(_scheduleDay);
        if (mounted && fallbackSched.isNotEmpty) {
          setState(() => _schedule = fallbackSched);
        }
      }
    } else {
      // 3. Individual rail fallback if batched query partially failed.
      final results = await Future.wait([
        api.trending(),
        api.seasonal(),
        api.scheduleForDay(_scheduleDay),
        api.browse(status: 'RELEASING', sort: 'POPULARITY_DESC'),
        api.browse(
          format: 'MOVIE',
          status: 'FINISHED',
          sort: 'POPULARITY_DESC',
        ),
        api.genresCatalog().catchError((_) => const <AnimeGenreItem>[]),
      ]);
      if (!mounted) return;
      final nextTrending = (results[0] as AnimePage)
          .items
          .where((a) => a.isReleasedAndPlayable)
          .toList();
      final nextSeasonal = (results[1] as AnimePage)
          .items
          .where((a) => a.isReleasedAndPlayable)
          .toList();
      final nextTop =
          topPage.items.where((a) => a.isReleasedAndPlayable).toList();
      final nextSchedule = results[2] as List<AiringItem>;
      final nextAiring = (results[3] as AnimePage)
          .items
          .where((a) => a.isReleasedAndPlayable)
          .toList();
      final nextMovies = (results[4] as AnimePage)
          .items
          .where((a) => a.isReleasedAndPlayable)
          .toList();
      final nextGenres = results[5] as List<AnimeGenreItem>;
      setState(() {
        if (nextTrending.isNotEmpty) _trending = nextTrending;
        if (nextSeasonal.isNotEmpty) _seasonal = nextSeasonal;
        if (nextTop.isNotEmpty) _top = nextTop;
        if (nextSchedule.isNotEmpty) _schedule = nextSchedule;
        if (nextAiring.isNotEmpty) _airing = nextAiring;
        if (nextMovies.isNotEmpty) _movies = nextMovies;
        if (nextGenres.isNotEmpty) _genres = nextGenres;
        _loading = false;
        _failed = _trending.isEmpty &&
            _airing.isEmpty &&
            _seasonal.isEmpty &&
            _top.isEmpty;
      });
    }

    if (_failed) {
      await Future<void>.delayed(const Duration(seconds: 6));
      if (mounted && _failed) unawaited(_load());
    }
  }

  Future<void> _loadSchedule(DateTime day) async {
    setState(() => _scheduleDay = day);
    if (_upcomingRaw.isNotEmpty) {
      final localDay = parseScheduleForDayList(_upcomingRaw, day);
      if (localDay.isNotEmpty) {
        setState(() => _schedule = localDay);
        return;
      }
    }
    final items = await AnimeApi.instance.scheduleForDay(day);
    if (mounted) setState(() => _schedule = items);
  }

  String _formatResumeClock(int sec) {
    if (sec <= 0) return '';
    final m = sec ~/ 60;
    final s = sec % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  void _resumeHistoryEntry(BuildContext context, AnimeHistoryEntry h) {
    final epNum = h.episodeNumber ?? 1;
    final alId = h.title.rawAnilistId ?? h.title.id;
    final ep = AnimeEpisode(
      number: epNum,
      title: 'Episode $epNum',
      youtubeId: h.youtubeId,
      thumbnail:
          h.title.bannerUrl.isNotEmpty ? h.title.bannerUrl : h.title.coverUrl,
      site: h.title.studio.isNotEmpty ? h.title.studio : 'Aniyomi',
      kind: kVideoEpisode,
      sourceId: h.title.sourceId,
      watchId: 'aniyomi:${h.title.id}:$epNum',
      anilistId: alId,
      audioTracks: [h.audio == 'dub' ? 'dub' : 'sub'],
    );
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => AnimePlayerScreen(
        anime: h.title,
        episodes: [ep],
        preferredAudio: h.audio == 'dub' ? 'dub' : 'sub',
        loadFullEpisodes: true,
      ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    const accent = XcomixTheme.violet;
    final spotlights = _spotlightItems;
    const trendingTitle = 'Trending now';
    const airingTitle = 'Currently airing';
    const seasonalTitle = 'This season';
    const moviesTitle = 'Top movies';
    const topTitle = 'Top rated';
    return RefreshIndicator(
      color: accent,
      onRefresh: _load,
      child: ListView(
        controller: _scroll,
        cacheExtent: 900,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.only(bottom: 16 + kFloatingNavClearance),
        children: [
          if (spotlights.isNotEmpty) _spotlightCarousel(context, spotlights),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 12, 16, 2),
            child: MediaSwitcher(),
          ),
          _continueWatchingRail(context),
          if (_loading) ...[
            const AnimeRailShimmer(title: trendingTitle),
            const AnimeRailShimmer(title: airingTitle),
            const AnimeRailShimmer(title: seasonalTitle),
          ] else if (_failed)
            AnimeEmpty(
              title: 'Anime could not load',
              message:
                  'Check your connection and try again. Your watchlist and history are safe in Library.',
              onRetry: () {
                setState(() => _loading = true);
                unawaited(_load());
              },
            )
          else ...[
            _newReleasesGrid(context),
            AnimeRail(
              title: trendingTitle,
              items: _trending,
              onTap: (a) => openAnimeDetail(context, a),
              onSeeAll: () =>
                  _seeAll(context, trendingTitle, sort: 'TRENDING_DESC'),
            ),
            if (_airing.isNotEmpty)
              AnimeRail(
                title: airingTitle,
                items: _airing,
                onTap: (a) => openAnimeDetail(context, a),
                onSeeAll: () => _seeAll(
                  context,
                  airingTitle,
                  status: 'RELEASING',
                  sort: 'POPULARITY_DESC',
                ),
              ),
            AnimeRail(
              title: seasonalTitle,
              items: _seasonal,
              onTap: (a) => openAnimeDetail(context, a),
              onSeeAll: () {
                final (season, year) = AnimeApi.currentAnimeSeason();
                _seeAll(context, seasonalTitle, season: season, year: year);
              },
            ),
            if (_genres.isNotEmpty) _genresRail(context),
            if (_movies.isNotEmpty)
              AnimeRail(
                title: moviesTitle,
                items: _movies,
                onTap: (a) => openAnimeDetail(context, a),
                onSeeAll: () => _seeAll(context, moviesTitle,
                    format: 'MOVIE', sort: 'POPULARITY_DESC'),
              ),
            AnimeRail(
              title: topTitle,
              items: _top,
              onTap: (a) => openAnimeDetail(context, a),
              onSeeAll: () => _seeAll(context, topTitle, sort: 'SCORE_DESC'),
            ),
            _watchlistRail(context),
            _scheduleSection(context, accent),
          ],
        ],
      ),
    );
  }

  Widget _continueWatchingRail(BuildContext context) {
    const accent = XcomixTheme.violet;
    return ListenableBuilder(
      listenable: AnimeLibrary.instance,
      builder: (context, _) {
        final history = AnimeLibrary.instance.history
            .where((h) => !h.title.isAdult)
            .toList();
        if (history.isEmpty) return const SizedBox.shrink();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            animeSectionHeader('Continue watching'),
            SizedBox(
              height: 174,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                itemCount: history.length,
                separatorBuilder: (_, __) => const SizedBox(width: 12),
                itemBuilder: (_, i) {
                  final h = history[i];
                  final a = h.title;
                  final thumb =
                      a.bannerUrl.isNotEmpty ? a.bannerUrl : a.coverUrl;
                  final epLabel = h.episodeNumber != null
                      ? 'EP ${h.episodeNumber}'
                      : 'RESUME';
                  final clock = _formatResumeClock(h.positionSec);
                  final estTotalSec = (a.durationMin ?? 24) * 60;
                  final progress = estTotalSec > 0
                      ? (h.positionSec / estTotalSec).clamp(0.04, 1.0)
                      : 0.08;
                  return SizedBox(
                    width: 224,
                    child: PressScale(
                      child: InkWell(
                        onTap: () => _resumeHistoryEntry(context, h),
                        onLongPress: () => openAnimeDetail(context, a),
                        borderRadius: BorderRadius.circular(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            AspectRatio(
                              aspectRatio: 16 / 9,
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(14),
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    AnimeCover(url: thumb, title: a.title),
                                    const DecoratedBox(
                                      decoration: BoxDecoration(
                                        gradient: LinearGradient(
                                          begin: Alignment.topCenter,
                                          end: Alignment.bottomCenter,
                                          colors: [
                                            Color(0x22000000),
                                            Color(0xCC070812),
                                          ],
                                        ),
                                      ),
                                    ),
                                    const Center(
                                      child: Icon(
                                        Icons.play_circle_fill_rounded,
                                        color: Colors.white,
                                        size: 38,
                                      ),
                                    ),
                                    Positioned(
                                      left: 8,
                                      top: 8,
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 6, vertical: 2),
                                        decoration: BoxDecoration(
                                          color: Colors.black.withOpacity(0.68),
                                          borderRadius:
                                              BorderRadius.circular(6),
                                        ),
                                        child: Text(
                                          h.audio.toUpperCase(),
                                          style: TextStyle(
                                            color: accent,
                                            fontSize: 9.5,
                                            fontWeight: FontWeight.w800,
                                          ),
                                        ),
                                      ),
                                    ),
                                    Positioned(
                                      left: 8,
                                      bottom: 10,
                                      child: Text(
                                        clock.isNotEmpty
                                            ? '$epLabel · $clock'
                                            : epLabel,
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 11,
                                          fontWeight: FontWeight.w800,
                                        ),
                                      ),
                                    ),
                                    Positioned(
                                      left: 0,
                                      right: 0,
                                      bottom: 0,
                                      child: LinearProgressIndicator(
                                        value: progress,
                                        minHeight: 3,
                                        backgroundColor: Colors.white24,
                                        color: accent,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              a.title,
                              maxLines: 1,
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
                    ),
                  );
                },
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _genresRail(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        animeSectionHeader('Explore genres'),
        SizedBox(
          height: 40,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: _genres.length,
            separatorBuilder: (_, __) => const SizedBox(width: 8),
            itemBuilder: (_, i) {
              final g = _genres[i];
              return ActionChip(
                label: Text(g.name),
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => Scaffold(
                    backgroundColor: XcomixTheme.background,
                    appBar: AppBar(
                      backgroundColor: Colors.transparent,
                      elevation: 0,
                      title: Text(g.name, style: XcomixTheme.titleMedium),
                    ),
                    body: AuroraBackground(
                      child: AnimeBrowseScreen(initialGenres: {g.name}),
                    ),
                  ),
                )),
                backgroundColor: Colors.white.withOpacity(0.06),
                side: const BorderSide(color: XcomixTheme.glassBorder),
              );
            },
          ),
        ),
      ],
    );
  }

  void _seeAll(
    BuildContext context,
    String title, {
    String sort = 'POPULARITY_DESC',
    String? season,
    int? year,
    String? format,
    String? status,
  }) {
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => Scaffold(
        backgroundColor: XcomixTheme.background,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          elevation: 0,
          title: Text(title, style: XcomixTheme.titleMedium),
        ),
        body: AuroraBackground(
          child: AnimeBrowseScreen(
            initialSort: sort,
            initialSeason: season,
            initialYear: year,
            initialFormat: format,
            initialStatus: status,
          ),
        ),
      ),
    ));
  }

  Widget _watchlistRail(BuildContext context) {
    return ListenableBuilder(
      listenable: AnimeLibrary.instance,
      builder: (context, _) {
        final entries = AnimeLibrary.instance.entries
            .where((e) =>
                !e.title.isAdult &&
                (e.status == 'watching' || e.status == 'plan'))
            .toList();
        if (entries.isEmpty) return const SizedBox.shrink();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            animeSectionHeader('Your watchlist'),
            SizedBox(
              height: 248,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                itemCount: entries.length,
                separatorBuilder: (_, __) => const SizedBox(width: 12),
                itemBuilder: (_, i) => AnimeCard(
                  anime: entries[i].title,
                  status: entries[i].status,
                  onTap: () => openAnimeDetail(context, entries[i].title),
                  onLongPress: () async {
                    final picked = await showWatchStatusPicker(context,
                        anime: entries[i].title,
                        currentStatus: entries[i].status,
                        bookmarked: true);
                    await applyWatchStatusPick(entries[i].title, picked);
                  },
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  String _relativeAiredAgo(DateTime airedAt) {
    final diff = DateTime.now().difference(airedAt);
    if (diff.inMinutes < 2) return 'Just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    if (diff.inDays < 7) return '${diff.inDays}d ago';
    return '${(diff.inDays / 7).floor()}w ago';
  }

  void _openRecentEpisode(BuildContext context, AiringItem item) {
    final a = item.title;
    final epNum = item.episode;
    final alId = a.rawAnilistId ?? a.id;
    final ep = AnimeEpisode(
      number: epNum,
      title: 'Episode $epNum',
      thumbnail: a.bannerUrl.isNotEmpty ? a.bannerUrl : a.coverUrl,
      site: a.studio.isNotEmpty ? a.studio : 'Aniyomi',
      kind: kVideoEpisode,
      sourceId: a.sourceId,
      watchId: 'aniyomi:${a.id}:$epNum',
      anilistId: alId,
      audioTracks: const ['sub'],
    );
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => AnimePlayerScreen(
        anime: a,
        episodes: [ep],
        preferredAudio: 'sub',
        loadFullEpisodes: true,
      ),
    ));
  }

  Widget _newReleasesGrid(BuildContext context) {
    const accent = XcomixTheme.violet;
    final (season, year) = AnimeApi.currentAnimeSeason();
    final recentEps = _recentEpisodes;
    if (recentEps.isNotEmpty) {
      final shown = recentEps.take(8).toList();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 18, 12, 10),
            child: Row(
              children: [
                const Expanded(
                  child: Text('New episodes', style: XcomixTheme.titleMedium),
                ),
                TextButton(
                  onPressed: () => _seeAll(
                    context,
                    'New releases',
                    season: season,
                    year: year,
                    status: 'RELEASING',
                    sort: 'START_DATE_DESC',
                  ),
                  child: const Text('See all'),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              padding: EdgeInsets.zero,
              itemCount: shown.length,
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 2,
                mainAxisSpacing: 12,
                crossAxisSpacing: 12,
                childAspectRatio: 1.32,
              ),
              itemBuilder: (_, i) {
                final item = shown[i];
                final a = item.title;
                final thumb = a.bannerUrl.isNotEmpty ? a.bannerUrl : a.coverUrl;
                final ago = _relativeAiredAgo(item.airingAt);
                return PressScale(
                  child: InkWell(
                    onTap: () => _openRecentEpisode(context, item),
                    onLongPress: () => openAnimeDetail(context, a),
                    borderRadius: BorderRadius.circular(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(14),
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                AnimeCover(url: thumb, title: a.title),
                                const DecoratedBox(
                                  decoration: BoxDecoration(
                                    gradient: LinearGradient(
                                      begin: Alignment.topCenter,
                                      end: Alignment.bottomCenter,
                                      colors: [
                                        Color(0x22000000),
                                        Color(0xC8070812),
                                      ],
                                    ),
                                  ),
                                ),
                                const Center(
                                  child: Icon(
                                    Icons.play_circle_fill_rounded,
                                    color: Colors.white,
                                    size: 32,
                                  ),
                                ),
                                Positioned(
                                  left: 7,
                                  top: 7,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 6, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: accent,
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: Text(
                                      'EP ${item.episode}',
                                      style: const TextStyle(
                                        color: Color(0xFF0B0D1A),
                                        fontSize: 9.5,
                                        fontWeight: FontWeight.w900,
                                      ),
                                    ),
                                  ),
                                ),
                                Positioned(
                                  right: 7,
                                  top: 7,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 6, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: Colors.black.withOpacity(0.68),
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: Text(
                                      ago,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 9.5,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 5),
                        Text(
                          a.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: XcomixTheme.text,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      );
    }

    // Fallback grid must not repeat the Currently airing / This
    // season rails above it (v1.9.8).
    final seen = <String>{
      for (final item in [..._airing, ..._seasonal]) item.id,
    };
    final combined = <AnimeTitle>[];
    for (final item in [..._trending, ..._movies, ..._top]) {
      if (seen.add(item.id)) combined.add(item);
      if (combined.length >= 9) break;
    }
    if (combined.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 18, 12, 10),
          child: Row(
            children: [
              const Expanded(
                child: Text('New releases', style: XcomixTheme.titleMedium),
              ),
              TextButton(
                onPressed: () => _seeAll(
                  context,
                  'New releases',
                  season: season,
                  year: year,
                  status: 'RELEASING',
                  sort: 'POPULARITY_DESC',
                ),
                child: const Text('See all'),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            padding: EdgeInsets.zero,
            itemCount: combined.length,
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 3,
              mainAxisSpacing: 12,
              crossAxisSpacing: 10,
              childAspectRatio: 0.52,
            ),
            itemBuilder: (_, i) => AnimeCard(
              anime: combined[i],
              width: double.infinity,
              onTap: () => openAnimeDetail(context, combined[i]),
            ),
          ),
        ),
      ],
    );
  }

  Widget _spotlightCarousel(BuildContext context, List<AnimeTitle> items) {
    const accent = XcomixTheme.violet;
    return RepaintBoundary(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 2),
        child: Column(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(22),
              child: AspectRatio(
                aspectRatio: 16 / 10.2,
                child: PageView.builder(
                  controller: _heroController,
                  itemCount: items.length,
                  onPageChanged: (i) => setState(() => _heroIndex = i),
                  itemBuilder: (_, i) =>
                      _spotlightSlide(context, items[i], i + 1),
                ),
              ),
            ),
            if (items.length > 1) ...[
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (var i = 0; i < items.length; i++)
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 220),
                      margin: const EdgeInsets.symmetric(horizontal: 3),
                      height: 5,
                      width: i == _heroIndex ? 20 : 6,
                      decoration: BoxDecoration(
                        color: i == _heroIndex
                            ? accent
                            : Colors.white.withOpacity(0.24),
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _spotlightSlide(BuildContext context, AnimeTitle a, int rank) {
    const accent = XcomixTheme.violet;
    return InkWell(
      onTap: () => openAnimeDetail(context, a),
      child: Stack(
        fit: StackFit.expand,
        children: [
          AnimeCover(
            url: a.bannerUrl.isNotEmpty ? a.bannerUrl : a.coverUrl,
            title: '',
          ),
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0x22070812), Color(0xF0070812)],
                stops: [0.22, 1.0],
              ),
            ),
          ),
          Positioned(
            left: 14,
            top: 12,
            child: Row(
              children: [
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: accent,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    '#$rank TRENDING',
                    style: const TextStyle(
                      color: Color(0xFF0B0D1A),
                      fontSize: 10,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 0.7,
                    ),
                  ),
                ),
                if (a.score != null) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                    decoration: BoxDecoration(
                      color: Colors.black.withOpacity(0.62),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.star_rounded,
                            color: Color(0xFFE3B341), size: 12),
                        const SizedBox(width: 2),
                        Text(
                          (a.score! / 10).toStringAsFixed(1),
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
          Positioned(
            left: 14,
            right: 14,
            bottom: 12,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  a.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 21,
                    fontWeight: FontWeight.w800,
                    height: 1.12,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  [
                    if (a.format.isNotEmpty) a.format.replaceAll('_', ' '),
                    if (a.seasonYear != null) '${a.seasonYear}',
                    if (a.episodes != null) '${a.episodes} eps',
                    ...a.genres.take(2),
                  ].join('  ·  '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: accent,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (a.description.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    a.description,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Colors.white.withOpacity(0.76),
                      fontSize: 11.5,
                      height: 1.25,
                    ),
                  ),
                ],
                const SizedBox(height: 9),
                Row(
                  children: [
                    ElevatedButton.icon(
                      onPressed: () => openAnimeDetail(context, a),
                      icon: const Icon(Icons.play_arrow_rounded, size: 18),
                      label: const Text('Watch Now'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: accent,
                        foregroundColor: const Color(0xFF0B0D1A),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 14, vertical: 7),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        textStyle: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    ListenableBuilder(
                      listenable: AnimeLibrary.instance,
                      builder: (context, _) {
                        final saved = AnimeLibrary.instance.isWatchlisted(a.id);
                        return OutlinedButton.icon(
                          onPressed: () async {
                            await AnimeLibrary.instance.toggleWatchlist(a);
                          },
                          icon: Icon(
                            saved
                                ? Icons.bookmark_rounded
                                : Icons.bookmark_border_rounded,
                            size: 16,
                          ),
                          label: Text(saved ? 'Saved' : 'Watchlist'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.white,
                            side: BorderSide(
                                color: Colors.white.withOpacity(0.32)),
                            backgroundColor: Colors.black.withOpacity(0.35),
                            padding: const EdgeInsets.symmetric(
                                horizontal: 11, vertical: 7),
                            minimumSize: Size.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            textStyle: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _relativeAirLabel(DateTime airingAt) {
    final diff = airingAt.difference(DateTime.now());
    if (diff.isNegative) {
      final ago = diff.abs();
      if (ago.inMinutes < 60) return 'Aired ${ago.inMinutes}m ago';
      return 'Aired ${ago.inHours}h ago';
    }
    if (diff.inMinutes < 60) return 'In ${diff.inMinutes}m';
    if (diff.inHours < 24) {
      final m = diff.inMinutes % 60;
      return 'In ${diff.inHours}h ${m}m';
    }
    return 'In ${diff.inDays}d';
  }

  Widget _scheduleSection(BuildContext context, Color accent) {
    const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    final today = DateTime.now();
    final monday = today.subtract(Duration(days: today.weekday - 1));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        animeSectionHeader('Airing schedule'),
        SizedBox(
          height: 44,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: 7,
            separatorBuilder: (_, __) => const SizedBox(width: 8),
            itemBuilder: (_, i) {
              final day = monday.add(Duration(days: i));
              final selected = day.day == _scheduleDay.day &&
                  day.month == _scheduleDay.month;
              final isToday = day.day == today.day && day.month == today.month;
              return ChoiceChip(
                label: Text(
                  isToday ? 'Today · ${day.day}' : '${days[i]} ${day.day}',
                ),
                selected: selected,
                selectedColor: accent.withOpacity(0.25),
                labelStyle: TextStyle(
                  color: selected ? accent : XcomixTheme.text,
                  fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                  fontSize: 12,
                ),
                onSelected: (_) => unawaited(_loadSchedule(day)),
              );
            },
          ),
        ),
        const SizedBox(height: 8),
        if (_schedule.isEmpty)
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Text('No schedule available for this day yet.',
                style: TextStyle(color: XcomixTheme.dimText, fontSize: 13)),
          )
        else
          for (final item in _schedule.take(12))
            ListTile(
              leading: SizedBox(
                width: 46,
                child: AspectRatio(
                  aspectRatio: 0.72,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: AnimeCover(
                        url: item.title.coverUrl, title: item.title.title),
                  ),
                ),
              ),
              title: Text(
                item.title.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    color: XcomixTheme.text, fontWeight: FontWeight.w700),
              ),
              subtitle: Text(
                'EP ${item.episode} · '
                '${item.airingAt.hour.toString().padLeft(2, '0')}:'
                '${item.airingAt.minute.toString().padLeft(2, '0')} · '
                '${_relativeAirLabel(item.airingAt)}',
                style:
                    const TextStyle(color: XcomixTheme.dimText, fontSize: 12),
              ),
              trailing: const Icon(Icons.chevron_right_rounded,
                  color: XcomixTheme.dimText, size: 18),
              onTap: () => openAnimeDetail(context, item.title),
            ),
      ],
    );
  }
}

// ---------------- Browse / Search ----------------

const kAnimeGenres = [
  'Action',
  'Adventure',
  'Comedy',
  'Drama',
  'Fantasy',
  'Horror',
  'Mecha',
  'Music',
  'Mystery',
  'Psychological',
  'Romance',
  'Sci-Fi',
  'Slice of Life',
  'Sports',
  'Supernatural',
  'Thriller',
];

/// Committed anime filter facets (v1.9.3 parity with manga browse):
/// multi-genre include/exclude, sort, format, season, year, status.
typedef AnimeFilterResult = ({
  Set<String> included,
  Set<String> excluded,
  String sort,
  String? format,
  String? season,
  int? year,
  String? status,
});

int animeFilterCount(AnimeFilterResult f) =>
    f.included.length +
    f.excluded.length +
    (f.sort == 'POPULARITY_DESC' ? 0 : 1) +
    (f.format == null ? 0 : 1) +
    (f.season == null ? 0 : 1) +
    (f.year == null ? 0 : 1) +
    (f.status == null ? 0 : 1);

/// Filter sheet: three-state genre chips (tap include, again
/// exclude, again clear — same idiom as manga browse) plus sort /
/// format / season / year / status. Staged; Apply commits.
Future<AnimeFilterResult?> showAnimeFilterSheet(
    BuildContext context, AnimeFilterResult current) {
  return showModalBottomSheet<AnimeFilterResult>(
    context: context,
    isScrollControlled: true,
    backgroundColor: XcomixTheme.background2,
    shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
    builder: (_) => _AnimeFilterSheet(current: current),
  );
}

class _AnimeFilterSheet extends StatefulWidget {
  final AnimeFilterResult current;
  const _AnimeFilterSheet({required this.current});
  @override
  State<_AnimeFilterSheet> createState() => _AnimeFilterSheetState();
}

class _AnimeFilterSheetState extends State<_AnimeFilterSheet> {
  late final Set<String> _included = Set.of(widget.current.included);
  late final Set<String> _excluded = Set.of(widget.current.excluded);
  late String _sort = widget.current.sort;
  late String? _format = widget.current.format;
  late String? _season = widget.current.season;
  late int? _year = widget.current.year;
  late String? _status = widget.current.status;

  int get _stagedCount => animeFilterCount((
        included: _included,
        excluded: _excluded,
        sort: _sort,
        format: _format,
        season: _season,
        year: _year,
        status: _status,
      ));

  void _cycleGenre(String genre) {
    setState(() {
      if (_included.contains(genre)) {
        _included.remove(genre);
        _excluded.add(genre);
      } else if (_excluded.contains(genre)) {
        _excluded.remove(genre);
      } else {
        _included.add(genre);
      }
    });
  }

  Widget _label(String text) => Padding(
        padding: const EdgeInsets.only(top: 18, bottom: 8),
        child: Text(text,
            style: const TextStyle(
                color: XcomixTheme.dimText,
                fontSize: 12,
                fontWeight: FontWeight.w800,
                letterSpacing: 1.2)),
      );

  Widget _choiceRow<T>(List<(T, String)> options, T selected,
      ValueChanged<T> onPick, Color accent) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final (value, label) in options)
          ChoiceChip(
            label: Text(label),
            selected: value == selected,
            selectedColor: accent.withOpacity(0.25),
            onSelected: (_) => setState(() => onPick(value)),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    const accent = XcomixTheme.violet;
    const genreList = kAnimeGenres;
    final years = [for (var y = DateTime.now().year; y >= 1990; y--) y];
    return SafeArea(
      key: const Key('anime-filter-sheet'),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        child: ConstrainedBox(
          constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.88),
          child: SingleChildScrollView(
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
                Row(
                  children: [
                    const Expanded(
                        child: Text('Filters', style: XcomixTheme.titleMedium)),
                    TextButton(
                      onPressed: () => setState(() {
                        _included.clear();
                        _excluded.clear();
                        _sort = 'POPULARITY_DESC';
                        _format = null;
                        _season = null;
                        _year = null;
                        _status = null;
                      }),
                      child: const Text('Clear all'),
                    ),
                  ],
                ),
                _label('GENRES'),
                const Text(
                  'Tap a genre to include it, again to exclude it, '
                  'again to clear it.',
                  style: TextStyle(color: XcomixTheme.dimText, fontSize: 12),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final g in genreList) _genreChip(g, accent),
                  ],
                ),
                _label('SORT BY'),
                _choiceRow<String>(
                  [
                    for (final e in kAnimeSortOptions.entries) (e.key, e.value),
                  ],
                  _sort,
                  (v) => _sort = v,
                  accent,
                ),
                _label('FORMAT'),
                _choiceRow<String?>(
                  const [
                    (null, 'Any'),
                    ('TV', 'TV'),
                    ('MOVIE', 'Movie'),
                    ('OVA', 'OVA'),
                    ('ONA', 'ONA'),
                    ('SPECIAL', 'Special'),
                  ],
                  _format,
                  (v) => _format = v,
                  accent,
                ),
                _label('SEASON'),
                _choiceRow<String?>(
                  const [
                    (null, 'Any'),
                    ('WINTER', 'Winter'),
                    ('SPRING', 'Spring'),
                    ('SUMMER', 'Summer'),
                    ('FALL', 'Fall'),
                  ],
                  _season,
                  (v) => _season = v,
                  accent,
                ),
                _label('STATUS'),
                _choiceRow<String?>(
                  const [
                    (null, 'Any'),
                    ('RELEASING', 'Airing'),
                    ('FINISHED', 'Finished'),
                  ],
                  _status,
                  (v) => _status = v,
                  accent,
                ),
                _label('YEAR'),
                SizedBox(
                  height: 40,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: years.length + 1,
                    separatorBuilder: (_, __) => const SizedBox(width: 8),
                    itemBuilder: (_, i) {
                      if (i == 0) {
                        return ChoiceChip(
                          label: const Text('Any'),
                          selected: _year == null,
                          selectedColor: accent.withOpacity(0.25),
                          onSelected: (_) => setState(() => _year = null),
                        );
                      }
                      final y = years[i - 1];
                      return ChoiceChip(
                        label: Text('$y'),
                        selected: _year == y,
                        selectedColor: accent.withOpacity(0.25),
                        onSelected: (_) => setState(() => _year = y),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 20),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: () => Navigator.of(context).pop((
                      included: _included,
                      excluded: _excluded,
                      sort: _sort,
                      format: _format,
                      season: _season,
                      year: _year,
                      status: _status,
                    )),
                    style: FilledButton.styleFrom(
                      backgroundColor: accent,
                      foregroundColor: const Color(0xFF0B0D1A),
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14)),
                    ),
                    child: Text(
                      _stagedCount == 0
                          ? 'Apply filters'
                          : 'Apply filters ($_stagedCount)',
                      style: const TextStyle(fontWeight: FontWeight.w800),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _genreChip(String genre, Color accent) {
    final included = _included.contains(genre);
    final excluded = _excluded.contains(genre);
    return InkWell(
      key: ValueKey('anime-genre-$genre'),
      onTap: () => _cycleGenre(genre),
      borderRadius: BorderRadius.circular(999),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: included
              ? accent.withOpacity(0.22)
              : excluded
                  ? XcomixTheme.crimson.withOpacity(0.18)
                  : Colors.white.withOpacity(0.06),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: included
                ? accent
                : excluded
                    ? XcomixTheme.crimson
                    : XcomixTheme.glassBorder,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (included || excluded) ...[
              Icon(included ? Icons.add : Icons.remove,
                  size: 14, color: included ? accent : XcomixTheme.crimson),
              const SizedBox(width: 4),
            ],
            Text(
              genre,
              style: TextStyle(
                color: included
                    ? accent
                    : excluded
                        ? XcomixTheme.crimson
                        : XcomixTheme.text,
                fontSize: 13,
                fontWeight: FontWeight.w700,
                decoration: excluded ? TextDecoration.lineThrough : null,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class AnimeBrowseScreen extends StatefulWidget {
  final bool loadRemote;
  final List<AnimeTitle>? itemsOverride;
  final String initialSort;
  final String? initialSeason;
  final int? initialYear;
  final String? initialFormat;
  final String? initialStatus;
  final Set<String> initialGenres;
  const AnimeBrowseScreen({
    super.key,
    this.loadRemote = true,
    this.itemsOverride,
    this.initialSort = 'POPULARITY_DESC',
    this.initialSeason,
    this.initialYear,
    this.initialFormat,
    this.initialStatus,
    this.initialGenres = const {},
  });

  @override
  State<AnimeBrowseScreen> createState() => _AnimeBrowseScreenState();
}

class _AnimeBrowseScreenState extends State<AnimeBrowseScreen> {
  final _scroll = ScrollController();
  List<AnimeTitle> _items = const [];
  int _page = 1;
  bool _hasNext = false;
  bool _loading = true;
  bool _loadingMore = false;
  late AnimeFilterResult _filters;

  @override
  void initState() {
    super.initState();
    _filters = (
      included: Set.of(widget.initialGenres),
      excluded: <String>{},
      sort: widget.initialSort,
      format: widget.initialFormat,
      season: widget.initialSeason,
      year: widget.initialYear,
      status: widget.initialStatus,
    );
    TabScrollTop.register(1, _scroll);
    _scroll.addListener(_onScroll);
    if (widget.itemsOverride != null) {
      _items = widget.itemsOverride!;
      _loading = false;
    } else if (widget.loadRemote) {
      unawaited(_load(reset: true));
    } else {
      _loading = false;
    }
  }

  @override
  void dispose() {
    TabScrollTop.unregister(1, _scroll);
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_scroll.position.pixels > _scroll.position.maxScrollExtent - 600 &&
        _hasNext &&
        !_loadingMore) {
      unawaited(_load(reset: false));
    }
  }

  Future<void> _load({required bool reset}) async {
    if (reset) {
      setState(() {
        _loading = true;
        _page = 1;
      });
    } else {
      setState(() => _loadingMore = true);
    }
    final result = await AnimeApi.instance.browse(
      page: reset ? 1 : _page + 1,
      genresIn: _filters.included,
      genresOut: _filters.excluded,
      format: _filters.format,
      season: _filters.season,
      year: _filters.year,
      status: _filters.status,
      sort: _filters.sort,
    );
    if (!mounted) return;
    setState(() {
      if (reset) {
        _items = result.items;
        _page = 1;
      } else if (result.items.isNotEmpty) {
        final seen = _items.map((e) => e.id).toSet();
        _items = [
          ..._items,
          ...result.items.where((e) => seen.add(e.id)),
        ];
        _page++;
      }
      _hasNext = result.hasNext;
      _loading = false;
      _loadingMore = false;
    });
  }

  Future<void> _openFilters() async {
    final picked = await showAnimeFilterSheet(context, _filters);
    if (picked == null || !mounted) return;
    setState(() => _filters = picked);
    unawaited(_load(reset: true));
  }

  @override
  Widget build(BuildContext context) {
    const accent = XcomixTheme.violet;
    final count = animeFilterCount(_filters);
    return Column(
      children: [
        SizedBox(
          height: 50,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
            children: [
              ActionChip(
                key: const Key('anime-browse-filters'),
                label: Text(count == 0 ? 'Filters' : 'Filters ($count)'),
                avatar: const Icon(Icons.tune, size: 15),
                onPressed: _openFilters,
                backgroundColor: count == 0
                    ? Colors.white.withOpacity(0.06)
                    : accent.withOpacity(0.22),
                side: BorderSide(
                    color: count == 0 ? XcomixTheme.glassBorder : accent),
              ),
              const SizedBox(width: 8),
              ActionChip(
                label: Text(kAnimeSortOptions[_filters.sort] ?? 'Sort'),
                avatar: const Icon(Icons.sort, size: 15),
                onPressed: _openFilters,
                backgroundColor: Colors.white.withOpacity(0.06),
                side: const BorderSide(color: XcomixTheme.glassBorder),
              ),
              for (final g in _filters.included) ...[
                const SizedBox(width: 8),
                InputChip(
                  label: Text(g),
                  avatar: const Icon(Icons.add, size: 14),
                  onDeleted: () {
                    setState(() => _filters = (
                          included: {..._filters.included}..remove(g),
                          excluded: _filters.excluded,
                          sort: _filters.sort,
                          format: _filters.format,
                          season: _filters.season,
                          year: _filters.year,
                          status: _filters.status,
                        ));
                    unawaited(_load(reset: true));
                  },
                ),
              ],
              for (final g in _filters.excluded) ...[
                const SizedBox(width: 8),
                InputChip(
                  label: Text('Not $g'),
                  avatar: const Icon(Icons.remove, size: 14),
                  onDeleted: () {
                    setState(() => _filters = (
                          included: _filters.included,
                          excluded: {..._filters.excluded}..remove(g),
                          sort: _filters.sort,
                          format: _filters.format,
                          season: _filters.season,
                          year: _filters.year,
                          status: _filters.status,
                        ));
                    unawaited(_load(reset: true));
                  },
                ),
              ],
            ],
          ),
        ),
        Expanded(child: _grid(context)),
      ],
    );
  }

  Widget _grid(BuildContext context) {
    if (_loading) {
      return GridView.builder(
        padding: const EdgeInsets.all(16),
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 3,
          mainAxisSpacing: 16,
          crossAxisSpacing: 12,
          childAspectRatio: 0.52,
        ),
        itemCount: 9,
        itemBuilder: (_, __) =>
            const ShimmerBox(width: 110, height: 200, radius: 14),
      );
    }
    if (_items.isEmpty) {
      return ListView(
        children: [
          AnimeEmpty(
            title: 'Nothing found',
            message:
                'No anime matches these filters right now. Try removing a filter, or check your connection.',
            onRetry: () => unawaited(_load(reset: true)),
          ),
          if (animeFilterCount(_filters) > 0)
            Center(
              child: TextButton(
                onPressed: () {
                  setState(() => _filters = (
                        included: <String>{},
                        excluded: <String>{},
                        sort: 'POPULARITY_DESC',
                        format: null,
                        season: null,
                        year: null,
                        status: null,
                      ));
                  unawaited(_load(reset: true));
                },
                child: const Text('Clear filters'),
              ),
            ),
        ],
      );
    }
    return GridView.builder(
      controller: _scroll,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16 + kFloatingNavClearance),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        mainAxisSpacing: 16,
        crossAxisSpacing: 12,
        childAspectRatio: 0.52,
      ),
      itemCount: _items.length + (_loadingMore ? 3 : 0),
      itemBuilder: (_, i) {
        if (i >= _items.length) {
          return const ShimmerBox(width: 110, height: 200, radius: 14);
        }
        final anime = _items[i];
        return AnimeCard(
          anime: anime,
          width: double.infinity,
          onTap: () => openAnimeDetail(context, anime),
          onLongPress: () async {
            final lib = AnimeLibrary.instance;
            final picked = await showWatchStatusPicker(context,
                anime: anime,
                currentStatus: lib.statusFor(anime.id),
                bookmarked: lib.isWatchlisted(anime.id));
            final msg = await applyWatchStatusPick(anime, picked);
            if (msg != null && context.mounted) {
              ScaffoldMessenger.of(context)
                  .showSnackBar(SnackBar(content: Text(msg)));
            }
          },
        );
      },
    );
  }
}

class AnimeSearchScreen extends StatefulWidget {
  const AnimeSearchScreen({super.key});
  @override
  State<AnimeSearchScreen> createState() => _AnimeSearchScreenState();
}

class _AnimeSearchScreenState extends State<AnimeSearchScreen> {
  final _controller = TextEditingController();
  Timer? _debounce;
  List<AnimeTitle> _items = const [];
  List<String> _recent = const [];
  bool _loading = false;
  bool _searched = false;
  int _page = 1;
  bool _hasNext = false;
  final _scroll = ScrollController();
  AnimeFilterResult _filters = (
    included: <String>{},
    excluded: <String>{},
    sort: 'POPULARITY_DESC',
    format: null,
    season: null,
    year: null,
    status: null,
  );

  @override
  void initState() {
    super.initState();
    unawaited(_loadRecent());
    _scroll.addListener(() {
      if (_scroll.position.pixels > _scroll.position.maxScrollExtent - 600 &&
          _hasNext &&
          !_loading) {
        unawaited(_search(page: _page + 1));
      }
    });
  }

  Future<void> _loadRecent() async {
    final loaded = await RecentSearches.load(SearchMode.anime);
    if (mounted) setState(() => _recent = loaded);
  }

  Future<void> _saveRecent(String query) async {
    final updated = await RecentSearches.save(
      SearchMode.anime,
      query,
      current: _recent,
    );
    if (mounted) setState(() => _recent = updated);
  }

  void _clearRecent() {
    setState(() => _recent = const []);
    unawaited(RecentSearches.clear(SearchMode.anime));
  }

  void _clearSearch() {
    _debounce?.cancel();
    _controller.clear();
    setState(() {
      _items = const [];
      _loading = false;
      _searched = false;
      _page = 1;
      _hasNext = false;
    });
  }

  void _onChanged(String value) {
    _debounce?.cancel();
    if (value.trim().isEmpty) {
      setState(() {
        _items = const [];
        _loading = false;
        _searched = false;
        _page = 1;
        _hasNext = false;
      });
      return;
    }
    _debounce =
        Timer(const Duration(milliseconds: 450), () => unawaited(_search()));
  }

  void _submitSearch(String query) {
    _debounce?.cancel();
    if (query.trim().isEmpty) return;
    unawaited(_saveRecent(query));
    unawaited(_search());
  }

  void _runSuggestion(String query) {
    _controller.text = query;
    _controller.selection =
        TextSelection.fromPosition(TextPosition(offset: query.length));
    _submitSearch(query);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _search({int page = 1}) async {
    final q = _controller.text.trim();
    if (q.isEmpty) return;
    setState(() => _loading = true);
    final result = await AnimeApi.instance.browse(
      page: page,
      search: q,
      genresIn: _filters.included,
      genresOut: _filters.excluded,
      format: _filters.format,
      season: _filters.season,
      year: _filters.year,
      status: _filters.status,
      sort: _filters.sort,
    );
    if (!mounted) return;
    final filtered =
        result.items.where((a) => a.isReleasedAndPlayable).toList();
    setState(() {
      _items = page == 1 ? filtered : [..._items, ...filtered];
      _page = page;
      _hasNext = result.hasNext;
      _loading = false;
      _searched = true;
    });
    if (page == 1 && filtered.isNotEmpty) unawaited(_saveRecent(q));
  }

  Future<void> _openFilters() async {
    final picked = await showAnimeFilterSheet(context, _filters);
    if (picked == null || !mounted) return;
    setState(() => _filters = picked);
    if (_controller.text.trim().isNotEmpty) unawaited(_search());
  }

  @override
  Widget build(BuildContext context) {
    final count = animeFilterCount(_filters);
    return Scaffold(
      backgroundColor: XcomixTheme.background,
      body: AuroraBackground(
        child: Column(
          children: [
            SearchHeader(
              mode: SearchMode.anime,
              controller: _controller,
              autofocus: true,
              onChanged: _onChanged,
              onSubmitted: _submitSearch,
              onClear: _clearSearch,
              trailing: IconButton(
                key: const Key('anime-search-filters'),
                tooltip: count == 0 ? 'Filters' : 'Filters ($count)',
                icon: Badge(
                  isLabelVisible: count > 0,
                  label: Text('$count'),
                  child: const Icon(Icons.tune, color: XcomixTheme.text),
                ),
                onPressed: _openFilters,
              ),
            ),
            Expanded(
              child: _loading && _items.isEmpty
                  ? const SearchSkeletonGrid()
                  : !_searched
                      ? SearchSuggestions(
                          recent: _recent,
                          trending: SearchMode.anime.trending,
                          onTap: _runSuggestion,
                          onClearRecent: _clearRecent,
                        )
                      : _items.isEmpty
                          ? SearchEmptyState(
                              title: 'No results',
                              message:
                                  'Nothing matched that search. Try a different title or remove a filter.',
                              actionLabel: 'Retry',
                              onAction: () => unawaited(_search()),
                              secondaryLabel: 'Clear search',
                              onSecondary: _clearSearch,
                            )
                          : SearchResultsGrid(
                              controller: _scroll,
                              itemCount: _items.length,
                              trailingShimmer: _loading,
                              itemBuilder: (_, i) => AnimeCard(
                                anime: _items[i],
                                width: double.infinity,
                                onTap: () =>
                                    openAnimeDetail(context, _items[i]),
                              ),
                            ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------- Library (v1.9.3 parity) ----------------

class AnimeLibraryScreen extends StatefulWidget {
  final VoidCallback? onGoBrowse;
  const AnimeLibraryScreen({super.key, this.onGoBrowse});
  @override
  State<AnimeLibraryScreen> createState() => _AnimeLibraryScreenState();
}

class _AnimeLibraryScreenState extends State<AnimeLibraryScreen> {
  static int _lastTab = 0;
  int _tab = _lastTab; // 0 = bookmarks, 1 = history
  String _statusFilter = 'all';
  final _scroll = ScrollController();
  final _chipScroll = ScrollController();

  void _selectTab(int tab) => setState(() => _tab = _lastTab = tab);

  @override
  void initState() {
    super.initState();
    TabScrollTop.register(3, _scroll);
    unawaited(AnimeLibrary.instance.ensureLoaded());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final store = context.read<AppStore>();
      if (store.loggedIn) unawaited(store.refreshServerLibrary());
    });
  }

  @override
  void dispose() {
    TabScrollTop.unregister(3, _scroll);
    _scroll.dispose();
    _chipScroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AppStore>();
    return Column(
      children: [
        _accountCard(store),
        Expanded(
          child: RefreshIndicator(
            color: XcomixTheme.crimson,
            backgroundColor: XcomixTheme.panel,
            onRefresh: () async {
              if (store.loggedIn) {
                await store.refreshServerLibrary(force: true);
              } else {
                await AnimeLibrary.instance.ensureLoaded();
              }
            },
            child: ListenableBuilder(
              listenable: AnimeLibrary.instance,
              builder: (context, _) =>
                  _tab == 0 ? _bookmarks(context) : _history(context),
            ),
          ),
        ),
      ],
    );
  }

  /// Account header card, same design as manga/novel Library
  /// (v1.9.3): identity + stat switcher tiles. Anime has no
  /// downloads (streams only), so the fourth tile switches
  /// media back to Manga — never a dead button, never an 18+ toggle.
  Widget _accountCard(AppStore store) {
    final loggedIn = store.loggedIn;
    final username =
        '${store.user?['username'] ?? store.user?['email'] ?? 'Your library'}';
    final email = '${store.user?['email'] ?? ''}';
    final initial = username.isNotEmpty ? username[0].toUpperCase() : '?';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
      child: Entrance(
        child: Container(
          decoration: BoxDecoration(
            border: Border.all(color: Colors.white.withOpacity(0.12)),
            borderRadius: BorderRadius.circular(20),
          ),
          child: GlassPanel(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(2.5),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: XcomixTheme.crimson,
                        boxShadow: [
                          BoxShadow(
                            color: XcomixTheme.crimson.withOpacity(0.35),
                            blurRadius: 16,
                            spreadRadius: 1,
                          ),
                        ],
                      ),
                      child: CircleAvatar(
                        radius: 26,
                        backgroundColor: XcomixTheme.panel,
                        child: loggedIn
                            ? Text(initial,
                                style: const TextStyle(
                                    fontSize: 22,
                                    fontWeight: FontWeight.w800,
                                    color: XcomixTheme.crimson))
                            : const Icon(Icons.person_outline,
                                size: 28, color: XcomixTheme.dimText),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(loggedIn ? username : 'Browsing as guest',
                              style: XcomixTheme.titleMedium,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis),
                          const SizedBox(height: 2),
                          Text(
                            loggedIn
                                ? (email.isNotEmpty && email != username
                                    ? '$email · Synced'
                                    : 'Synced with your Omvera account')
                                : 'Sign in to sync across devices',
                            style: const TextStyle(
                                fontSize: 12, color: XcomixTheme.dimText),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                    if (!loggedIn)
                      SizedBox(
                        width: 104,
                        child: NeonButton(
                          label: 'Sign in',
                          onPressed: _showAuthSheet,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 14),
                ListenableBuilder(
                  listenable: AnimeLibrary.instance,
                  builder: (context, _) {
                    final lib = AnimeLibrary.instance;
                    final modeBookmarkCount =
                        lib.entries.where((e) => !e.title.isAdult).length;
                    final modeHistoryCount =
                        lib.history.where((h) => !h.title.isAdult).length;
                    return Row(
                      children: [
                        _statTile(
                            Icons.bookmark, '$modeBookmarkCount', 'Bookmarks',
                            tab: 0),
                        const SizedBox(width: 10),
                        _statTile(Icons.history, '$modeHistoryCount', 'History',
                            tab: 1),
                        const SizedBox(width: 10),
                        _statTile(Icons.bar_chart_outlined,
                            '${lib.stats.episodesWatched}', 'Stats',
                            onTap: () => _showStatsSheet(context)),
                        const SizedBox(width: 10),
                        _statTile(Icons.auto_stories, 'Manga', 'Switch',
                            onTap: () => store.setMediaMode(MediaMode.manga),
                            modeTile: true),
                      ],
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _statTile(IconData icon, String value, String label,
      {int? tab, VoidCallback? onTap, bool modeTile = false}) {
    const accent = XcomixTheme.violet;
    final selected = tab != null && _tab == tab;
    final highlighted = selected || modeTile;
    return Expanded(
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: ValueKey('anime-library-tab-$label'),
          onTap: onTap ?? (tab == null ? null : () => _selectTab(tab)),
          borderRadius: BorderRadius.circular(14),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
            decoration: BoxDecoration(
              color: selected
                  ? accent.withOpacity(0.18)
                  : Colors.white.withOpacity(0.075),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: highlighted
                    ? accent.withOpacity(selected ? 0.9 : 0.55)
                    : Colors.white.withOpacity(0.12),
                width: selected ? 1.6 : 1,
              ),
              boxShadow: selected
                  ? [BoxShadow(color: accent.withOpacity(0.35), blurRadius: 16)]
                  : null,
            ),
            child: Column(
              children: [
                Icon(icon,
                    size: 18,
                    color: highlighted ? accent : XcomixTheme.dimText),
                const SizedBox(height: 4),
                Text(value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textScaler: MediaQuery.textScalerOf(context)
                        .clamp(maxScaleFactor: 1.15),
                    style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 15,
                        color: highlighted
                            ? XcomixTheme.titleText
                            : XcomixTheme.text)),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    label,
                    style: XcomixTheme.microLabel.copyWith(
                      color: highlighted ? accent : null,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textScaler: MediaQuery.textScalerOf(context)
                        .clamp(maxScaleFactor: 1.15),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _showStatsSheet(BuildContext context) {
    final st = AnimeLibrary.instance.stats;
    Widget row(IconData icon, String label, int value) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 7),
          child: Row(
            children: [
              Icon(icon, size: 19, color: XcomixTheme.violet),
              const SizedBox(width: 12),
              Expanded(
                child: Text(label,
                    style: const TextStyle(
                        color: XcomixTheme.text,
                        fontSize: 14,
                        fontWeight: FontWeight.w600)),
              ),
              Text('$value',
                  style: const TextStyle(
                      color: XcomixTheme.text,
                      fontSize: 15,
                      fontWeight: FontWeight.w800)),
            ],
          ),
        );
    showModalBottomSheet(
      context: context,
      backgroundColor: XcomixTheme.background2,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Your anime stats', style: XcomixTheme.titleMedium),
              const SizedBox(height: 10),
              row(Icons.bookmark_outline, 'Bookmarked series', st.bookmarks),
              row(Icons.play_circle_outline, 'Watching', st.watching),
              row(Icons.schedule_outlined, 'Plan to Watch', st.plan),
              row(Icons.check_circle_outline, 'Completed', st.completed),
              row(Icons.remove_circle_outline, 'Dropped', st.dropped),
              row(Icons.history, 'Series in history', st.historySeries),
              row(Icons.movie_outlined, 'Episodes tracked', st.episodesWatched),
            ],
          ),
        ),
      ),
    );
  }

  void _showAuthSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: XcomixTheme.background2,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => Padding(
        padding:
            EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
        child: const AuthForm(),
      ),
    );
  }

  Widget _emptyWithBrowse(String title, String detail) {
    return ListView(
      controller: _scroll,
      physics: const AlwaysScrollableScrollPhysics(),
      children: [
        AnimeEmpty(title: title, message: detail),
        if (widget.onGoBrowse != null)
          Center(
            child: FilledButton.icon(
              onPressed: widget.onGoBrowse,
              icon: const Icon(Icons.grid_view, size: 16),
              label: const Text('Browse anime'),
              style: FilledButton.styleFrom(
                backgroundColor: XcomixTheme.violet,
                foregroundColor: const Color(0xFF0B0D1A),
              ),
            ),
          ),
      ],
    );
  }

  Widget _bookmarks(BuildContext context) {
    final lib = AnimeLibrary.instance;
    final entries = lib.entries.where((e) => !e.title.isAdult).toList();
    if (entries.isEmpty) {
      return _emptyWithBrowse(
        'No bookmarks yet',
        'Save anime with a watch status — Watching, Plan to Watch, '
            'Completed or Dropped — and they will live here, separate '
            'from manga and novels.',
      );
    }
    final filtered = _statusFilter == 'all'
        ? entries
        : entries.where((e) => e.status == _statusFilter).toList();
    return CustomScrollView(
      controller: _scroll,
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        SliverToBoxAdapter(child: _statusFilterRow(entries)),
        if (filtered.isEmpty)
          SliverFillRemaining(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(32, 24, 32, 32),
                child: Text(
                  'No ${watchStatusLabel(_statusFilter)} titles yet.\n'
                  'Titles you mark as ${watchStatusLabel(_statusFilter)} '
                  'will appear here.',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      fontSize: 13, color: XcomixTheme.dimText, height: 1.4),
                ),
              ),
            ),
          )
        else
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
            sliver: SliverGrid(
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3,
                mainAxisSpacing: 14,
                crossAxisSpacing: 10,
                childAspectRatio: 0.50,
              ),
              delegate: SliverChildBuilderDelegate(
                (context, i) {
                  final e = filtered[i];
                  return Stack(
                    children: [
                      AnimeCard(
                        anime: e.title,
                        width: double.infinity,
                        status: e.status,
                        onTap: () => openAnimeDetail(context, e.title),
                        onLongPress: () => _pickStatus(e.title, e.status),
                      ),
                      Positioned(
                        top: 4,
                        right: 4,
                        child: InkWell(
                          onTap: () async {
                            await lib.removeBookmark(e.title.id);
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                      content:
                                          Text('Removed from your bookmarks')));
                            }
                          },
                          borderRadius: BorderRadius.circular(12),
                          child: Container(
                            padding: const EdgeInsets.all(5),
                            decoration: BoxDecoration(
                              color: Colors.black.withOpacity(0.65),
                              shape: BoxShape.circle,
                              border: Border.all(
                                  color: Colors.white.withOpacity(0.2)),
                            ),
                            child: const Icon(Icons.close,
                                size: 13, color: Colors.white),
                          ),
                        ),
                      ),
                    ],
                  );
                },
                childCount: filtered.length,
              ),
            ),
          ),
        const SliverToBoxAdapter(
            child: SizedBox(height: kFloatingNavClearance)),
      ],
    );
  }

  Future<void> _pickStatus(AnimeTitle anime, String current) async {
    final picked = await showWatchStatusPicker(context,
        anime: anime, currentStatus: current, bookmarked: true);
    final msg = await applyWatchStatusPick(anime, picked);
    if (msg != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    }
  }

  Widget _statusFilterRow(
      List<({AnimeTitle title, String status})> modeEntries) {
    int countFor(String status) => status == 'all'
        ? modeEntries.length
        : modeEntries.where((e) => e.status == status).length;
    final filters = <(String, String)>[
      ('all', 'All'),
      for (final s in kWatchStatuses) (s, watchStatusLabel(s)),
    ];
    return SizedBox(
      height: 44,
      child: ListView.separated(
        key: const ValueKey('anime-library-status-chip-slider'),
        controller: _chipScroll,
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(16, 6, 16, 2),
        itemCount: filters.length,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (context, i) {
          final (value, label) = filters[i];
          return Builder(
            builder: (chipContext) => NeonPill(
              label: '$label (${countFor(value)})',
              selected: _statusFilter == value,
              onTap: () {
                setState(() => _statusFilter = value);
                Scrollable.ensureVisible(
                  chipContext,
                  alignment: 0.5,
                  duration: const Duration(milliseconds: 300),
                  curve: Curves.easeOutCubic,
                );
              },
            ),
          );
        },
      ),
    );
  }

  Widget _history(BuildContext context) {
    final lib = AnimeLibrary.instance;
    final history = lib.history.where((h) => !h.title.isAdult).toList();
    if (history.isEmpty) {
      return _emptyWithBrowse(
        'No watch history yet',
        'Anime you start watching will appear here with your latest '
            'episode, ready to resume.',
      );
    }
    return ListView(
      controller: _scroll,
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24 + kFloatingNavClearance),
      children: [
        Row(
          children: [
            Expanded(
              child: animeSectionHeader('History · ${history.length}'),
            ),
            TextButton(
              onPressed: () async {
                final ok = await showDialog<bool>(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    backgroundColor: XcomixTheme.background2,
                    title: const Text('Clear watch history?'),
                    content: const Text(
                        'This removes every title from your anime history. Bookmarks stay.'),
                    actions: [
                      TextButton(
                          onPressed: () => Navigator.pop(ctx, false),
                          child: const Text('Cancel')),
                      TextButton(
                          onPressed: () => Navigator.pop(ctx, true),
                          child: const Text('Clear')),
                    ],
                  ),
                );
                if (ok == true) await lib.clearHistory();
              },
              child: const Text('Clear all'),
            ),
          ],
        ),
        for (final entry in history)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Dismissible(
              key: ValueKey('anime-history-${entry.title.id}'),
              direction: DismissDirection.endToStart,
              onDismissed: (_) => unawaited(lib.removeHistory(entry.title.id)),
              background: Container(
                alignment: Alignment.centerRight,
                padding: const EdgeInsets.only(right: 20),
                decoration: BoxDecoration(
                  color: XcomixTheme.crimson.withOpacity(0.85),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: const Icon(Icons.delete_outline,
                    color: Colors.white, size: 24),
              ),
              child: GlassPanel(
                radius: 20,
                padding: const EdgeInsets.all(12),
                onTap: () => openAnimeDetail(context, entry.title),
                child: Row(
                  children: [
                    Container(
                      decoration: BoxDecoration(
                        border:
                            Border.all(color: Colors.white.withOpacity(0.10)),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(11),
                        child: SizedBox(
                          width: 54,
                          height: 81,
                          child: AnimeCover(
                              url: entry.title.coverUrl,
                              title: entry.title.title),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(entry.title.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 14.5,
                                  height: 1.25,
                                  color: XcomixTheme.titleText)),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 7, vertical: 3),
                                decoration: BoxDecoration(
                                  color: XcomixTheme.crimson,
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(
                                  entry.episodeNumber != null
                                      ? 'LAST WATCHED EP. ${entry.episodeNumber}'
                                      : 'CONTINUE WATCHING',
                                  style: const TextStyle(
                                      fontSize: 10,
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: 0.5,
                                      color: Colors.white),
                                ),
                              ),
                              if (lib.isWatchlisted(entry.title.id))
                                AnimeStatusPill(
                                    status: lib.statusFor(entry.title.id)),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 38,
                          height: 38,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: XcomixTheme.crimson,
                            boxShadow: [
                              BoxShadow(
                                color: XcomixTheme.crimson.withOpacity(0.4),
                                blurRadius: 12,
                              ),
                            ],
                          ),
                          child: const Icon(Icons.play_arrow,
                              size: 20, color: Colors.white),
                        ),
                        IconButton(
                          tooltip: 'Remove from history',
                          visualDensity: VisualDensity.compact,
                          onPressed: () =>
                              unawaited(lib.removeHistory(entry.title.id)),
                          icon: const Icon(Icons.delete_outline,
                              size: 19, color: XcomixTheme.dimText),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}
