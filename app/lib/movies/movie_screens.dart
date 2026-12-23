// Movies & TV Screens: Home, Browse, Search, Library, and Extensions manager.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../fx.dart';
import '../novels/media_switcher.dart';
import '../search_ui.dart';
import '../store.dart';
import '../theme.dart';
import '../widgets.dart' show AuthForm;
import 'movie_api.dart';
import 'movie_detail.dart';
import 'movie_library.dart';
import 'movie_models.dart';
import 'movie_player.dart';
import 'movie_sources.dart';

class _MovieStatusPill extends StatelessWidget {
  final String status;
  const _MovieStatusPill({required this.status});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: XcomixTheme.crimson,
        borderRadius: BorderRadius.circular(999),
        boxShadow: [
          BoxShadow(
            color: XcomixTheme.crimson.withOpacity(0.28),
            blurRadius: 8,
          ),
        ],
      ),
      child: Text(
        movieStatusLabel(status).toUpperCase(),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        textScaler:
            MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.15),
        style: const TextStyle(
          fontSize: 9.5,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.5,
          color: Colors.white,
        ),
      ),
    );
  }
}

Widget _movieSectionHeader(String title, [VoidCallback? onSeeAll]) {
  return Padding(
    padding: const EdgeInsets.fromLTRB(16, 20, 8, 10),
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
        if (onSeeAll != null)
          TextButton(
            onPressed: onSeeAll,
            child: const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('See all'),
                Icon(Icons.chevron_right_rounded, size: 18),
              ],
            ),
          ),
      ],
    ),
  );
}

class _MovieRailShimmer extends StatelessWidget {
  final String title;
  const _MovieRailShimmer({required this.title});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _movieSectionHeader(title),
        SizedBox(
          height: 238,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: 5,
            separatorBuilder: (_, __) => const SizedBox(width: 12),
            itemBuilder: (_, __) => const Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ShimmerBox(width: 122, height: 178, radius: 14),
                SizedBox(height: 8),
                ShimmerBox(width: 104, height: 13, radius: 6),
                SizedBox(height: 6),
                ShimmerBox(width: 58, height: 11, radius: 6),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _MovieCard extends StatelessWidget {
  final MovieItem item;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final double width;
  final String? badgeText;
  final String? status;

  const _MovieCard({
    required this.item,
    required this.onTap,
    this.onLongPress,
    this.width = 122,
    this.badgeText,
    this.status,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      child: PressScale(
        child: InkWell(
          onTap: onTap,
          onLongPress: onLongPress,
          borderRadius: BorderRadius.circular(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AspectRatio(
                aspectRatio: 0.68,
                child: Container(
                  decoration: BoxDecoration(
                    border: Border.all(color: Colors.white.withOpacity(0.10)),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(13),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        if (item.posterUrl.isNotEmpty)
                          Image.network(
                            item.posterUrl,
                            fit: BoxFit.cover,
                            cacheWidth: 360,
                            errorBuilder: (_, __, ___) =>
                                Container(color: XcomixTheme.panel),
                          )
                        else
                          Container(color: XcomixTheme.panel),
                        if (item.rating.isNotEmpty)
                          Positioned(
                            left: 6,
                            top: 6,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: Colors.black.withOpacity(0.74),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                '★ ${item.rating}',
                                style: const TextStyle(
                                  color: Color(0xFFE3B341),
                                  fontSize: 10,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                          ),
                        if (status != null)
                          Positioned(
                            left: 6,
                            bottom: 6,
                            child: _MovieStatusPill(status: status!),
                          )
                        else if (badgeText != null && badgeText!.isNotEmpty)
                          Positioned(
                            left: 6,
                            bottom: 6,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: Colors.black.withOpacity(0.80),
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(
                                  color: XcomixTheme.violet.withOpacity(0.5),
                                ),
                              ),
                              child: Text(
                                badgeText!,
                                style: const TextStyle(
                                  color: XcomixTheme.violet,
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                          ),
                        if (item.isSeries)
                          Positioned(
                            right: 6,
                            top: 6,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 5, vertical: 2),
                              decoration: BoxDecoration(
                                color: XcomixTheme.violet.withOpacity(0.9),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: const Text(
                                'TV',
                                style: TextStyle(
                                  color: Color(0xFF0B0D1A),
                                  fontSize: 9,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                item.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: XcomixTheme.text,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  height: 1.2,
                ),
              ),
              if (item.year.isNotEmpty)
                Text(
                  item.year,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: XcomixTheme.dimText,
                    fontSize: 11,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MovieListRow extends StatelessWidget {
  final MovieItem item;
  final VoidCallback onTap;
  const _MovieListRow({required this.item, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: PressScale(
        child: GlassPanel(
          radius: 14,
          padding: const EdgeInsets.all(10),
          onTap: onTap,
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: SizedBox(
                  width: 58,
                  height: 86,
                  child: item.posterUrl.isNotEmpty
                      ? Image.network(
                          item.posterUrl,
                          fit: BoxFit.cover,
                          cacheWidth: 180,
                          errorBuilder: (_, __, ___) =>
                              Container(color: XcomixTheme.panel),
                        )
                      : Container(color: XcomixTheme.panel),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: XcomixTheme.text,
                        fontSize: 14.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      item.metaLine,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: XcomixTheme.violet,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (item.description.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        item.description,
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
              const Icon(Icons.chevron_right_rounded,
                  color: XcomixTheme.dimText),
            ],
          ),
        ),
      ),
    );
  }
}

class MoviesHomeScreen extends StatefulWidget {
  final VoidCallback? onGoBrowse;
  const MoviesHomeScreen({super.key, this.onGoBrowse});

  @override
  State<MoviesHomeScreen> createState() => _MoviesHomeScreenState();
}

class _MoviesHomeScreenState extends State<MoviesHomeScreen> {
  final PageController _spotlightCtrl = PageController();
  final ScrollController _scroll = ScrollController();
  Timer? _autoSlide;
  MovieHomeData? _data;
  bool _loading = true;
  int _spotlightPage = 0;

  @override
  void initState() {
    super.initState();
    TabScrollTop.register(0, _scroll);
    unawaited(MovieLibrary.instance.ensureLoaded());
    unawaited(MovieExtensionManager.instance.ensureLoaded());
    unawaited(_load());
    _autoSlide = Timer.periodic(const Duration(seconds: 6), (_) {
      final count = _data?.spotlight.length ?? 0;
      if (!mounted || count <= 1 || !_spotlightCtrl.hasClients) return;
      final next = (_spotlightPage + 1) % count;
      _spotlightCtrl.animateToPage(
        next,
        duration: const Duration(milliseconds: 420),
        curve: Curves.easeOutCubic,
      );
    });
  }

  @override
  void dispose() {
    _autoSlide?.cancel();
    TabScrollTop.unregister(0, _scroll);
    _scroll.dispose();
    _spotlightCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final cached = await MovieApi.instance.cachedHome();
    if (cached != null && mounted) {
      setState(() {
        _data = cached;
        _loading = false;
      });
    }
    final res = await MovieApi.instance.home();
    if (!mounted) return;
    setState(() {
      if (res.data != null) _data = res.data;
      _loading = false;
    });
  }

  void _openDetail(MovieItem item) {
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => MovieDetailScreen(item: item)),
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
            title: Text(genre),
          ),
          body: AuroraBackground(
            child: MoviesBrowseScreen(initialGenre: genre),
          ),
        ),
      ),
    );
  }

  void _openCatalog(String title, String type, String catalog) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => Scaffold(
          backgroundColor: XcomixTheme.background,
          appBar: AppBar(
            backgroundColor: Colors.transparent,
            elevation: 0,
            title: Text(title),
          ),
          body: AuroraBackground(
            child: MoviesBrowseScreen(
              initialType: type,
              initialCatalog: catalog,
            ),
          ),
        ),
      ),
    );
  }

  Widget _newReleasesGrid(String title, List<MovieItem> items,
      {VoidCallback? onSeeAll}) {
    if (items.isEmpty) return const SizedBox.shrink();
    final visible = items.take(9).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _movieSectionHeader(title, onSeeAll),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            padding: EdgeInsets.zero,
            itemCount: visible.length,
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 3,
              mainAxisSpacing: 12,
              crossAxisSpacing: 10,
              childAspectRatio: 0.50,
            ),
            itemBuilder: (_, i) => _MovieCard(
              item: visible[i],
              width: double.infinity,
              badgeText: 'NEW',
              onTap: () => _openDetail(visible[i]),
            ),
          ),
        ),
      ],
    );
  }

  Widget _rail(String title, List<MovieItem> items, {VoidCallback? onSeeAll}) {
    if (items.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _movieSectionHeader(title, onSeeAll),
        SizedBox(
          height: 238,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: items.length,
            separatorBuilder: (_, __) => const SizedBox(width: 12),
            itemBuilder: (_, i) => _MovieCard(
              item: items[i],
              onTap: () => _openDetail(items[i]),
            ),
          ),
        ),
      ],
    );
  }

