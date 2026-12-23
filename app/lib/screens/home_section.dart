import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../fx.dart';
import '../models.dart';
import '../store.dart';
import '../theme.dart';
import '../widgets.dart';
import 'detail.dart';

enum HomeSectionKind { trendingRomance, complete }

/// Full endless grid behind a Home rail's "See all" (v1.8.5).
///
/// Trending Romance and Complete used to sit below the
/// endless Latest grid, where nobody could reach them. They are now
/// rails above Latest, and this screen gives each rail the same
/// pagination guarantees as Latest/Browse: early prefetch,
/// auto-continue when parked near the bottom, dedup, silent
/// background retry on partial failure (never a banner), and an
/// honest end footer only
/// when the catalog says the feed is exhausted.
class HomeSectionScreen extends StatefulWidget {
  const HomeSectionScreen({
    super.key,
    required this.title,
    required this.kind,
    required this.adult,
    this.romanceSlug = 'romance',
  });

  final String title;
  final HomeSectionKind kind;

  /// The mode this section was opened from. Fetches stay in this
  /// partition even if the app mode changes behind the route.
  final bool adult;
  final String romanceSlug;

  @override
  State<HomeSectionScreen> createState() => _HomeSectionScreenState();
}

class _HomeSectionScreenState extends State<HomeSectionScreen> {
  static const _pageSize = 48;
  static const _timeout = Duration(seconds: 60);

  final ScrollController _scroll = ScrollController();
  final List<Manga> _items = [];
  final Set<String> _ids = {};
  late final String _cursorScope;

  int _nextPage = 1;
  int _generation = 0;
  bool _loading = true;
  bool _loadingMore = false;
  bool _initialError = false;
  bool _loadMoreFailed = false;
  bool _hasMore = true;
  bool _partial = false;
  final SilentRetry _silentRetry = SilentRetry();
  String? _errorDetail;