  String _formatResumeClock(int sec) {
    if (sec <= 0) return '';
    final h = sec ~/ 3600;
    final m = (sec % 3600) ~/ 60;
    final s = sec % 60;
    if (h > 0) {
      return '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
    }
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  Widget _continueWatchingRail() {
    const accent = XcomixTheme.violet;
    return ListenableBuilder(
      listenable: MovieLibrary.instance,
      builder: (_, __) {
        final hist = MovieLibrary.instance.history
            .where((e) => !e.item.isAdult)
            .toList();
        if (hist.isEmpty) return const SizedBox.shrink();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 18, 12, 10),
              child: Text('Continue watching', style: XcomixTheme.titleMedium),
            ),
            SizedBox(
              height: 174,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                itemCount: hist.length.clamp(0, 14),
                separatorBuilder: (_, __) => const SizedBox(width: 12),
                itemBuilder: (_, i) {
                  final entry = hist[i];
                  final item = entry.item;
                  final thumb = item.bannerUrl.isNotEmpty
                      ? item.bannerUrl
                      : item.posterUrl;
                  final epLabel = item.isSeries ? entry.epBadge : 'RESUME';
                  final clock = _formatResumeClock(entry.positionSec);
                  final progress = entry.durationSec > 0
                      ? (entry.positionSec / entry.durationSec).clamp(0.04, 1.0)
                      : 0.08;
                  return SizedBox(
                    width: 224,
                    child: PressScale(
                      child: InkWell(
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => MoviePlayerScreen(
                              item: item,
                              season: entry.season,
                              episode: entry.episode,
                              initialServerName: entry.serverName,
                            ),
                          ),
                        ),
                        onLongPress: () => _openDetail(item),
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
                                    if (thumb.isNotEmpty)
                                      Image.network(
                                        thumb,
                                        fit: BoxFit.cover,
                                        cacheWidth: 480,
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
                                          item.isSeries ? 'TV' : 'MOVIE',
                                          style: const TextStyle(
                                            color: accent,
                                            fontSize: 9.5,
                                            fontWeight: FontWeight.w800,
                                          ),
                                        ),
                                      ),
                                    ),
                                    Positioned(
                                      right: 6,
                                      top: 6,
                                      child: GestureDetector(
                                        onTap: () => MovieLibrary.instance
                                            .removeHistory(item.id),
                                        behavior: HitTestBehavior.opaque,
                                        child: Container(
                                          padding: const EdgeInsets.all(3),
                                          decoration: BoxDecoration(
                                            color:
                                                Colors.black.withOpacity(0.58),
                                            shape: BoxShape.circle,
                                          ),
                                          child: const Icon(
                                            Icons.close_rounded,
                                            color: Colors.white70,
                                            size: 13,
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
                              item.title,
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

  Widget _genreQuickChips() {
    const featured = [
      'Action',
      'Sci-Fi',
      'Thriller',
      'Horror',
      'Comedy',
      'Animation',
      'Crime',
      'Drama',
    ];
    return SizedBox(
      height: 44,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
        itemCount: featured.length,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (_, i) => NeonPill(
          label: featured[i],
          onTap: () => _openGenre(featured[i]),
        ),
      ),
    );
  }

  Widget _spotlight(List<MovieItem> items) {
    const accent = XcomixTheme.violet;
    if (items.isEmpty) return const SizedBox.shrink();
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
                  controller: _spotlightCtrl,
                  itemCount: items.length,
                  onPageChanged: (i) => setState(() => _spotlightPage = i),
                  itemBuilder: (_, i) => _spotlightSlide(items[i], i + 1),
                ),
              ),
            ),
            if (items.length > 1) ...[
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (var i = 0; i < items.length; i++)
                    GestureDetector(
                      onTap: () => _spotlightCtrl.animateToPage(
                        i,
                        duration: const Duration(milliseconds: 350),
                        curve: Curves.easeOutCubic,
                      ),
                      behavior: HitTestBehavior.opaque,
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 220),
                        margin: const EdgeInsets.symmetric(horizontal: 3),
                        width: i == _spotlightPage ? 20 : 6,
                        height: 5,
                        decoration: BoxDecoration(
                          color: i == _spotlightPage
                              ? accent
                              : Colors.white.withOpacity(0.24),
                          borderRadius: BorderRadius.circular(999),
                        ),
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

  Widget _spotlightSlide(MovieItem item, int rank) {
    const accent = XcomixTheme.violet;
    final imgUrl = item.bannerUrl.isNotEmpty ? item.bannerUrl : item.posterUrl;
    final meta = [
      item.isSeries ? 'SERIES' : 'MOVIE',
      if (item.year.isNotEmpty) item.year,
      if (item.runtime.isNotEmpty) item.runtime,
      ...item.genres.take(2),
    ].join('  ·  ');
    return InkWell(
      onTap: () => _openDetail(item),
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (imgUrl.isNotEmpty)
            Image.network(
              imgUrl,
              fit: BoxFit.cover,
              cacheWidth: 960,
              errorBuilder: (_, __, ___) => Container(color: XcomixTheme.panel),
            )
          else
            Container(color: XcomixTheme.panel),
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
                if (item.rating.isNotEmpty) ...[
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
                          item.rating,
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
                  item.title,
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
                  meta,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: accent,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (item.description.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    item.description,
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
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => MoviePlayerScreen(item: item),
                        ),
                      ),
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
                      listenable: MovieLibrary.instance,
                      builder: (_, __) {
                        final saved =
                            MovieLibrary.instance.isWatchlisted(item.id);
                        return OutlinedButton.icon(
                          onPressed: () =>
                              MovieLibrary.instance.toggleWatchlist(item),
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
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 7),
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

  @override
  Widget build(BuildContext context) {
    const accent = XcomixTheme.violet;
    final data = _data;
    if (_loading && data == null) {
      return ListView(
        padding: const EdgeInsets.only(bottom: 32 + kFloatingNavClearance),
        children: const [
          Padding(
            padding: EdgeInsets.fromLTRB(16, 10, 16, 8),
            child: ShimmerBox(width: double.infinity, height: 238, radius: 18),
          ),
          _MovieRailShimmer(title: 'New Releases'),
          _MovieRailShimmer(title: 'Popular Movies'),
          _MovieRailShimmer(title: 'Popular TV Series'),
        ],
      );
    }
    if (data == null || data.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.movie_filter_outlined,
                size: 42, color: XcomixTheme.dimText),
            const SizedBox(height: 10),
            const Text(
              'Could not load movies',
              style: XcomixTheme.titleMedium,
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: () {
                setState(() => _loading = true);
                unawaited(_load());
              },
              icon: const Icon(Icons.refresh),
              label: const Text('Retry'),
            ),
          ],
        ),
      );
    }

    return RefreshIndicator(
      color: accent,
      onRefresh: _load,
      child: ListView(
        controller: _scroll,
        cacheExtent: 900,
        padding: const EdgeInsets.only(bottom: 32 + kFloatingNavClearance),
        children: [
          FadeSlideIn(index: 0, child: _spotlight(data.spotlight)),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 12, 16, 2),
            child: MediaSwitcher(),
          ),
          FadeSlideIn(index: 1, child: _genreQuickChips()),
          FadeSlideIn(index: 2, child: _continueWatchingRail()),
          FadeSlideIn(
            index: 4,
            child: _newReleasesGrid(
              'New Releases',
              data.newMovies,
              onSeeAll: () => _openCatalog('New Releases', 'movie', 'year'),
            ),
          ),
          FadeSlideIn(
            index: 5,
            child: _rail('Popular Movies', data.popularMovies,
                onSeeAll: widget.onGoBrowse),
          ),
          _rail('Popular TV Series', data.popularSeries,
              onSeeAll: () =>
                  _openCatalog('Popular TV Series', 'series', 'top')),
          _rail('Top Rated', data.topRatedMovies,
              onSeeAll: () =>
                  _openCatalog('Top Rated Movies', 'movie', 'imdbRating')),
          _rail('New TV Series', data.newSeries,
              onSeeAll: () => _openCatalog('New TV Series', 'series', 'year')),
          _rail('Action Hits', data.actionMovies,
              onSeeAll: () => _openGenre('Action')),
          _rail('Sci-Fi Picks', data.sciFiMovies,
              onSeeAll: () => _openGenre('Sci-Fi')),
          _rail('Thrillers', data.thrillerMovies,
              onSeeAll: () => _openGenre('Thriller')),
          _rail('Comedy', data.comedyMovies,
              onSeeAll: () => _openGenre('Comedy')),
          _rail('Animation', data.animationMovies,
              onSeeAll: () => _openGenre('Animation')),
        ],
      ),
    );
  }
}

class MoviesBrowseScreen extends StatefulWidget {
  final String initialType;
  final String? initialGenre;
  final String initialCatalog;
  const MoviesBrowseScreen({
    super.key,
    this.initialType = 'movie',
    this.initialGenre,
    this.initialCatalog = 'top',
  });

  @override
  State<MoviesBrowseScreen> createState() => _MoviesBrowseScreenState();
}

class _MoviesBrowseScreenState extends State<MoviesBrowseScreen> {
  final ScrollController _scroll = ScrollController();
  late String _type;
  String? _genre;
  late String _catalog; // 'top' | 'imdbRating' | 'year'
  double _minRating = 0;
  bool _listView = false;
  List<MovieItem> _items = const [];
  bool _loading = true;
  bool _loadingMore = false;

  @override
  void initState() {
    super.initState();
    _type = widget.initialType;
    _genre = widget.initialGenre;
    _catalog = widget.initialCatalog;
    TabScrollTop.register(1, _scroll);
    _scroll.addListener(_onScroll);
    unawaited(_load(reset: true));
  }

  @override
  void dispose() {
    TabScrollTop.unregister(1, _scroll);
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_scroll.position.pixels > _scroll.position.maxScrollExtent - 360 &&
        !_loadingMore) {
      unawaited(_load(reset: false));
    }
  }

  Future<void> _load({required bool reset}) async {
    if (reset) {
      setState(() => _loading = true);
    } else {
      setState(() => _loadingMore = true);
    }
    final next = await MovieApi.instance.browse(
      type: _type,
      genre: _genre,
      catalog: _catalog,
      skip: reset ? 0 : _items.length,
    );
    if (!mounted) return;
    setState(() {
      if (reset) {
        _items = next;
      } else {
        final seen = _items.map((e) => e.id).toSet();
        _items = [..._items, ...next.where((e) => seen.add(e.id))];
      }
      _loading = false;
      _loadingMore = false;
    });
  }

  List<MovieItem> get _filteredItems {
    if (_minRating <= 0) return _items;
    return _items
        .where((m) => (double.tryParse(m.rating) ?? 0) >= _minRating)
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    const accent = XcomixTheme.violet;
    const genres = kMovieGenres;
    final visible = _filteredItems;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 10, 6),
          child: Row(
            children: [
              NeonPill(
                label: 'Movies',
                selected: _type == 'movie',
                onTap: () {
                  if (_type == 'movie') return;
                  setState(() => _type = 'movie');
                  unawaited(_load(reset: true));
                },
              ),
              const SizedBox(width: 8),
              NeonPill(
                label: 'TV Series',
                selected: _type == 'series',
                onTap: () {
                  if (_type == 'series') return;
                  setState(() => _type = 'series');
                  unawaited(_load(reset: true));
                },
              ),
              const Spacer(),
              IconButton(
                tooltip: _listView ? 'Grid view' : 'List view',
                icon: Icon(
                  _listView ? Icons.grid_view_rounded : Icons.view_list_rounded,
                  color: accent,
                ),
                onPressed: () => setState(() => _listView = !_listView),
              ),
            ],
          ),
        ),
        SizedBox(
          height: 38,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            children: [
              for (final s in const [
                ('top', 'Popular'),
                ('imdbRating', 'Top Rated'),
                ('year', 'Newest'),
              ])
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: NeonPill(
                    label: s.$2,
                    selected: _catalog == s.$1,
                    onTap: () {
                      if (_catalog == s.$1) return;
                      setState(() => _catalog = s.$1);
                      unawaited(_load(reset: true));
                    },
                  ),
                ),
              for (final r in const [
                (0.0, 'Any ★'),
                (7.0, '7+ ★'),
                (8.0, '8+ ★'),
              ])
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: NeonPill(
                    label: r.$2,
                    selected: _minRating == r.$1,
                    onTap: () => setState(() => _minRating = r.$1),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        SizedBox(
          height: 38,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            children: [
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: NeonPill(
                  label: 'All',
                  selected: _genre == null,
                  onTap: () {
                    setState(() => _genre = null);
                    unawaited(_load(reset: true));
                  },
                ),
              ),
              for (final g in genres)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: NeonPill(
                    label: g,
                    selected: _genre == g,
                    onTap: () {
                      setState(() => _genre = g);
                      unawaited(_load(reset: true));
                    },
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 6),
        Expanded(
          child: _loading
              ? GridView.builder(
                  padding: const EdgeInsets.fromLTRB(
                      16, 8, 16, 32 + kFloatingNavClearance),
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3,
                    crossAxisSpacing: 12,
                    mainAxisSpacing: 16,
                    childAspectRatio: 0.52,
                  ),
                  itemCount: 12,
                  itemBuilder: (_, __) => const ShimmerCard(),
                )
              : RefreshIndicator(
                  onRefresh: () => _load(reset: true),
                  child: visible.isEmpty
                      ? ListView(
                          children: const [
                            SizedBox(height: 80),
                            Center(
                              child: Text(
                                'No titles match these filters.',
                                style: TextStyle(color: XcomixTheme.dimText),
                              ),
                            ),
                          ],
                        )
                      : _listView
                          ? ListView.builder(
                              controller: _scroll,
                              padding: const EdgeInsets.fromLTRB(
                                  16, 8, 16, 32 + kFloatingNavClearance),
                              itemCount:
                                  visible.length + (_loadingMore ? 1 : 0),
                              itemBuilder: (_, i) {
                                if (i >= visible.length) {
                                  return const Padding(
                                    padding: EdgeInsets.all(16),
                                    child: Center(
                                      child: CircularProgressIndicator(
                                          color: XcomixTheme.violet),
                                    ),
                                  );
                                }
                                final item = visible[i];
                                return _MovieListRow(
                                  item: item,
                                  onTap: () => Navigator.of(context).push(
                                    MaterialPageRoute(
                                      builder: (_) =>
                                          MovieDetailScreen(item: item),
                                    ),
                                  ),
                                );
                              },
                            )
                          : GridView.builder(
                              controller: _scroll,
                              padding: const EdgeInsets.fromLTRB(
                                  16, 8, 16, 32 + kFloatingNavClearance),
                              gridDelegate:
                                  const SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: 3,
                                crossAxisSpacing: 12,
                                mainAxisSpacing: 16,
                                childAspectRatio: 0.52,
                              ),
                              itemCount: visible.length,
                              itemBuilder: (_, i) => _MovieCard(
                                item: visible[i],
                                width: double.infinity,
                                onTap: () => Navigator.of(context).push(
                                  MaterialPageRoute(
                                    builder: (_) =>
                                        MovieDetailScreen(item: visible[i]),
                                  ),
                                ),
                              ),
                            ),
                ),
        ),
      ],
    );
  }
}

class MoviesSearchScreen extends StatefulWidget {
  const MoviesSearchScreen({super.key});

  @override
  State<MoviesSearchScreen> createState() => _MoviesSearchScreenState();
}

class _MoviesSearchScreenState extends State<MoviesSearchScreen> {
  final TextEditingController _ctrl = TextEditingController();
  Timer? _debounce;
  List<MovieItem> _results = const [];
  List<String> _recent = const [];
  bool _loading = false;
  bool _searched = false;
  String _type = 'all';

  @override
  void initState() {
    super.initState();
    unawaited(_loadRecent());
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _ctrl.dispose();
    super.dispose();
  }

  // Recent searches use the shared per-mode store; SearchMode.movies
  // keeps the pre-existing preferences key, so history carries over.
  Future<void> _loadRecent() async {
    final loaded = await RecentSearches.load(SearchMode.movies);
    if (mounted) setState(() => _recent = loaded);
  }

  Future<void> _saveRecent(String q) async {
    final updated = await RecentSearches.save(
      SearchMode.movies,
      q,
      current: _recent,
    );
    if (mounted) setState(() => _recent = updated);
  }

  void _clearRecent() {
    setState(() => _recent = const []);
    unawaited(RecentSearches.clear(SearchMode.movies));
  }

  void _clearSearch() {
    _debounce?.cancel();
    _ctrl.clear();
    setState(() {
      _results = const [];
      _loading = false;
      _searched = false;
    });
  }