  @override
  void initState() {
    super.initState();
    _cursorScope =
        'home-seeall-${widget.kind.name}-${widget.adult ? 'adult' : 'safe'}-'
        '${DateTime.now().microsecondsSinceEpoch}-${identityHashCode(this)}';
    _scroll.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) => _reload());
  }

  @override
  void dispose() {
    _silentRetry.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scroll.hasClients || _loading || _loadingMore || !_hasMore) return;
    final position = _scroll.position;
    final threshold = position.viewportDimension * 1.5 > 1600
        ? position.viewportDimension * 1.5
        : 1600.0;
    if (position.pixels >= position.maxScrollExtent - threshold) {
      _loadMore();
    }
  }

  void _schedulePrefetchCheck({required bool madeProgress}) {
    if (!madeProgress || !_hasMore || _loadMoreFailed) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _onScroll();
    });
  }

  Future<
      ({
        List<Manga> items,
        int total,
        bool hasMore,
        bool partial,
        List<String> failedSources,
      })> _fetch(AppStore store, int page) {
    final catalog = store.catalog;
    return switch (widget.kind) {
      HomeSectionKind.complete => catalog.completedPage(
          page: page,
          limit: _pageSize,
          adult: widget.adult,
          cursorScope: _cursorScope,
        ),
      HomeSectionKind.trendingRomance => catalog.browsePage(
          page: page,
          limit: _pageSize,
          genre: widget.romanceSlug,
          order: 'popular',
          adult: widget.adult,
          cursorScope: _cursorScope,
        ),
    };
  }

  Future<void> _reload() async {
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _initialError = false;
      _errorDetail = null;
      _loadMoreFailed = false;
    });
    await _loadPage(startPage: 0, generation: generation, initial: true);
  }

  void _scheduleSilentRetry() {
    if (!_partial && !_loadMoreFailed) {
      _silentRetry.reset();
      return;
    }
    _silentRetry.schedule(() {
      if (mounted && !_loading && !_loadingMore) _loadMore(force: true);
    });
  }

  Future<void> _loadMore({bool force = false}) async {
    if (_loading || _loadingMore || (!_hasMore && !force)) return;
    final generation = _generation;
    setState(() {
      _loadingMore = true;
      _loadMoreFailed = false;
    });
    await _loadPage(
        startPage: _nextPage, generation: generation, initial: false);
  }

  Future<void> _loadPage({
    required int startPage,
    required int generation,
    required bool initial,
  }) async {
    final store = context.read<AppStore>();
    try {
      var page = startPage;
      final fresh = <Manga>[];
      final freshIds = <String>{};
      var hasMore = _hasMore;
      var partial = false;
      var attempts = 0;
      // A page can legitimately add nothing new (overlap/dedup)
      // while the catalog still has more. Advance a bounded number
      // of pages instead of waiting for a scroll event that may
      // never come; if still stuck, the footer Retry takes over.
      do {
        final r = await _fetch(store, page).timeout(_timeout);
        page += 1;
        attempts += 1;
        hasMore = r.hasMore;
        partial = partial || r.partial;
        for (final m in r.items) {
          if (_ids.contains(m.id) || freshIds.contains(m.id)) continue;
          freshIds.add(m.id);
          fresh.add(m);
        }
      } while (fresh.isEmpty && hasMore && attempts < 4);
      if (!mounted || generation != _generation) return;
      setState(() {
        if (initial) {
          _items.clear();
          _ids.clear();
        }
        _items.addAll(fresh);
        _ids.addAll(freshIds);
        _nextPage = page;
        _hasMore = hasMore;
        _partial = partial;
        _loading = false;
        _loadingMore = false;
        _initialError = false;
        _loadMoreFailed = fresh.isEmpty && hasMore;
      });
      _schedulePrefetchCheck(madeProgress: fresh.isNotEmpty);
      _scheduleSilentRetry();
    } on TimeoutException {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _loadingMore = false;
        if (initial && _items.isEmpty) {
          _initialError = true;
          _errorDetail = 'Loading timed out. Please try again.';
        } else {
          _loadMoreFailed = true;
          _partial = true;
        }
      });
      _scheduleSilentRetry();
      store.noteLoadFailed();
    } catch (e) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _loadingMore = false;
        if (initial && _items.isEmpty) {
          _initialError = true;
          _errorDetail = userFacingError(e);
        } else {
          _loadMoreFailed = true;
          _partial = true;
        }
      });
      _scheduleSilentRetry();
      store.noteLoadFailed();
    }
  }

  void _openDetail(Manga m, String heroTag) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => DetailScreen(manga: m, heroTag: heroTag),
      ),
    );
  }

  Widget _footer(bool adult) {
    if (_loadingMore) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 18, 16, 28),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2.4,
                color: XcomixTheme.modePrimary(adult),
              ),
            ),
            const SizedBox(width: 10),
            const Text(
              'Loading more titles…',
              style: TextStyle(color: XcomixTheme.dimText, fontSize: 13),
            ),
          ],
        ),
      );
    }
    if (_loadMoreFailed && _hasMore && _silentRetry.pending) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 18, 16, 28),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2.4,
                color: XcomixTheme.modePrimary(adult),
              ),
            ),
            const SizedBox(width: 10),
            const Text(
              'Loading more titles…',
              style: TextStyle(color: XcomixTheme.dimText, fontSize: 13),
            ),
          ],
        ),
      );
    }
    if (!_hasMore && _items.isNotEmpty) {
      return const Padding(
        padding: EdgeInsets.fromLTRB(16, 20, 16, 32),
        child: Center(
          child: Text(
            "You've reached the end",
            style: TextStyle(color: XcomixTheme.dimText, fontSize: 13),
          ),
        ),
      );
    }
    return const SizedBox(height: 28);
  }

  @override
  Widget build(BuildContext context) {
    final adult = widget.adult;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.title,
          style: const TextStyle(fontWeight: FontWeight.w800),
        ),
      ),
      body: _loading && _items.isEmpty
          ? const Center(child: CircularProgressIndicator())
          : _initialError && _items.isEmpty
              ? EmptyState(
                  message: 'Could not load titles. Check your connection.',
                  detail: _errorDetail,
                  onRetry: _reload,
                )
              : _items.isEmpty
                  ? EmptyState(
                      message: 'No titles found right now.',
                      actionLabel: 'Refresh',
                      onRetry: _reload,
                    )
                  : RefreshIndicator(
                      onRefresh: _reload,
                      color: XcomixTheme.modePrimary(adult),
                      backgroundColor: XcomixTheme.panel,
                      child: CustomScrollView(
                        key: const Key('home-section-grid'),
                        controller: _scroll,
                        cacheExtent: 800,
                        physics: const AlwaysScrollableScrollPhysics(),
                        slivers: [
                          SliverPadding(
                            padding: const EdgeInsets.only(top: 12),
                            sliver: MangaSliverGrid(
                              items: _items,
                              heroTagSection: 'seeall-${widget.kind.name}',
                              onTap: _openDetail,
                            ),
                          ),
                          SliverToBoxAdapter(child: _footer(adult)),
                        ],
                      ),
                    ),
    );
  }
}