  void _submitSearch(String query) {
    _debounce?.cancel();
    unawaited(_search(query));
  }

  void _onChanged(String v) {
    _debounce?.cancel();
    if (v.trim().isEmpty) {
      setState(() {
        _results = const [];
        _loading = false;
        _searched = false;
      });
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 350), () {
      if (mounted) unawaited(_search(v, saveHistory: false));
    });
  }

  Future<void> _search(String q, {bool saveHistory = true}) async {
    final trimmed = q.trim();
    if (trimmed.isEmpty) {
      setState(() => _results = const []);
      return;
    }
    setState(() => _loading = true);
    if (saveHistory) unawaited(_saveRecent(trimmed));
    final res = await MovieApi.instance.search(
      trimmed,
      type: _type,
    );
    if (!mounted) return;
    setState(() {
      _results = res;
      _loading = false;
      _searched = true;
    });
    // Debounced searches save only once they succeed with results,
    // so partial prefixes never spam the recent list.
    if (!saveHistory && res.isNotEmpty) unawaited(_saveRecent(trimmed));
  }

  void _runChip(String q) {
    _ctrl.text = q;
    _ctrl.selection =
        TextSelection.fromPosition(TextPosition(offset: q.length));
    unawaited(_search(q));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: XcomixTheme.background,
      body: AuroraBackground(
        child: Column(
          children: [
            SearchHeader(
              mode: SearchMode.movies,
              controller: _ctrl,
              autofocus: true,
              onChanged: _onChanged,
              onSubmitted: _submitSearch,
              onClear: _clearSearch,
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
              child: Row(
                children: [
                  for (final entry in const [
                    ('all', 'All'),
                    ('movie', 'Movies'),
                    ('series', 'TV Series'),
                  ])
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: NeonPill(
                        label: entry.$2,
                        selected: _type == entry.$1,
                        onTap: () {
                          setState(() => _type = entry.$1);
                          if (_ctrl.text.trim().isNotEmpty) {
                            unawaited(_search(_ctrl.text));
                          }
                        },
                      ),
                    ),
                ],
              ),
            ),
            Expanded(
              child: _loading
                  ? const SearchSkeletonGrid()
                  : !_searched
                      ? SearchSuggestions(
                          recent: _recent,
                          trending: SearchMode.movies.trending,
                          onTap: _runChip,
                          onClearRecent: _clearRecent,
                        )
                      : _results.isEmpty
                          ? SearchEmptyState(
                              title: 'No results',
                              message:
                                  'Nothing matched that search. Try a different title, or switch the type above.',
                              actionLabel: 'Clear search',
                              onAction: _clearSearch,
                              secondaryLabel: 'Retry',
                              onSecondary: () => unawaited(_search(_ctrl.text)),
                            )
                          : SearchResultsGrid(
                              itemCount: _results.length,
                              itemBuilder: (_, i) => _MovieCard(
                                item: _results[i],
                                width: double.infinity,
                                onTap: () => Navigator.of(context).push(
                                  MaterialPageRoute(
                                    builder: (_) =>
                                        MovieDetailScreen(item: _results[i]),
                                  ),
                                ),
                              ),
                            ),
            ),
          ],
        ),
      ),
    );
  }
}

class MoviesLibraryScreen extends StatefulWidget {
  final VoidCallback? onGoBrowse;
  const MoviesLibraryScreen({super.key, this.onGoBrowse});

  @override
  State<MoviesLibraryScreen> createState() => _MoviesLibraryScreenState();
}

class _MoviesLibraryScreenState extends State<MoviesLibraryScreen> {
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
    unawaited(MovieLibrary.instance.ensureLoaded());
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
                await MovieLibrary.instance.ensureLoaded();
              }
            },
            child: ListenableBuilder(
              listenable: MovieLibrary.instance,
              builder: (context, _) =>
                  _tab == 0 ? _bookmarks(context) : _history(context),
            ),
          ),
        ),
      ],
    );
  }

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
                            ? Text(
                                initial,
                                style: const TextStyle(
                                  fontSize: 22,
                                  fontWeight: FontWeight.w800,
                                  color: XcomixTheme.crimson,
                                ),
                              )
                            : const Icon(Icons.person_outline,
                                size: 28, color: XcomixTheme.dimText),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            loggedIn ? username : 'Browsing as guest',
                            style: XcomixTheme.titleMedium,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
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
                  listenable: MovieLibrary.instance,
                  builder: (context, _) {
                    final lib = MovieLibrary.instance;
                    final modeBookmarkCount =
                        lib.entries.where((e) => !e.item.isAdult).length;
                    final modeHistoryCount =
                        lib.history.where((h) => !h.item.isAdult).length;
                    return Row(
                      children: [
                        _statTile(
                          Icons.bookmark,
                          '$modeBookmarkCount',
                          'Bookmarks',
                          tab: 0,
                        ),
                        const SizedBox(width: 10),
                        _statTile(
                          Icons.history,
                          '$modeHistoryCount',
                          'History',
                          tab: 1,
                        ),
                        const SizedBox(width: 10),
                        _statTile(
                          Icons.bar_chart_outlined,
                          '${lib.stats.episodesWatched}',
                          'Stats',
                          onTap: () => _showStatsSheet(context),
                        ),
                        const SizedBox(width: 10),
                        _statTile(
                          Icons.auto_stories,
                          'Manga',
                          'Switch',
                          onTap: () => store.setMediaMode(MediaMode.manga),
                          modeTile: true,
                        ),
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

  Widget _statTile(
    IconData icon,
    String value,
    String label, {
    int? tab,
    VoidCallback? onTap,
    bool modeTile = false,
  }) {
    const accent = XcomixTheme.violet;
    final selected = tab != null && _tab == tab;
    final highlighted = selected || modeTile;
    return Expanded(
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: ValueKey('movie-library-tab-$label'),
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
                Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textScaler: MediaQuery.textScalerOf(context)
                      .clamp(maxScaleFactor: 1.15),
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 15,
                    color:
                        highlighted ? XcomixTheme.titleText : XcomixTheme.text,
                  ),
                ),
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
    final st = MovieLibrary.instance.stats;
    Widget row(IconData icon, String label, int value) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 7),
          child: Row(
            children: [
              Icon(icon, size: 19, color: XcomixTheme.violet),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  label,
                  style: const TextStyle(
                    color: XcomixTheme.text,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Text(
                '$value',
                style: const TextStyle(
                  color: XcomixTheme.text,
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
        );
    showModalBottomSheet<void>(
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
              const Text('Your movies & TV stats',
                  style: XcomixTheme.titleMedium),
              const SizedBox(height: 10),
              row(Icons.bookmark_outline, 'Bookmarked titles', st.bookmarks),
              row(Icons.play_circle_outline, 'Watching', st.watching),
              row(Icons.schedule_outlined, 'Plan to Watch', st.plan),
              row(Icons.check_circle_outline, 'Completed', st.completed),
              row(Icons.remove_circle_outline, 'Dropped', st.dropped),
              row(Icons.history, 'Titles in history', st.historySeries),
              row(Icons.movie_outlined, 'Episodes tracked', st.episodesWatched),
            ],
          ),
        ),
      ),
    );
  }

  void _showAuthSheet() {
    showModalBottomSheet<void>(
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
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 36, 28, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: XcomixTheme.violet.withOpacity(0.12),
                  border: Border.all(color: XcomixTheme.violet.withOpacity(0.4)),
                ),
                child: const Icon(Icons.movie_outlined,
                    size: 30, color: XcomixTheme.violet),
              ),
              const SizedBox(height: 14),
              Text(
                title,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: XcomixTheme.text,
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                detail,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: XcomixTheme.dimText,
                  fontSize: 13,
                  height: 1.4,
                ),
              ),
            ],
          ),
        ),
        if (widget.onGoBrowse != null)
          Center(
            child: FilledButton.icon(
              onPressed: widget.onGoBrowse,
              icon: const Icon(Icons.grid_view, size: 16),
              label: const Text('Browse movies'),
              style: FilledButton.styleFrom(
                backgroundColor: XcomixTheme.violet,
                foregroundColor: const Color(0xFF0B0D1A),
              ),
            ),
          ),
      ],
    );
  }

  Future<void> _pickStatus(MovieItem item, String current) async {
    final lib = MovieLibrary.instance;
    final picked = await showModalBottomSheet<String>(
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
                item.title,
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
              for (final s in kMovieWatchStatuses)
                ListTile(
                  leading: Icon(
                    movieWatchStatusIcon(s),
                    color:
                        s == current ? XcomixTheme.violet : XcomixTheme.dimText,
                  ),
                  title: Text(
                    movieStatusLabel(s),
                    style: const TextStyle(
                      color: XcomixTheme.text,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  trailing: s == current
                      ? const Icon(Icons.check, color: XcomixTheme.violet)
                      : null,
                  onTap: () => Navigator.pop(ctx, s),
                ),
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
                onTap: () => Navigator.pop(ctx, 'remove'),
              ),
            ],
          ),
        ),
      ),
    );
    if (picked == null || !mounted) return;
    if (picked == 'remove') {
      await lib.removeBookmark(item.id);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Removed from your bookmarks')),
        );
      }
      return;
    }
    await lib.setStatus(item, picked);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Moved to ${movieStatusLabel(picked)}')),
      );
    }
  }

  Widget _statusFilterRow(List<({MovieItem item, String status})> modeEntries) {
    int countFor(String status) => status == 'all'
        ? modeEntries.length
        : modeEntries.where((e) => e.status == status).length;
    final filters = <(String, String)>[
      ('all', 'All'),
      for (final s in kMovieWatchStatuses) (s, movieStatusLabel(s)),
    ];
    return SizedBox(
      height: 44,
      child: ListView.separated(
        key: const ValueKey('movie-library-status-chip-slider'),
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

  Widget _bookmarks(BuildContext context) {
    final lib = MovieLibrary.instance;
    final entries = lib.entries.where((e) => !e.item.isAdult).toList();
    if (entries.isEmpty) {
      return _emptyWithBrowse(
        'No bookmarks yet',
        'Save movies & TV shows with a watch status — Watching, Plan to Watch, '
            'Completed or Dropped — and they will live here, separate '
            'from anime, manga and novels.',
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
                  'No ${movieStatusLabel(_statusFilter)} titles yet.\n'
                  'Titles you mark as ${movieStatusLabel(_statusFilter)} '
                  'will appear here.',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 13,
                    color: XcomixTheme.dimText,
                    height: 1.4,
                  ),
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
                      _MovieCard(
                        item: e.item,
                        width: double.infinity,
                        status: e.status,
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => MovieDetailScreen(item: e.item),
                          ),
                        ),
                        onLongPress: () => _pickStatus(e.item, e.status),
                      ),
                      Positioned(
                        top: 4,
                        right: 4,
                        child: InkWell(
                          onTap: () async {
                            await lib.removeBookmark(e.item.id);
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text('Removed from your bookmarks'),
                                ),
                              );
                            }
                          },
                          borderRadius: BorderRadius.circular(12),
                          child: Container(
                            padding: const EdgeInsets.all(5),
                            decoration: BoxDecoration(
                              color: Colors.black.withOpacity(0.65),
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: Colors.white.withOpacity(0.2),
                              ),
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

  Widget _history(BuildContext context) {
    final lib = MovieLibrary.instance;
    final history = lib.history.where((h) => !h.item.isAdult).toList();
    if (history.isEmpty) {
      return _emptyWithBrowse(
        'No watch history yet',
        'Movies and TV shows you start watching will appear here, ready to resume.',
      );
    }
    return ListView(
      controller: _scroll,
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24 + kFloatingNavClearance),
      children: [
        Row(
          children: [
            Expanded(child: _movieSectionHeader('History · ${history.length}')),
            TextButton(
              onPressed: () async {
                final ok = await showDialog<bool>(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    backgroundColor: XcomixTheme.background2,
                    title: const Text('Clear watch history?'),
                    content: const Text(
                      'This removes every title from your movie & TV history. Bookmarks stay.',
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(ctx, false),
                        child: const Text('Cancel'),
                      ),
                      TextButton(
                        onPressed: () => Navigator.pop(ctx, true),
                        child: const Text('Clear'),
                      ),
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
              key: ValueKey('movie-history-${entry.item.id}'),
              direction: DismissDirection.endToStart,
              onDismissed: (_) => unawaited(lib.removeHistory(entry.item.id)),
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
              child: PressScale(
                child: GlassPanel(
                  radius: 20,
                  padding: const EdgeInsets.all(12),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => MoviePlayerScreen(
                        item: entry.item,
                        season: entry.season,
                        episode: entry.episode,
                        initialServerName: entry.serverName,
                      ),
                    ),
                  ),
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
                            child: entry.item.posterUrl.isNotEmpty
                                ? Image.network(
                                    entry.item.posterUrl,
                                    fit: BoxFit.cover,
                                    cacheWidth: 180,
                                    errorBuilder: (_, __, ___) =>
                                        Container(color: XcomixTheme.panel),
                                  )
                                : Container(color: XcomixTheme.panel),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              entry.item.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 14.5,
                                height: 1.25,
                                color: XcomixTheme.titleText,
                              ),
                            ),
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
                                    entry.item.isSeries
                                        ? 'LAST WATCHED ${entry.epBadge}'
                                        : 'CONTINUE WATCHING',
                                    style: const TextStyle(
                                      fontSize: 10,
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: 0.5,
                                      color: Colors.white,
                                    ),
                                  ),
                                ),
                                if (lib.isWatchlisted(entry.item.id))
                                  _MovieStatusPill(
                                    status: lib.statusFor(entry.item.id),
                                  ),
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
                                unawaited(lib.removeHistory(entry.item.id)),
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
          ),
      ],
    );
  }
}

class MovieExtensionsScreen extends StatefulWidget {
  const MovieExtensionsScreen({super.key});

  @override
  State<MovieExtensionsScreen> createState() => _MovieExtensionsScreenState();
}

class _MovieExtensionsScreenState extends State<MovieExtensionsScreen> {
  final TextEditingController _search = TextEditingController();
  bool _hindiOnly = false;
  bool _customOnly = false;
  String _query = '';

  @override
  void initState() {
    super.initState();
    unawaited(MovieExtensionManager.instance.ensureLoaded());
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _exportCustomServers() async {
    final mgr = MovieExtensionManager.instance;
    if (mgr.customConfigs.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No custom servers to export yet.')),
      );
      return;
    }
    final json = mgr.exportCustomSourcesJson();
    await Clipboard.setData(ClipboardData(text: json));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Copied ${mgr.customConfigs.length} custom server(s) JSON to clipboard.',
        ),
      ),
    );
  }

  Future<void> _showImportServersDialog() async {
    final ctrl = TextEditingController();
    final submitted = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: XcomixTheme.panel,
        title: const Text('Import watch options'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Paste a JSON array/object or an https:// URL returning JSON:',
                style: TextStyle(color: XcomixTheme.dimText, fontSize: 12.5),
              ),
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Colors.black26,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: XcomixTheme.glassBorder),
                ),
                child: const Text(
                  '[{"name":"My Option","movieUrl":"https://host/movie/{tmdb}","seriesUrl":"https://host/tv/{tmdb}/{season}/{episode}"}]',
                  style: TextStyle(
                    color: XcomixTheme.violet,
                    fontSize: 10.5,
                    fontFamily: 'monospace',
                  ),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: ctrl,
                maxLines: 5,
                minLines: 2,
                autofocus: true,
                decoration: const InputDecoration(
                  hintText: 'https://example.com/servers.json or [{...}]',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
            style: FilledButton.styleFrom(
              backgroundColor: XcomixTheme.violet,
              foregroundColor: const Color(0xFF0B0D1A),
            ),
            child: const Text('Import'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (submitted == null || submitted.isEmpty || !mounted) return;

    final mgr = MovieExtensionManager.instance;
    var count = 0;
    try {
      final isUrl =
          submitted.startsWith('http://') || submitted.startsWith('https://');
      if (isUrl) {
        count = await mgr.importCustomSourcesFromUrl(submitted);
      } else {
        count = await mgr.importCustomSourcesJson(submitted);
      }
    } catch (_) {
      count = 0;
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          count > 0
              ? 'Imported $count custom server(s).'
              : 'No valid HTTP server entries found.',
        ),
      ),
    );
  }

  Future<void> _showCustomServerSheet(
      {CustomMovieSourceConfig? existing}) async {
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final movieCtrl =
        TextEditingController(text: existing?.movieUrlTemplate ?? '');
    final seriesCtrl =
        TextEditingController(text: existing?.seriesUrlTemplate ?? '');
    final baseCtrl = TextEditingController(text: existing?.baseUrl ?? '');
    var quality = existing?.quality ?? '1080p';
    var supportsHindi = existing?.supportsHindi ?? false;
    String? error;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: XcomixTheme.background2,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) => SafeArea(
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              18,
              18,
              18,
              MediaQuery.of(ctx).viewInsets.bottom + 18,
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    existing == null
                        ? 'Add custom watch option'
                        : 'Edit custom option',
                    style: XcomixTheme.titleMedium,
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    'Placeholders: {imdb}, {tmdb}, {id}, {title}, {year}, {season}, {episode}, {s2}, {e2}',
                    style:
                        TextStyle(color: XcomixTheme.dimText, fontSize: 11.5),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: nameCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Name',
                      hintText: 'e.g. My option',
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: movieCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Movie URL Template',
                      hintText: 'https://example.com/embed/movie/{tmdb}',
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: seriesCtrl,
                    decoration: const InputDecoration(
                      labelText: 'TV Series URL Template (optional)',
                      hintText:
                          'https://example.com/embed/tv/{tmdb}/{season}/{episode}',
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: baseCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Base URL / Referer (optional)',
                      hintText: 'Auto-detected from Movie URL',
                    ),
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'Quality',
                    style: TextStyle(
                      color: XcomixTheme.dimText,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final q in const ['4K', '1080p', '720p', 'HD'])
                        ChoiceChip(
                          label: Text(q),
                          selected: quality == q,
                          onSelected: (_) => setSheetState(() => quality = q),
                        ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Multi / Hindi Audio'),
                    value: supportsHindi,
                    activeColor: XcomixTheme.violet,
                    onChanged: (v) => setSheetState(() => supportsHindi = v),
                  ),
                  if (error != null) ...[
                    const SizedBox(height: 4),
                    Text(
                      error!,
                      style: const TextStyle(
                        color: Color(0xFFE93A5E),
                        fontSize: 12,
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      icon: const Icon(Icons.save_rounded, size: 18),
                      label: Text(
                        existing == null ? 'Add option' : 'Save Changes',
                      ),
                      style: FilledButton.styleFrom(
                        backgroundColor: XcomixTheme.violet,
                        foregroundColor: const Color(0xFF0B0D1A),
                      ),
                      onPressed: () async {
                        final name = nameCtrl.text.trim();
                        final movieUrl = movieCtrl.text.trim();
                        final seriesUrl = seriesCtrl.text.trim();
                        if (name.isEmpty) {
                          setSheetState(() => error = 'Enter a server name.');
                          return;
                        }
                        if (!isValidHttpUrlTemplate(movieUrl)) {
                          setSheetState(() => error =
                              'Movie URL must start with http:// or https://');
                          return;
                        }
                        if (seriesUrl.isNotEmpty &&
                            !isValidHttpUrlTemplate(seriesUrl)) {
                          setSheetState(() => error =
                              'Series URL must start with http:// or https://');
                          return;
                        }
                        final cfg = CustomMovieSourceConfig(
                          id: existing?.id ??
                              CustomMovieSourceConfig.generateId(name),
                          name: name,
                          baseUrl: baseCtrl.text.trim(),
                          movieUrlTemplate: movieUrl,
                          seriesUrlTemplate: seriesUrl,
                          quality: quality,
                          supportsHindi: supportsHindi,
                          priority: existing?.priority ?? 95,
                        );
                        final mgr = MovieExtensionManager.instance;
                        final ok = existing == null
                            ? await mgr.addCustomSource(cfg)
                            : await mgr.updateCustomSource(cfg);
                        if (!ok) {
                          setSheetState(
                              () => error = 'Could not save server template.');
                          return;
                        }
                        if (ctx.mounted) Navigator.of(ctx).pop();
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    nameCtrl.dispose();
    movieCtrl.dispose();
    seriesCtrl.dispose();
    baseCtrl.dispose();
  }

  Widget _serverRow(MovieSourceDef src, MovieExtensionManager mgr) {
    final enabled = mgr.isEnabled(src.id);
    final isPrimary = mgr.primaryId == src.id;
    final ping = mgr.pingFor(src.id);
    final ms = ping.latencyMs;
    final isBlocked = ping.ok == false && ping.blocked;
    final pingText = isBlocked
        ? 'CF Check'
        : ping.ok == false
            ? 'Offline'
            : (ms != null ? '${ms}ms' : null);
    final pingColor = isBlocked
        ? Color(0xFFD96C33)
        : ping.ok == false
            ? Color(0xFFE93A5E)
            : (ms != null && ms < 900
                ? const Color(0xFF3FBF7F)
                : Color(0xFFE3B341));
    final customCfg = src.isCustom ? mgr.customConfigById(src.id) : null;
    const accent = XcomixTheme.violet;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: XcomixTheme.panel.withOpacity(0.82),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: enabled ? accent.withOpacity(0.35) : XcomixTheme.glassBorder,
        ),
      ),
      child: Row(
        children: [
          Icon(
            src.isCustom ? Icons.dns_rounded : Icons.movie_filter_rounded,
            color: accent,
            size: 22,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      src.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: XcomixTheme.text,
                        fontWeight: FontWeight.w800,
                        fontSize: 14.5,
                      ),
                    ),
                    if (src.isCustom)
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 5, vertical: 2),
                        decoration: BoxDecoration(
                          color: Colors.white.withOpacity(0.10),
                          borderRadius: BorderRadius.circular(5),
                        ),
                        child: const Text(
                          'CUSTOM',
                          style: TextStyle(
                            color: XcomixTheme.text,
                            fontSize: 9,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ),
                    if (src.supportsHindi)
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 5, vertical: 2),
                        decoration: BoxDecoration(
                          color: XcomixTheme.violet.withOpacity(0.16),
                          borderRadius: BorderRadius.circular(5),
                        ),
                        child: const Text(
                          'HI',
                          style: TextStyle(
                            color: XcomixTheme.violet,
                            fontSize: 9,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ),
                    if (pingText != null)
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: pingColor.withOpacity(0.15),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          pingText,
                          style: TextStyle(
                            color: pingColor,
                            fontSize: 9.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  '${src.quality} · ${src.supportsHindi ? 'Multi/Hindi · ' : ''}${src.baseUrl}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: XcomixTheme.dimText,
                    fontSize: 11.5,
                  ),
                ),
              ],
            ),
          ),
          if (customCfg != null) ...[
            IconButton(
              tooltip: 'Edit',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.edit_outlined, size: 18),
              onPressed: () => _showCustomServerSheet(existing: customCfg),
            ),
            IconButton(
              tooltip: 'Delete',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.delete_outline,
                  color: Color(0xFFE93A5E), size: 18),
              onPressed: () => mgr.removeCustomSource(src.id),
            ),
          ],
          IconButton(
            tooltip: isPrimary ? 'Clear Primary' : 'Set Primary',
            visualDensity: VisualDensity.compact,
            icon: Icon(
              isPrimary ? Icons.star : Icons.star_border,
              color: isPrimary ? accent : XcomixTheme.dimText,
              size: 20,
            ),
            onPressed: () => mgr.setPrimary(isPrimary ? null : src.id),
          ),
          Switch(
            value: enabled,
            activeColor: accent,
            onChanged: (v) => mgr.toggleSource(src.id, v),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final mgr = MovieExtensionManager.instance;
    return Scaffold(
      backgroundColor: XcomixTheme.background,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        title: const Text('Movie & TV Extensions'),
        actions: [
          IconButton(
            tooltip: 'Import JSON or URL',
            icon: const Icon(Icons.file_download_outlined),
            onPressed: _showImportServersDialog,
          ),
          IconButton(
            tooltip: 'Export Custom JSON',
            icon: const Icon(Icons.copy_all_rounded),
            onPressed: _exportCustomServers,
          ),
          IconButton(
            tooltip: 'Add custom option',
            icon: const Icon(Icons.add_rounded),
            onPressed: () => _showCustomServerSheet(),
          ),
        ],
      ),
      body: AuroraBackground(
        child: ListenableBuilder(
          listenable: mgr,
          builder: (_, __) {
            final q = _query.trim().toLowerCase();
            bool matches(MovieSourceDef s) {
              if (_hindiOnly && !s.supportsHindi) return false;
              if (_customOnly && !s.isCustom) return false;
              if (q.isNotEmpty &&
                  !s.name.toLowerCase().contains(q) &&
                  !s.baseUrl.toLowerCase().contains(q)) {
                return false;
              }
              return true;
            }

            final visibleCustom = mgr.customSources.where(matches).toList();
            final visibleBuiltIn = mgr.builtInSources.where(matches).toList();
            final scopedCustom = mgr.customSources;
            final scopedBuiltIn = mgr.builtInSources;

            var onlineCount = 0;
            var cfCount = 0;
            var offCount = 0;
            int? bestMs;
            for (final s in mgr.allSources) {
              final p = mgr.pingFor(s.id);
              if (p.ok == true) {
                onlineCount++;
                if (p.latencyMs != null &&
                    (bestMs == null || p.latencyMs! < bestMs)) {
                  bestMs = p.latencyMs;
                }
              } else if (p.ok == false && p.blocked) {
                cfCount++;
              } else if (p.ok == false) {
                offCount++;
              }
            }

            return ListView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 36),
              children: [
                if (onlineCount + cfCount + offCount > 0) ...[
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: GlassPanel(
                      radius: 14,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 10),
                      child: Wrap(
                        spacing: 14,
                        runSpacing: 4,
                        children: [
                          Text(
                            '$onlineCount Online',
                            style: const TextStyle(
                              color: Color(0xFF3FBF7F),
                              fontWeight: FontWeight.w800,
                              fontSize: 12,
                            ),
                          ),
                          if (cfCount > 0)
                            Text(
                              '$cfCount CF Check',
                              style: const TextStyle(
                                color: Color(0xFFD96C33),
                                fontWeight: FontWeight.w800,
                                fontSize: 12,
                              ),
                            ),
                          if (offCount > 0)
                            Text(
                              '$offCount Offline',
                              style: const TextStyle(
                                color: Color(0xFFE93A5E),
                                fontWeight: FontWeight.w800,
                                fontSize: 12,
                              ),
                            ),
                          if (bestMs != null)
                            Text(
                              'Fastest: ${bestMs}ms',
                              style: const TextStyle(
                                color: XcomixTheme.violet,
                                fontWeight: FontWeight.w800,
                                fontSize: 12,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
                TextField(
                  controller: _search,
                  onChanged: (v) => setState(() => _query = v),
                  decoration: InputDecoration(
                    hintText: 'Filter servers…',
                    prefixIcon: const Icon(Icons.search, size: 18),
                    suffixIcon: _query.isNotEmpty
                        ? IconButton(
                            icon: const Icon(Icons.clear, size: 18),
                            onPressed: () {
                              _search.clear();
                              setState(() => _query = '');
                            },
                          )
                        : null,
                    filled: true,
                    fillColor: Colors.white.withOpacity(0.05),
                    contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 10),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide:
                          const BorderSide(color: XcomixTheme.glassBorder),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    FilterChip(
                      label: const Text('All'),
                      selected: !_hindiOnly && !_customOnly,
                      onSelected: (_) => setState(() {
                        _hindiOnly = false;
                        _customOnly = false;
                      }),
                    ),
                    FilterChip(
                      label: const Text('Hindi / Multi-Audio'),
                      selected: _hindiOnly,
                      onSelected: (v) => setState(() => _hindiOnly = v),
                    ),
                    FilterChip(
                      label: const Text('Custom'),
                      selected: _customOnly,
                      onSelected: (v) => setState(() => _customOnly = v),
                    ),
                    ChoiceChip(
                      label: Text(mgr.preferHindi
                          ? 'Default: Hindi Dub'
                          : 'Default: Original'),
                      selected: mgr.preferHindi,
                      selectedColor: XcomixTheme.violet.withOpacity(0.24),
                      onSelected: (v) =>
                          mgr.setAudioMode(v ? 'hindi' : 'original'),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                const Text(
                  'BANGLA / REGIONAL SITES',
                  style: TextStyle(
                    color: XcomixTheme.dimText,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1.0,
                  ),
                ),
                const SizedBox(height: 6),
                Container(
                  margin: const EdgeInsets.only(bottom: 16),
                  decoration: BoxDecoration(
                    color: XcomixTheme.panel.withOpacity(0.84),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                        color: const Color(0xFF3FBF7F).withOpacity(0.32)),
                  ),
                  child: ListTile(
                    leading: const Icon(Icons.language_rounded,
                        color: Color(0xFF3FBF7F)),
                    title: const Text(
                      'Flixmet (Bangla)',
                      style: TextStyle(
                        color: XcomixTheme.text,
                        fontWeight: FontWeight.w700,
                        fontSize: 14,
                      ),
                    ),
                    subtitle: const Text(
                      'https://flixmet.top/',
                      style: TextStyle(
                        color: XcomixTheme.dimText,
                        fontSize: 12,
                      ),
                    ),
                    trailing: FilledButton.tonalIcon(
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => const RegionalSiteBrowserScreen(
                            title: 'Flixmet (Bangla)',
                            initialUrl: 'https://flixmet.top/',
                          ),
                        ),
                      ),
                      icon: const Icon(Icons.open_in_new_rounded, size: 16),
                      label: const Text('Open'),
                    ),
                  ),
                ),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'CUSTOM SERVERS (${scopedCustom.where((s) => mgr.isEnabled(s.id)).length}/${scopedCustom.length})',
                        style: const TextStyle(
                          color: XcomixTheme.dimText,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 1.0,
                        ),
                      ),
                    ),
                    TextButton.icon(
                      onPressed: _showImportServersDialog,
                      icon: const Icon(Icons.file_download_outlined, size: 16),
                      label: const Text('Import'),
                    ),
                    TextButton.icon(
                      onPressed: () => _showCustomServerSheet(),
                      icon: const Icon(Icons.add_rounded, size: 16),
                      label: const Text('Add'),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                if (visibleCustom.isEmpty)
                  Container(
                    margin: const EdgeInsets.only(bottom: 14),
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: Colors.white.withOpacity(0.03),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: XcomixTheme.glassBorder),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'No custom servers added yet.',
                          style: TextStyle(
                            color: XcomixTheme.text,
                            fontWeight: FontWeight.w700,
                            fontSize: 13.5,
                          ),
                        ),
                        const SizedBox(height: 4),
                        const Text(
                          'Add your own HTTP URL template (with {imdb}, {tmdb}, {title}, {season}, {episode}) or import a JSON list/URL.',
                          style: TextStyle(
                            color: XcomixTheme.dimText,
                            fontSize: 12,
                          ),
                        ),
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          children: [
                            FilledButton.icon(
                              onPressed: () => _showCustomServerSheet(),
                              icon: const Icon(Icons.add_rounded, size: 16),
                              label: const Text('Add option'),
                              style: FilledButton.styleFrom(
                                backgroundColor: XcomixTheme.violet,
                                foregroundColor: const Color(0xFF0B0D1A),
                              ),
                            ),
                            OutlinedButton.icon(
                              onPressed: _showImportServersDialog,
                              icon: const Icon(Icons.file_download_outlined,
                                  size: 16),
                              label: const Text('Import JSON/URL'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  )
                else ...[
                  for (final src in visibleCustom) _serverRow(src, mgr),
                  const SizedBox(height: 10),
                ],
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'BUILT-IN SERVERS (${scopedBuiltIn.where((s) => mgr.isEnabled(s.id)).length}/${scopedBuiltIn.length})',
                        style: const TextStyle(
                          color: XcomixTheme.dimText,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 1.0,
                        ),
                      ),
                    ),
                    TextButton.icon(
                      onPressed:
                          mgr.isBenchmarking ? null : () => mgr.benchmarkAll(),
                      icon: mgr.isBenchmarking
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: XcomixTheme.violet,
                              ),
                            )
                          : const Icon(Icons.speed_rounded, size: 16),
                      label:
                          Text(mgr.isBenchmarking ? 'Pinging...' : 'Ping All'),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                for (final src in visibleBuiltIn) _serverRow(src, mgr),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Clean in-app browser for regional movie sites (e.g. Flixmet for Bangla).
/// Allows only HTTP/HTTPS navigation with standard browser controls and no
/// custom script injection or scraping.
class RegionalSiteBrowserScreen extends StatefulWidget {
  final String title;
  final String initialUrl;

  const RegionalSiteBrowserScreen({
    super.key,
    required this.title,
    required this.initialUrl,
  });

  @override
  State<RegionalSiteBrowserScreen> createState() =>
      _RegionalSiteBrowserScreenState();
}

class _RegionalSiteBrowserScreenState extends State<RegionalSiteBrowserScreen> {
  late final WebViewController _controller;
  bool _loading = true;
  bool _canBack = false;
  bool _canForward = false;

  @override
  void initState() {
    super.initState();
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: (req) {
            final scheme = Uri.tryParse(req.url)?.scheme.toLowerCase() ?? '';
            if (scheme == 'http' || scheme == 'https') {
              return NavigationDecision.navigate;
            }
            return NavigationDecision.prevent;
          },
          onPageStarted: (_) {
            if (mounted) setState(() => _loading = true);
          },
          onPageFinished: (_) async {
            final back = await _controller.canGoBack();
            final fwd = await _controller.canGoForward();
            if (!mounted) return;
            setState(() {
              _loading = false;
              _canBack = back;
              _canForward = fwd;
            });
          },
        ),
      )
      ..loadRequest(Uri.parse(widget.initialUrl));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: XcomixTheme.background,
      appBar: AppBar(
        backgroundColor: XcomixTheme.background2,
        elevation: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    fontSize: 15.5, fontWeight: FontWeight.w700)),
            Text(widget.initialUrl,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style:
                    const TextStyle(color: XcomixTheme.dimText, fontSize: 11)),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Back',
            icon: const Icon(Icons.arrow_back_ios_new, size: 17),
            onPressed: _canBack ? () => _controller.goBack() : null,
          ),
          IconButton(
            tooltip: 'Forward',
            icon: const Icon(Icons.arrow_forward_ios, size: 17),
            onPressed: _canForward ? () => _controller.goForward() : null,
          ),
          IconButton(
            tooltip: 'Home',
            icon: const Icon(Icons.home_outlined, size: 20),
            onPressed: () =>
                _controller.loadRequest(Uri.parse(widget.initialUrl)),
          ),
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh, size: 20),
            onPressed: () => _controller.reload(),
          ),
        ],
        bottom: _loading
            ? const PreferredSize(
                preferredSize: Size.fromHeight(2),
                child: LinearProgressIndicator(
                  minHeight: 2,
                  color: Color(0xFF3FBF7F),
                  backgroundColor: Colors.transparent,
                ),
              )
            : null,
      ),
      body: WebViewWidget(controller: _controller),
    );
  }
}
