import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../catalog.dart';
import '../fx.dart';
import '../image_scraper.dart';
import '../models.dart';
import '../novels/media_switcher.dart';
import '../sources/common.dart';
import '../store.dart';
import '../theme.dart';
import '../widgets.dart';
import 'detail.dart';
import 'home_section.dart';
import 'reader.dart';

/// One mode's loaded Home sections, for the per-mode cache (v1.4.9,
/// Issue 5). See [_modeCache].
class _HomeModeData {
  const _HomeModeData({
    required this.recent,
    required this.completed,
    required this.romance,
    this.trending = const [],
    required this.offset,
    required this.hasMore,
    required this.nextPage,
    this.romanceSlug = 'romance',
    this.completedFailed = false,
    this.romanceFailed = false,
    this.trendingFailed = false,
  });

  final List<Manga> recent;
  final List<Manga> completed;
  final List<Manga> romance;

  /// All-genre trending for the hero slider (v1.8.7): general
  /// popular, NO genre limit — separate from the Trending Romance
  /// rail, which stays romance-only.
  final List<Manga> trending;
  final int offset;
  final bool hasMore;

  /// Next catalog page for [_loadMore] (v1.7.2): tracked explicitly
  /// instead of deriving it from [_offset], which re-requested a page
  /// whenever a page yielded short of [_pageSize].
  final int nextPage;
  final String romanceSlug;
  final bool completedFailed;
  final bool romanceFailed;
  final bool trendingFailed;
}

typedef _LatestSectionData = ({List<Manga> items, bool hasMore, bool partial});

typedef _RailSectionData = ({
  List<Manga> completed,
  List<Manga> romance,
  List<Manga> trending,
  String romanceSlug,
  bool completedFailed,
  bool romanceFailed,
  bool trendingFailed,
});

/// Per-mode Home cache (v1.4.9, Issue 5 — the ~3s blank Home after a
/// mode switch, frames seq061–seq064).
///
/// ROOT CAUSE: main.dart keys every tab `ValueKey('tab-home-$adult-…')`,
/// so flipping Safe ↔ 18+ REMOUNTS HomeScreen: brand-new State, empty
/// lists, a full network reload, and the bare skeleton for ~3s — even
/// when that mode was loaded moments ago. That key lives in main.dart
/// (outside this file's ownership), so the cache lives HERE as a
/// static: it survives the remount within the app process, and a
/// switch-back restores the mode's sections instantly with no fetch
/// and no skeleton. A silent background refresh then re-fetches the
/// mode so the cached data never goes stale (see [_silentRefresh]).
/// Snapshots are copies: [_loadMore] appends to [_recent], so sharing
/// the live lists with the cache would mutate the snapshot.
final Map<String, _HomeModeData> _modeCache = {};

/// Cache key per media + content mode (v1.9.2 bug fix): the cache
/// was keyed by the adult flag alone, so Novels (adult=false)
/// restored the MANGA Safe sections after a media switch and the
/// old mode stayed on screen until a manual refresh.
String homeCacheKey(MediaMode media, bool adult) =>
    '${media.name}-${adult ? 'adult' : 'safe'}';

/// Test-only: clears the per-mode Home cache. Tests must call this in
/// setUp — the cache is static, so it would otherwise leak one test's
/// loaded sections into the next.
@visibleForTesting
void clearHomeModeCacheForTest() => _modeCache.clear();

/// Home page size (v1.7.3: moved to top level from
/// [_HomeScreenState] so [_loadHomeSections] can use it too).
const _pageSize = 48;

/// Hard deadline for ONE home load (v1.4.7, Issue 1): the section
/// fetches have no deadline of their own. Each source fetch is
/// 40s-bounded, but without an overall bound a stalled home could
/// sit on the skeleton indefinitely. At 60s — the same deadline the
/// reader and detail screen use — the screen gives up and shows the
/// error state with Retry instead. The romance browse below gets
/// the same bound; its failure hides the rail and silent-retries.
/// (v1.7.3: moved to top level from [_HomeScreenState] so
/// [_loadHomeSections] can use it too.)
const _kHomeLoadTimeout = Duration(seconds: 60);

/// Romance slug: first case-insensitive 'Romance' name match, safe
/// partition preferred; falls back to the literal 'romance' slug.
/// (v1.7.3: moved to top level from [_HomeScreenState] — it is pure,
/// and [_loadHomeSections] needs it too.)
String _resolveRomanceSlug(List<Genre> genres) {
  Genre? anyMatch;
  for (final g in genres) {
    if (g.name.toLowerCase() == 'romance') {
      if (g.partition == 'safe') return g.slug;
      anyMatch ??= g;
    }
  }
  return anyMatch?.slug ?? 'romance';
}

/// Loads only the endless Latest section. It is deliberately
/// separate from the rails (v1.8.5): a slow or failing Trending
/// Romance / Complete rail must never delay or block the
/// Latest grid, and vice versa.
Future<_LatestSectionData> _loadLatestSection(
    CatalogService catalog, bool adult) async {
  final recent = await catalog
      .recentPage(
        page: 0,
        limit: _pageSize,
        adult: adult,
        cursorScope: adult ? 'home-latest-adult' : 'home-latest-safe',
      )
      .timeout(_kHomeLoadTimeout);
  return (
    items: recent.items,
    hasMore: recent.hasMore,
    partial: recent.partial
  );
}

/// Loads the Home rails + hero trending independently (v1.8.6:
/// the plain Trending RAIL is gone — Trending Romance is the one
/// trending rail, per the user; v1.8.7: the hero slider is fed by
/// ALL trending with no genre limit, separate from the romance
/// rail). Each failure is captured as data
/// (empty + failed flag) instead of throwing, so one rail can
/// hide + silent-retry while Latest and the other rail render
/// normally. Trending Romance depends on the genre index for its
/// slug; an empty romance result counts as failed so the silent
/// retry keeps trying instead of hiding the rail forever.
Future<_RailSectionData> _loadRailSections(
    CatalogService catalog, bool adult) async {
  final completedFuture = catalog
      .completedPage(
        page: 0,
        limit: 24,
        adult: adult,
        cursorScope:
            adult ? 'home-complete-rail-adult' : 'home-complete-rail-safe',
      )
      .timeout(_kHomeLoadTimeout)
      .then<List<Manga>?>((r) => r.items)
      .catchError((_) => null);
  final genresFuture = catalog
      .genres(adult: adult)
      .timeout(_kHomeLoadTimeout)
      .catchError((_) => <Genre>[]);
  // Hero trending (v1.8.7): general popular across ALL genres.
  // popular() listings are front-page only (no page param), so
  // popularPage buffers them; the hero takes the top 8.
  final trendingFuture = catalog
      .popularPage(
        page: 0,
        limit: 12,
        adult: adult,
        cursorScope:
            adult ? 'home-hero-trending-adult' : 'home-hero-trending-safe',
      )
      .timeout(_kHomeLoadTimeout)
      .then<List<Manga>?>((r) => r.items)
      .catchError((_) => null);

  final trending = await trendingFuture;
  final completed = await completedFuture;
  final genres = await genresFuture;
  final slug = _resolveRomanceSlug(genres);

  var romance = <Manga>[];
  try {
    final r = await catalog
        .browse(
          page: 0,
          limit: 24,
          genre: slug,
          order: 'popular',
          adult: adult,
          cursorScope: adult ? 'home-romance-adult' : 'home-romance-safe',
        )
        .timeout(_kHomeLoadTimeout);
    romance = r.items;
  } catch (_) {
    romance = <Manga>[];
  }

  return (
    completed: (completed ?? const <Manga>[]).take(12).toList(),
    romance: romance,
    trending: trending ?? const <Manga>[],
    romanceSlug: slug,
    completedFailed: completed == null,
    romanceFailed: romance.isEmpty,
    trendingFailed: trending == null || trending.isEmpty,
  );
}

/// Loads every Home section for [adult]. Latest and the rails run
/// concurrently; rail failures are isolated in the returned data,
/// while a Latest failure still throws for the existing
/// error/stale handling. Used by precache + silent refresh; the
/// visible reload path applies Latest and rails progressively.
Future<_HomeModeData> _loadHomeSections(
    CatalogService catalog, bool adult) async {
  final latestFuture = _loadLatestSection(catalog, adult);
  final railsFuture = _loadRailSections(catalog, adult);
  final latest = await latestFuture;
  final rails = await railsFuture;
  return _HomeModeData(
    recent: latest.items,
    completed: rails.completed,
    romance: rails.romance,
    offset: latest.items.length,
    hasMore: latest.hasMore,
    nextPage: 1,
    romanceSlug: rails.romanceSlug,
    completedFailed: rails.completedFailed,
    romanceFailed: rails.romanceFailed,
    trending: rails.trending,
    trendingFailed: rails.trendingFailed,
  );
}

/// Preload one mode's Home sections into the per-mode cache (v1.7.3).
/// Returns true when the data landed. On failure the existing cache
/// entry (if any) is left untouched, so a later flip still restores
/// the older data and Home's normal error/Retry handles the fresh
/// load. Never throws.
Future<bool> precacheHomeMode(CatalogService catalog, bool adult,
    {MediaMode media = MediaMode.manga}) async {
  try {
    final data = await _loadHomeSections(catalog, adult);
    _modeCache[homeCacheKey(media, adult)] = data;
    return true;
  } catch (_) {
    return false;
  }
}

/// Switch modes instantly (v1.7.4 — the v1.7.3 loading screen was
/// removed at the user's verdict: "very bad"). Flips the mode at once
/// and warms the target mode's Home sections silently in the
/// background, so Home still arrives filled via the per-mode cache
/// when the data lands. No screen, no forced wait, no tip. Never
/// throws: a failed preload just means Home loads the sections
/// itself, as it did before v1.7.3.
Future<void> switchModeInstantly(AppStore store, ContentMode target) async {
  if (store.mode == target) return;
  // Warm the target cache in the background; Home restores from it
  // when its sections land. No UI, no wait.
  unawaited(precacheHomeMode(store.catalog, target == ContentMode.adult,
      media: store.media));
  await store.setMode(target);
}

/// Home screen: Hero slider, Continue Reading, Trending Romance,
/// Complete, then the endless Latest grid LAST (v1.8.5/v1.8.6).
/// The rails used to sit below Latest, where the endless
/// grid made them unreachable; every rail is now above Latest and
/// has a See-all endless grid. No leaderboard, no genre chips.
class HomeScreen extends StatefulWidget {
  final VoidCallback onGoBrowse;

  const HomeScreen({super.key, required this.onGoBrowse});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  static const _heroDuration = Duration(seconds: 5);

  final List<Manga> _recent = [];

  /// Manga ids already shown in [_recent] (v1.7.2): the sites' own
  /// Latest pages overlap, so a title can come back on the next
  /// catalog page — the key is the manga id (`source--slug`), so the
  /// same title from a DIFFERENT source (different id) still shows.
  final Set<String> _recentIds = {};

  /// Next catalog page for [_loadMore] (v1.7.2): the old
  /// `_offset ~/ _pageSize` arithmetic assumed every catalog page
  /// yielded exactly [_pageSize] NEW items, which is false once
  /// duplicates are filtered (and false whenever a page came back
  /// short) — a short page re-requested the same catalog page and
  /// its titles appeared again.
  int _nextRecentPage = 1;
  final ScrollController _scroll = ScrollController();
  bool _loadingMore = false;
  bool _loadMoreFailed = false;
  bool _initialLoading = true;
  bool _initialError = false;
  bool _hasMore = true;
  int _offset = 0;

  List<Manga> _completed = [];
  List<Manga> _romance = [];
  List<Manga> _trending = [];
  String _romanceSlug = 'romance';
  bool _completedFailed = false;
  bool _romanceFailed = false;
  bool _trendingFailed = false;
  bool _heroRetrying = false;
  bool _railsLoading = false;
  int _loadGeneration = 0;
  final Set<HomeSectionKind> _railRetrying = {};
  final SilentRetry _railSilentRetry = SilentRetry();
  final SilentRetry _latestSilentRetry = SilentRetry();
  bool _latestPartial = false;
  String? _loadError; // real error text, shown dim under the retry UI
  String _keyForLoad = ''; // media+mode key the current list belongs to
  bool _didFirstLoad = false; // didChangeDependencies has run once

  // Hero slider state. The timer is cancelled in dispose and restarted
  // whenever the hero list reloads or the user finishes interacting.
  final PageController _heroController = PageController();
  Timer? _heroTimer;
  final ValueNotifier<int> _heroIndex = ValueNotifier<int>(0);
  bool _heroPaused = false;

  /// Featured titles for the hero slider (v1.8.7, user): ALL
  /// trending, no genre limit — deliberately different from the
  /// Trending Romance rail below it (romance only). Falls back to
  /// the top of Latest only while trending is empty/loading so
  /// the hero never sits blank when content exists.
  List<Manga> get _hero =>
      (_trending.isNotEmpty ? _trending : _recent).take(8).toList();

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    TabScrollTop.register(0, _scroll);
    // First load happens in didChangeDependencies (it needs the store,
    // and it runs before the first build, so a per-mode cache hit shows
    // content on frame one with no skeleton flash).
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final store = context.watch<AppStore>();
    final adult = store.adult;
    final key = homeCacheKey(store.media, adult);
    if (!_didFirstLoad) {
      _didFirstLoad = true;
      if (_restoreFromCache(key)) {
        _keyForLoad = key;
        _initialLoading = false;
        _startHeroTimer();
      } else {
        _reload();
      }
      return;
    }
    // Reload when the media (Manga/Novels/Anime) or the 18+ toggle
    // flips — instantly, no manual refresh (v1.9.2). A partition
    // loaded before comes back from its own cache entry.
    if (key != _keyForLoad) {
      if (_restoreFromCache(key)) {
        _keyForLoad = key;
        _initialLoading = false;
        _initialError = false;
        _loadError = null;
        _resetHeroToFirst();
        _startHeroTimer();
        _silentRefresh(adult, key);
      } else {
        _reload();
      }
    }
  }

  /// Restores the given mode's sections from [_modeCache] into the
  /// live lists. Returns false when that mode was never loaded. The
  /// lists are COPIED out of the snapshot so [_loadMore] appending to
  /// [_recent] cannot mutate the cached snapshot.
  bool _restoreFromCache(String key) {
    final cached = _modeCache[key];
    if (cached == null) return false;
    _setRecent(cached.recent);
    _nextRecentPage = cached.nextPage;
    _offset = cached.offset;
    _hasMore = cached.hasMore;
    _completed = List.of(cached.completed);
    _romance = List.of(cached.romance);
    _trending = List.of(cached.trending);
    _romanceSlug = cached.romanceSlug;
    _completedFailed = cached.completedFailed;
    _romanceFailed = cached.romanceFailed;
    _trendingFailed = cached.trendingFailed;
    _railsLoading = false;
    return true;
  }

  /// Snapshots the live lists into [_modeCache] for [adult].
  void _snapshotMode() {
    if (_keyForLoad.isEmpty) return;
    _modeCache[_keyForLoad] = _HomeModeData(
      recent: List.of(_recent),
      completed: List.of(_completed),
      romance: List.of(_romance),
      trending: List.of(_trending),
      offset: _offset,
      hasMore: _hasMore,
      nextPage: _nextRecentPage,
      romanceSlug: _romanceSlug,
      completedFailed: _completedFailed,
      romanceFailed: _romanceFailed,
      trendingFailed: _trendingFailed,
    );
  }

  void _onScroll() {
    if (!_scroll.hasClients || _loadingMore || !_hasMore || _initialLoading) {
      return;
    }
    final position = _scroll.position;
    final threshold = position.viewportDimension * 1.5 > 1800
        ? position.viewportDimension * 1.5
        : 1800.0;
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

  void _startHeroTimer() {
    _heroTimer?.cancel();
    if (_hero.isEmpty) return;
    _heroTimer = Timer.periodic(_heroDuration, (_) {
      if (!mounted || _heroPaused || _hero.isEmpty) return;
      if (!_heroController.hasClients) return;
      final next = (_heroIndex.value + 1) % _hero.length;
      _heroController.animateToPage(
        next,
        duration: const Duration(milliseconds: 450),
        curve: Curves.easeInOut,
      );
    });
  }

  void _stopHeroTimer() {
    _heroTimer?.cancel();
    _heroTimer = null;
  }

  /// Reset the hero to its first slide (v1.5.2): [_heroIndex] is reset
  /// to 0 whenever the hero list is replaced (mode restore, reload,
  /// silent refresh), but the [PageController] keeps its old page —
  /// so the dots said 0 while the slide still showed the old page
  /// (reproduced: sit on slide 3, flip modes twice, the restored mode
  /// still showed slide 3 under dot 0). Jump the controller too
  /// (post-frame: it may have no clients yet on first build). Only
  /// called when the hero list was actually replaced — a failed reload
  /// leaves the index alone so it still matches the slide on screen.
  void _resetHeroToFirst() {
    _heroIndex.value = 0;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_heroController.hasClients) return;
      final page = _heroController.page;
      if (page != null && page.round() != 0) {
        _heroController.jumpToPage(0);
      }
    });
  }

  /// Pause auto-rotation while the user drags the hero; restart the
  /// 5s countdown when they let go (also restarts after a timer-driven
  /// page change, so each slide gets a full interval).
  bool _onHeroScrollNotification(ScrollNotification n) {
    if (n is ScrollStartNotification) {
      _heroPaused = true;
    } else if (n is ScrollEndNotification) {
      _heroPaused = false;
      _startHeroTimer();
    }
    return false;
  }

  /// State wrapper for the top-level [_loadHomeSections] (v1.7.3):
  /// same data, same errors — [_reload] and [_silentRefresh] call
  /// this so both load exactly what the mode-switch preload loads.
  Future<_HomeModeData> _loadSections(bool adult) =>
      _loadHomeSections(context.read<AppStore>().catalog, adult);

  /// Replaces [_recent] with [items], dropping any manga key already
  /// shown (v1.7.2 — see [_recentIds]). Used by [_applySections] and
  /// [_restoreFromCache], the two places that replace the whole list.
  void _setRecent(List<Manga> items) {
    _recent.clear();
    _recentIds.clear();
    for (final m in items) {
      if (_recentIds.contains(m.id)) continue;
      _recentIds.add(m.id);
      _recent.add(m);
    }
  }

  /// Applies rail data, preserving an already-visible rail when a
  /// refresh of that rail fails (stale rail beats an error row).
  void _applyRails(_RailSectionData rails) {
    if (!(rails.completedFailed && _completed.isNotEmpty)) {
      _completed = List.of(rails.completed);
      _completedFailed = rails.completedFailed;
    }
    if (!(rails.romanceFailed && _romance.isNotEmpty)) {
      _romance = List.of(rails.romance);
      _romanceFailed = rails.romanceFailed;
    }
    if (!(rails.trendingFailed && _trending.isNotEmpty)) {
      _trending = List.of(rails.trending);
      _trendingFailed = rails.trendingFailed;
    }
    _romanceSlug = rails.romanceSlug;
  }

  /// Applies a loaded [_HomeModeData] snapshot to the live lists.
  void _applySections(_HomeModeData data) {
    _setRecent(data.recent);
    _nextRecentPage = data.nextPage;
    _offset = data.offset;
    _hasMore = data.hasMore;
    _applyRails((
      completed: data.completed,
      romance: data.romance,
      trending: data.trending,
      romanceSlug: data.romanceSlug,
      completedFailed: data.completedFailed,
      romanceFailed: data.romanceFailed,
      trendingFailed: data.trendingFailed,
    ));
  }

  /// Silent background refresh after a per-mode cache restore (v1.4.9):
  /// re-fetches the mode so the cached sections never go stale, but
  /// NEVER touches [_initialLoading] / [_initialError] and NEVER
  /// clears the lists — a slow or failed refresh just leaves the
  /// cached titles on screen. Only applies when the mode is still
  /// current (the user may have flipped back already).
  Future<void> _silentRefresh(bool adult, String key) async {
    final generation = _loadGeneration;
    try {
      final data = await _loadSections(adult);
      if (!mounted || generation != _loadGeneration) return;
      final store = context.read<AppStore>();
      if (homeCacheKey(store.media, store.adult) != key) return;
      if (key != _keyForLoad) return;
      setState(() {
        _applySections(data);
        _snapshotMode();
        // The hero list was just replaced under the current page: if
        // the new list is shorter than the page the user sits on, the
        // index points past the last slide (no dot highlighted) — go
        // back to the first slide instead.
        if (_hero.isEmpty || _heroIndex.value >= _hero.length) {
          _resetHeroToFirst();
        }
      });
      _startHeroTimer();
      _scheduleRailSilentRetry();
    } catch (_) {
      // Keep the cached titles: no error state, no skeleton, no Retry.
    }
  }

  Future<void> _reload() async {
    final store = context.read<AppStore>();
    final adult = store.adult;
    final generation = ++_loadGeneration;
    _stopHeroTimer();
    // v1.5.2: a reload for a DIFFERENT mode than the lists on screen
    // must not show the old mode's titles while it loads — strict
    // two-mode means adult mode shows ONLY adult titles. A same-mode
    // reload keeps the lists (v1.4.1 offline fix).
    final key = homeCacheKey(store.media, adult);
    final modeChanged = key != _keyForLoad;
    if (modeChanged) {
      _recent.clear();
      _recentIds.clear();
      _offset = 0;
      _hasMore = true;
      _nextRecentPage = 1;
      _completed = [];
      _romance = [];
      _trending = [];
      _romanceSlug = 'romance';
      _completedFailed = false;
      _romanceFailed = false;
      _trendingFailed = false;
    }
    setState(() {
      _initialLoading = true;
      _railsLoading = true;
      _initialError = false;
      _loadError = null;
      _keyForLoad = key;
    });

    bool stillCurrent() =>
        mounted &&
        generation == _loadGeneration &&
        homeCacheKey(store.media, store.adult) == key;

    // Latest and rails apply PROGRESSIVELY (v1.8.5): whichever
    // lands first renders first. A slow/failing rail can never
    // block Latest, and a Latest failure still leaves working
    // rails on screen with an inline Latest Retry.
    final latestDone = _loadLatestSection(store.catalog, adult).then((latest) {
      if (!stillCurrent()) return;
      setState(() {
        _setRecent(latest.items);
        _nextRecentPage = 1;
        _offset = _recent.length;
        _hasMore = latest.hasMore;
        _initialLoading = false;
        _initialError = false;
        _loadError = null;
        _latestPartial = latest.partial;
        _snapshotMode();
      });
      _schedulePrefetchCheck(madeProgress: latest.items.isNotEmpty);
      _scheduleLatestSilentRetry();
    }).catchError((Object e) {
      if (!stillCurrent()) return;
      setState(() {
        _initialLoading = false;
        _initialError = true;
        _loadError = e is TimeoutException
            ? 'Loading timed out. Please try again.'
            : userFacingError(e);
      });
      _scheduleLatestSilentRetry();
      store.noteLoadFailed();
    });

    // Overall rail deadline: romance loads after the other rails
    // (it needs the genre slug), so without this a stalled catalog
    // could hold the skeleton for two stacked 60s timeouts.
    final railsDone = _loadRailSections(store.catalog, adult)
        .timeout(_kHomeLoadTimeout)
        .then((rails) {
      if (!stillCurrent()) return;
      setState(() {
        _applyRails(rails);
        _railsLoading = false;
        _snapshotMode();
        if (_hero.isEmpty || _heroIndex.value >= _hero.length) {
          _resetHeroToFirst();
        }
      });
      _startHeroTimer();
      _scheduleRailSilentRetry();
    }).catchError((Object _) {
      // _loadRailSections isolates per-rail failures; this is only
      // a last-resort guard so the rail skeletons never spin forever.
      if (!stillCurrent()) return;
      setState(() {
        _railsLoading = false;
        if (_completed.isEmpty) _completedFailed = true;
        if (_romance.isEmpty) _romanceFailed = true;
        if (_trending.isEmpty) _trendingFailed = true;
      });
      _scheduleRailSilentRetry();
    });

    await Future.wait([latestDone, railsDone]);
  }

  /// Partial/rail failures are invisible (v1.8.5 user rule): failed
  /// rails hide cleanly and retry quietly in the background; titles
  /// simply appear when a retry succeeds.
  void _scheduleRailSilentRetry() {
    if (!_completedFailed && !_romanceFailed && !_trendingFailed) {
      _railSilentRetry.reset();
      return;
    }
    _railSilentRetry.schedule(() {
      if (!mounted) return;
      if (_completedFailed) _retryRail(HomeSectionKind.complete);
      if (_romanceFailed) _retryRail(HomeSectionKind.trendingRomance);
      if (_trendingFailed) _retryHeroTrending();
    });
  }

  /// Silent retry for the hero's all-trending feed (v1.8.7).
  Future<void> _retryHeroTrending() async {
    if (_heroRetrying) return;
    final store = context.read<AppStore>();
    final adult = store.adult;
    final generation = _loadGeneration;
    _heroRetrying = true;
    try {
      final r = await store.catalog
          .popularPage(
            page: 0,
            limit: 12,
            adult: adult,
            cursorScope:
                adult ? 'home-hero-trending-adult' : 'home-hero-trending-safe',
          )
          .timeout(_kHomeLoadTimeout);
      if (!mounted || generation != _loadGeneration || store.adult != adult) {
        return;
      }
      setState(() {
        if (r.items.isNotEmpty) _trending = r.items;
        _trendingFailed = r.items.isEmpty;
        _snapshotMode();
        if (_hero.isEmpty || _heroIndex.value >= _hero.length) {
          _resetHeroToFirst();
        }
      });
      _startHeroTimer();
    } catch (_) {
      if (mounted && _trending.isEmpty) {
        setState(() => _trendingFailed = true);
      }
    } finally {
      _heroRetrying = false;
      if (mounted) _scheduleRailSilentRetry();
    }
  }

  void _scheduleLatestSilentRetry() {
    if (!_latestPartial && !_loadMoreFailed && !_initialError) {
      _latestSilentRetry.reset();
      return;
    }
    _latestSilentRetry.schedule(() {
      if (!mounted) return;
      if (_initialError && _recent.isEmpty) {
        // Content exists elsewhere (rails/Continue): quietly reload
        // Latest only. With NO content at all the clean full-screen
        // error + Retry is showing instead.
        _silentRetryLatest();
      } else if (!_loadingMore && !_initialLoading) {
        _loadMore(force: true);
      }
    });
  }

  Future<void> _silentRetryLatest() async {
    final store = context.read<AppStore>();
    final adult = store.adult;
    final generation = _loadGeneration;
    try {
      final latest = await _loadLatestSection(store.catalog, adult);
      if (!mounted || generation != _loadGeneration || store.adult != adult) {
        return;
      }
      setState(() {
        _setRecent(latest.items);
        _nextRecentPage = 1;
        _offset = _recent.length;
        _hasMore = latest.hasMore;
        _latestPartial = latest.partial;
        _initialError = false;
        _loadError = null;
        _snapshotMode();
      });
      _scheduleLatestSilentRetry();
    } catch (_) {
      _scheduleLatestSilentRetry();
    }
  }

  /// Retry one failed rail without reloading the whole Home.
  Future<void> _retryRail(HomeSectionKind kind) async {
    if (_railRetrying.contains(kind)) return;
    final store = context.read<AppStore>();
    final adult = store.adult;
    final generation = _loadGeneration;
    setState(() => _railRetrying.add(kind));
    try {
      switch (kind) {
        case HomeSectionKind.complete:
          final r = await store.catalog
              .completedPage(
                page: 0,
                limit: 24,
                adult: adult,
                cursorScope: adult
                    ? 'home-complete-rail-adult'
                    : 'home-complete-rail-safe',
              )
              .timeout(_kHomeLoadTimeout);
          if (!mounted ||
              generation != _loadGeneration ||
              store.adult != adult) {
            return;
          }
          setState(() {
            _completed = r.items.take(12).toList();
            _completedFailed = false;
            _snapshotMode();
          });
        case HomeSectionKind.trendingRomance:
          final genres = await store.catalog
              .genres(adult: adult)
              .timeout(_kHomeLoadTimeout)
              .catchError((_) => <Genre>[]);
          final slug = _resolveRomanceSlug(genres);
          var items = <Manga>[];
          try {
            final r = await store.catalog
                .browse(
                  page: 0,
                  limit: 24,
                  genre: slug,
                  order: 'popular',
                  adult: adult,
                  cursorScope:
                      adult ? 'home-romance-adult' : 'home-romance-safe',
                )
                .timeout(_kHomeLoadTimeout);
            items = r.items;
          } catch (_) {
            items = <Manga>[];
          }
          if (!mounted ||
              generation != _loadGeneration ||
              store.adult != adult) {
            return;
          }
          setState(() {
            _romanceSlug = slug;
            _romance = items;
            _romanceFailed = items.isEmpty;
            _snapshotMode();
            if (_hero.isEmpty || _heroIndex.value >= _hero.length) {
              _resetHeroToFirst();
            }
          });
          _startHeroTimer();
      }
    } catch (_) {
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        switch (kind) {
          case HomeSectionKind.complete:
            if (_completed.isEmpty) _completedFailed = true;
          case HomeSectionKind.trendingRomance:
            if (_romance.isEmpty) _romanceFailed = true;
        }
      });
      store.noteLoadFailed();
    } finally {
      if (mounted) {
        setState(() => _railRetrying.remove(kind));
        _scheduleRailSilentRetry();
      }
    }
  }

  void _openSection(HomeSectionKind kind, String title) {
    final adult = context.read<AppStore>().adult;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => HomeSectionScreen(
          title: title,
          kind: kind,
          adult: adult,
          romanceSlug: _romanceSlug,
        ),
      ),
    );
  }

  Future<void> _loadMore({bool force = false}) async {
    if (_loadingMore || _initialLoading || (!_hasMore && !force)) return;
    final store = context.read<AppStore>();
    final adult = store.adult;
    setState(() {
      _loadingMore = true;
      _loadMoreFailed = false;
    });
    try {
      var page = _nextRecentPage;
      final fresh = <Manga>[];
      final freshIds = <String>{};
      var hasMore = _hasMore;
      var attempts = 0;
      // Catalog pages are already fresh-or-exhausted, but a restored
      // cache can overlap the next page. Keep advancing while a
      // page adds nothing and the catalog says more exists; never
      // wait for another scroll event that may never come.
      do {
        final r = await store.catalog
            .recentPage(
              page: page,
              limit: _pageSize,
              adult: adult,
              cursorScope: adult ? 'home-latest-adult' : 'home-latest-safe',
            )
            .timeout(_kHomeLoadTimeout);
        page += 1;
        attempts += 1;
        hasMore = r.hasMore;
        _latestPartial = r.partial;
        for (final m in r.items) {
          if (_recentIds.contains(m.id) || freshIds.contains(m.id)) {
            continue;
          }
          freshIds.add(m.id);
          fresh.add(m);
        }
      } while (fresh.isEmpty && hasMore && attempts < 4);
      if (!mounted || store.adult != adult) return;
      setState(() {
        _recent.addAll(fresh);
        _recentIds.addAll(freshIds);
        _nextRecentPage = page;
        _offset = _recent.length;
        _hasMore = hasMore;
        _loadingMore = false;
        _loadMoreFailed = fresh.isEmpty && hasMore;
        _snapshotMode();
      });
      _schedulePrefetchCheck(madeProgress: fresh.isNotEmpty);
      _scheduleLatestSilentRetry();
    } catch (_) {
      if (mounted) {
        setState(() {
          _loadingMore = false;
          _loadMoreFailed = true;
        });
      }
      _scheduleLatestSilentRetry();
      store.noteLoadFailed();
    }
  }

  void _openDetail(Manga m, {String? heroTag}) {
    Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => DetailScreen(manga: m, heroTag: heroTag)));
  }

  /// Continue Reading: open the reader straight at the saved chapter
  /// (same pattern as the Library carousel: bare Chapter built from
  /// the stored chapter id, no chapter list). The chapter carries the
  /// number parsed from its id (v1.5.2): the old bare
  /// `Chapter(number: '', title: '')` left the reader's loading title
  /// on the series title and the chapter picker numberless until the
  /// pages arrived — now it names the chapter from the first frame.
  /// When the id carries no number (galleries), number/title stay
  /// empty, exactly as before.
  void _openContinueReading(Manga manga, String chapterId) {
    final number = chapterNumberFromId(chapterId);
    Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => ReaderScreen(
            manga: manga,
            chapter: Chapter(
                id: chapterId,
                mangaId: manga.id,
                number: number,
                title: number.isNotEmpty ? 'Chapter $number' : ''),
            allChapters: const [])));
  }

  @override
  void dispose() {
    _stopHeroTimer();
    _heroController.dispose();
    _heroIndex.dispose();
    _railSilentRetry.dispose();
    _latestSilentRetry.dispose();
    TabScrollTop.unregister(0, _scroll);
    _scroll.dispose();
    super.dispose();
  }

  /// Shimmer stand-in for the whole home while the first load is in flight.
  ///
  /// v1.4.9 (Issue 5): the old hero stand-in was a bare ShimmerBox —
  /// white 0.06 on a dark background, a sweep of only 0.12 alpha — so
  /// in a still frame (seq061–seq064) the whole hero read as a BLANK
  /// dark rectangle for seconds, and the sections below it were the
  /// same flat boxes. The hero stand-in is now a real placeholder:
  /// branded panel + logo + FEATURED eyebrow + shimmer title bars +
  /// "Loading featured titles…" — it reads as intentional loading,
  /// never as a void. (A mode switch-back never reaches this at all:
  /// the per-mode cache restores content instantly — see _modeCache.)
  Widget _loadingSkeleton(bool adult) {
    return SingleChildScrollView(
      physics: const NeverScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Hero slider stand-in: branded placeholder, not a bare box.
          _heroLoadingCard(adult),
          const SizedBox(height: 12),
          const Center(child: ShimmerBox(width: 72, height: 8, radius: 4)),
          const SizedBox(height: 28),
          const ShimmerBox(width: 110, height: 16, radius: 8),
          const SizedBox(height: 12),
          SizedBox(
            height: 210,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: 4,
              separatorBuilder: (_, __) => const SizedBox(width: 10),
              itemBuilder: (_, __) => const SizedBox(
                width: 118,
                child: ShimmerCard(),
              ),
            ),
          ),
          const SizedBox(height: 28),
          const ShimmerBox(width: 120, height: 16, radius: 8),
          const SizedBox(height: 12),
          SizedBox(
            height: 210,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: 4,
              separatorBuilder: (_, __) => const SizedBox(width: 10),
              itemBuilder: (_, __) => const SizedBox(
                width: 118,
                child: ShimmerCard(),
              ),
            ),
          ),
          const SizedBox(height: 28),
          const ShimmerBox(width: 140, height: 16, radius: 8),
          const SizedBox(height: 12),
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 3,
              mainAxisSpacing: 12,
              crossAxisSpacing: 10,
              childAspectRatio: 0.62,
            ),
            itemCount: 6,
            itemBuilder: (_, __) => const ShimmerCard(),
          ),
        ],
      ),
    );
  }

  /// Branded hero loading card (v1.4.9): the same 300dp rounded hero
  /// frame as the loaded slider, filled with a deep panel gradient, a
  /// centred logo watermark, a FEATURED eyebrow, shimmer title bars
  /// and a loading line — so the hero area always looks designed,
  /// even before the first cover byte arrives.
  Widget _heroLoadingCard(bool adult) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(22),
      child: AspectRatio(
        aspectRatio: 16 / 10.2,
        child: Container(
          width: double.infinity,
          decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              XcomixTheme.modePrimary(adult).withOpacity(0.22),
              const Color(0xFF1A1E33),
              XcomixTheme.panel,
            ],
            stops: const [0.0, 0.55, 1.0],
          ),
        ),
        child: Stack(
          children: [
            Center(
              child: Opacity(
                opacity: 0.55,
                child: Image.asset('assets/logo.png', width: 56, height: 56),
              ),
            ),
            const Positioned.fill(child: ShimmerBox(radius: 0)),
            Positioned(
              left: 16,
              right: 16,
              bottom: 16,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'FEATURED',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 1.6,
                      color: XcomixTheme.modePrimary(adult),
                    ),
                  ),
                  const SizedBox(height: 10),
                  const ShimmerBox(width: 220, height: 18, radius: 9),
                  const SizedBox(height: 8),
                  const ShimmerBox(width: 140, height: 14, radius: 7),
                  const SizedBox(height: 12),
                  const Text(
                    'Loading featured titles…',
                    style: TextStyle(
                      color: XcomixTheme.dimText,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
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

  /// Section 1 — hero slider: unified spotlight matching Anime & Movies.
  /// Page dots follow the mode accent and are TAPPABLE (v1.4.9).
  Widget _heroSlider(bool adult) {
    final hero = _hero;
    if (hero.isEmpty) return const SizedBox.shrink();
    final accent = XcomixTheme.modePrimary(adult);
    return RepaintBoundary(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 2),
        child: Column(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(22),
              child: AspectRatio(
                aspectRatio: 16 / 10.2,
                child: NotificationListener<ScrollNotification>(
                  onNotification: _onHeroScrollNotification,
                  child: PageView.builder(
                    controller: _heroController,
                    itemCount: hero.length,
                    onPageChanged: (page) => _heroIndex.value = page,
                    itemBuilder: (_, i) => _heroSlide(hero[i], adult, i + 1),
                  ),
                ),
              ),
            ),
            if (hero.length > 1) ...[
              const SizedBox(height: 8),
              ValueListenableBuilder<int>(
                valueListenable: _heroIndex,
                builder: (context, heroIndex, _) => Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    for (var i = 0; i < hero.length; i++)
                      GestureDetector(
                        key: ValueKey('hero-dot-$i'),
                        onTap: () {
                          _heroPaused = false;
                          _heroController.animateToPage(
                            i,
                            duration: const Duration(milliseconds: 350),
                            curve: Curves.easeOutCubic,
                          );
                        },
                        behavior: HitTestBehavior.opaque,
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 220),
                          margin: const EdgeInsets.symmetric(horizontal: 3),
                          width: i == heroIndex ? 20 : 6,
                          height: 5,
                          decoration: BoxDecoration(
                            color: i == heroIndex
                                ? accent
                                : Colors.white.withOpacity(0.24),
                            borderRadius: BorderRadius.circular(999),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _heroSlide(Manga m, bool adult, int rank) {
    final cover = heroCoverUrl(m.coverUrl);
    final accent = XcomixTheme.modePrimary(adult);
    final onAccent = adult ? Colors.white : const Color(0xFF0B0D1A);
    final metaLine = [
      if (m.status.isNotEmpty) m.status,
      if (m.latestChapter != null && m.latestChapter!.isNotEmpty)
        'Ch. ${m.latestChapter}',
      ...m.genres.take(2),
    ].join('  ·  ');
    return InkWell(
      onTap: () => _openDetail(m),
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (cover.isNotEmpty)
            Image(
              image: ScrapedImageProvider(cover, cacheWidth: 680),
              fit: BoxFit.cover,
              filterQuality: FilterQuality.low,
              gaplessPlayback: true,
              loadingBuilder: (ctx, child, progress) => progress == null
                  ? child
                  : _heroSlidePlaceholder(shimmer: false),
              errorBuilder: (_, __, ___) =>
                  _heroSlidePlaceholder(shimmer: false),
            )
          else
            _heroSlidePlaceholder(shimmer: false),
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
                    style: TextStyle(
                      color: onAccent,
                      fontSize: 10,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 0.7,
                    ),
                  ),
                ),
                if (m.avgRating != null && m.avgRating! > 0) ...[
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
                          m.avgRating!.toStringAsFixed(1),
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
                if (m.latestChapter != null && m.latestChapter!.isNotEmpty) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                    decoration: BoxDecoration(
                      color: Colors.black.withOpacity(0.62),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      'Ch. ${m.latestChapter}',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w800,
                      ),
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
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  m.title,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  textScaler: MediaQuery.textScalerOf(context)
                      .clamp(maxScaleFactor: 1.15),
                  style: TextStyle(
                    fontSize: _heroTitleFontSize(m.title),
                    fontWeight: FontWeight.w800,
                    color: Colors.white,
                    height: 1.12,
                  ),
                ),
                if (metaLine.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    metaLine,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textScaler: MediaQuery.textScalerOf(context)
                        .clamp(maxScaleFactor: 1.15),
                    style: TextStyle(
                      color: accent,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
                const SizedBox(height: 9),
                Row(
                  children: [
                    ElevatedButton.icon(
                      onPressed: () => _openDetail(m),
                      icon: const Icon(Icons.menu_book_rounded, size: 16),
                      label: const Text('Read Now'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: accent,
                        foregroundColor: onAccent,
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
                    OutlinedButton(
                      onPressed: () => _openDetail(m),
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
                      child: const Text('Details'),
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

  /// Hero title size step-down (v1.4.9): the title spans the full
  /// slide width (~326dp). At 19dp a line holds ~31 chars, at 17dp
  /// ~35, at 16dp ~38 — so a 21-char title fits on ONE line, a
  /// 48-char title on two, and even a 68-char title on two lines,
  /// all inside the 3-line cap with no ellipsis. (Verified by the
  /// v1.4.9 regression test via RenderParagraph.didExceedMaxLines.)
  double _heroTitleFontSize(String title) {
    if (title.length > 48) return 16;
    if (title.length > 32) return 17;
    return 19;
  }

  /// Branded placeholder for a hero slide whose cover is still
  /// loading (or failed): deep panel gradient + centred logo
  /// watermark + shimmer sweep — background ONLY. The slide's own
  /// bottom content (title + meta + Read-now pill, in [_heroSlide])
  /// always paints on top, so the placeholder must NOT repeat the
  /// title: the old version did, and both columns are bottom-anchored
  /// with different heights, so the placeholder's title showed as a
  /// dim grey ghost under the real title, clipped by the Read-now
  /// pill (the "One Piece" ghost in the audit renders; visible on
  /// every slow/failed cover load). [shimmer] is false for the error
  /// case (a failed cover should sit still, not shimmer forever).
  Widget _heroSlidePlaceholder({bool shimmer = true}) {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF1A1E33), Color(0xFF14172A)],
        ),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Center(
            child: Opacity(
              opacity: 0.55,
              child: Image.asset('assets/logo.png', width: 56, height: 56),
            ),
          ),
          if (shimmer) const Positioned.fill(child: ShimmerBox(radius: 0)),
        ],
      ),
    );
  }

  /// Section 2 — Continue Reading 16:9 horizontal history slider matching Anime.
  Widget _continueReadingSection(
      List<({Manga manga, String chapterId})> items, bool adult) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionHeader(title: 'Continue Reading'),
        SizedBox(
          height: 174,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            cacheExtent: 500,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: items.length,
            separatorBuilder: (_, __) => const SizedBox(width: 12),
            itemBuilder: (_, i) {
              final e = items[i];
              return _ContinueReadingCard(
                key: ValueKey(e.manga.id),
                manga: e.manga,
                chapterId: e.chapterId,
                adult: adult,
                isLast: i == items.length - 1,
                onTap: () => _openContinueReading(e.manga, e.chapterId),
              );
            },
          ),
        ),
      ],
    );
  }

  /// Shared horizontal rail of MangaCards.
  ///
  /// [section] scopes the cards' hero tags (v1.7.3): the same title can
  /// appear in Trending Romance, Complete and Latest at once, and two heroes
  /// sharing one tag throw on any route push from Home. No per-card
  /// entrance animation: rails are part of the main scroll surface
  /// and must stay smooth (v1.8.4/v1.8.5).
  Widget _horizontalCarousel(List<Manga> items, String section) {
    return SizedBox(
      height: 210,
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        cacheExtent: 500,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        itemCount: items.length,
        itemBuilder: (_, i) {
          final m = items[i];
          final tag = 'cover-${m.id}-$section';
          return Container(
            width: 118,
            margin: const EdgeInsets.symmetric(horizontal: 4),
            child: MangaCard(
              manga: m,
              heroTag: tag,
              onTap: () => _openDetail(m, heroTag: tag),
            ),
          );
        },
      ),
    );
  }

  Widget _railSkeleton() {
    return SizedBox(
      height: 210,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        physics: const NeverScrollableScrollPhysics(),
        padding: const EdgeInsets.symmetric(horizontal: 16),
        itemCount: 4,
        separatorBuilder: (_, __) => const SizedBox(width: 10),
        itemBuilder: (_, __) => const SizedBox(
          width: 118,
          child: ShimmerCard(),
        ),
      ),
    );
  }

  /// One reachable Home rail (v1.8.5): header + See all, loading
  /// skeleton while its fetch is in flight, inline Retry when it
  /// failed, hidden only when it genuinely has nothing. A rail
  /// failure never blocks Latest or the other rails.
  Widget _railSection({
    required String title,
    required String section,
    required HomeSectionKind kind,
    required List<Manga> items,
    required bool failed,
    required bool adult,
  }) {
    final loading = _railsLoading && items.isEmpty;
    if (items.isEmpty && !failed && !loading) {
      return const SizedBox.shrink();
    }
    if (items.isEmpty && failed) {
      // Invisible failure (v1.8.5): hide cleanly, silent retry runs
      // in the background and the rail appears when it succeeds.
      return const SizedBox.shrink();
    }
    return Column(
      key: ValueKey('home-section-$section'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(
          title: title,
          onSeeAll: items.isEmpty ? null : () => _openSection(kind, title),
        ),
        if (loading) _railSkeleton() else _horizontalCarousel(items, section),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AppStore>();
    // Continue Reading is local and sync: read fresh every build so it
    // updates the moment the reader records a position. It is already
    // mode-filtered in the store (STRICT TWO-MODE).
    final continueItems = store.continueReading();
    final adult = store.adult;
    final hasAnyContent = _recent.isNotEmpty ||
        _completed.isNotEmpty ||
        _romance.isNotEmpty ||
        continueItems.isNotEmpty;
    if ((_initialLoading || _railsLoading) && !hasAnyContent) {
      return _loadingSkeleton(adult);
    }
    if (_initialError && !hasAnyContent) {
      return EmptyState(
          icon: Icons.cloud_off_outlined,
          message: 'Could not load the catalog. Check your connection.',
          detail: _loadError,
          onRetry: _reload);
    }
    // A load that SUCCEEDS with every section empty (v1.5.2): all
    // sources returned nothing, and the old code rendered bare section
    // headers over an empty grid with no explanation at all. Say so,
    // with a Retry — the same EmptyState shape as the error path.
    // Continue Reading can still be non-empty when the catalog is
    // empty (it is local data), so it only applies when that is empty
    // too.
    if (!_initialLoading &&
        !_railsLoading &&
        _recent.isEmpty &&
        _completed.isEmpty &&
        _romance.isEmpty &&
        continueItems.isEmpty) {
      return EmptyState(
        icon: Icons.menu_book_outlined,
        message: 'No titles found right now.',
        onRetry: _reload,
      );
    }
    return RefreshIndicator(
      onRefresh: _reload,
      color: XcomixTheme.modePrimary(adult),
      backgroundColor: XcomixTheme.panel,
      child: CustomScrollView(
        controller: _scroll,
        cacheExtent: 480,
        slivers: [
          // Reload in flight with data on screen (v1.5.2): a Retry tap
          // otherwise gives no feedback at all while the fetch runs —
          // the stale notice is gone (the reload cleared the error)
          // and the content just sits there. A thin progress bar under
          // the mode switch says the reload is running. Pull-to-refresh
          // has its own spinner and the first load shows the skeleton
          // instead, so this only ever appears for a reload.
          if (_initialLoading && _recent.isNotEmpty)
            const SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: LinearProgressIndicator(),
              ),
            ),
          // Reload failure over saved titles is invisible (v1.8.5):
          // content stays clean, silent retry runs in background.
          // 0. Hero slider (branded placeholder while Trending
          // Romance loads — it feeds the hero, v1.8.6).
          SliverToBoxAdapter(
            child: _hero.isEmpty && (_railsLoading || _initialLoading)
                ? Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 2),
                    child: _heroLoadingCard(adult),
                  )
                : _heroSlider(adult),
          ),
          const SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(16, 12, 16, 2),
              child: MediaSwitcher(),
            ),
          ),
          // 1. Continue Reading (hidden when empty).
          if (continueItems.isNotEmpty)
            SliverToBoxAdapter(
                child: FadeSlideIn(
                    index: 1,
                    child: _continueReadingSection(continueItems, adult))),
          // 2. Trending Romance rail + See all (the one trending
          // rail, v1.8.6).
          SliverToBoxAdapter(
            child: FadeSlideIn(
              index: 2,
              child: _railSection(
                title: 'Trending Romance',
                section: 'romance',
                kind: HomeSectionKind.trendingRomance,
                items: _romance,
                failed: _romanceFailed,
                adult: adult,
              ),
            ),
          ),
          // 3. Complete rail + See all.
          SliverToBoxAdapter(
            child: FadeSlideIn(
              index: 3,
              child: _railSection(
                title: 'Complete',
                section: 'complete',
                kind: HomeSectionKind.complete,
                items: _completed,
                failed: _completedFailed,
                adult: adult,
              ),
            ),
          ),
          // 4. Latest LAST: the endless grid can no longer bury the
          // rails above it (v1.8.5).
          const SliverToBoxAdapter(child: SectionHeader(title: 'Latest')),
          if (_initialLoading && _recent.isEmpty)
            const SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(16, 18, 16, 6),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2.4),
                    ),
                    SizedBox(width: 10),
                    Text(
                      'Loading latest titles…',
                      style:
                          TextStyle(color: XcomixTheme.dimText, fontSize: 13),
                    ),
                  ],
                ),
              ),
            ),
          MangaSliverGrid(
            items: _recent,
            heroTagSection: 'latest',
            onTap: (m, tag) => _openDetail(m, heroTag: tag),
          ),
          if (_loadingMore)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 18, 16, 6),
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
                      style:
                          TextStyle(color: XcomixTheme.dimText, fontSize: 13),
                    ),
                  ],
                ),
              ),
            ),
          if (_loadMoreFailed && _hasMore && _latestSilentRetry.pending)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 18, 16, 6),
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
                      style:
                          TextStyle(color: XcomixTheme.dimText, fontSize: 13),
                    ),
                  ],
                ),
              ),
            ),
          if (!_hasMore && _recent.isNotEmpty)
            const SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Center(
                  child: Text(
                    'You are all caught up',
                    style: TextStyle(color: XcomixTheme.dimText),
                  ),
                ),
              ),
            ),
          // v1.8.9: clear the floating nav (content scrolls under it).
          const SliverToBoxAdapter(
              child: SizedBox(height: 24 + kFloatingNavClearance)),
        ],
      ),
    );
  }
}

/// One Continue Reading card (v1.4.9, Issue 7 — "The Young Mas…"
/// card showed a blank/logo cover).
///
/// ROOT CAUSE: the snapshot recorded by [AppStore.recordContinue] can
/// carry an empty or stale cover URL (the reader records the Manga it
/// was opened with, and E's source hardening only stops NEW snapshots
/// going stale). The old card rendered that URL as-is, so the tile
/// stayed broken forever.
///
/// FIX: when the snapshot's cover is empty, or the cover image fails
/// to load, the card re-resolves the title once via `catalog.detail`
/// and persists the refreshed snapshot with
/// `store.recordContinue(refreshedManga, chapterId)` — Home rebuilds
/// from the store and the card shows the real cover. One attempt per
/// distinct bad cover URL, so a persistently broken title never
/// retries on every rebuild; a failed re-resolve silently leaves the
/// branded fallback tile and the card still opens the reader.
class _ContinueReadingCard extends StatefulWidget {
  const _ContinueReadingCard({
    super.key,
    required this.manga,
    required this.chapterId,
    required this.adult,
    required this.isLast,
    required this.onTap,
  });

  final Manga manga;
  final String chapterId;
  final bool adult;
  final bool isLast;
  final VoidCallback onTap;

  @override
  State<_ContinueReadingCard> createState() => _ContinueReadingCardState();
}

class _ContinueReadingCardState extends State<_ContinueReadingCard> {
  /// Cover URL an attempt was already made for.
  String? _attemptedCover;
  bool _resolving = false;

  @override
  void initState() {
    super.initState();
    if (widget.manga.coverUrl.isEmpty) _scheduleReresolve();
  }

  @override
  void didUpdateWidget(_ContinueReadingCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.manga.coverUrl != oldWidget.manga.coverUrl &&
        widget.manga.coverUrl.isEmpty) {
      _scheduleReresolve();
    }
  }

  void _scheduleReresolve() {
    WidgetsBinding.instance.addPostFrameCallback((_) => _reresolve());
  }

  Future<void> _reresolve() async {
    if (!mounted || _resolving) return;
    final cover = widget.manga.coverUrl;
    if (_attemptedCover == cover) return;
    _attemptedCover = cover;
    _resolving = true;
    try {
      final store = context.read<AppStore>();
      // v1.7.4: the background re-resolve had NO deadline — the
      // catalog's stacked fallback chain can run for minutes.
      // 90s, like the detail screen's own deadline: a timeout
      // lands in the catch below and keeps the fallback tile.
      final detail = await store.catalog
          .detail(widget.manga)
          .timeout(const Duration(seconds: 90));
      if (!mounted) return;
      final fresh = detail.manga;
      // Only accept a refresh for the SAME title: a fallback detail
      // for a different id must never overwrite (or duplicate) this
      // snapshot — recordContinue keys by manga id.
      if (fresh.id == widget.manga.id &&
          fresh.coverUrl.isNotEmpty &&
          fresh.coverUrl != cover) {
        await store.recordContinue(fresh, widget.chapterId);
        // The detail load succeeded: keep its chapter list too, so a
        // later failed detail open for this title still shows its
        // chapters (v1.7.1 saved chapter lists).
        await store.saveChapterList(fresh.id, detail.chapters);
      }
    } catch (_) {
      // Leave the fallback tile; the card still opens the reader.
      // Never surface source errors from a background refresh.
    } finally {
      _resolving = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final adult = widget.adult;
    final accent = XcomixTheme.modePrimary(adult);
    final chapterNumber = chapterNumberFromId(widget.chapterId);
    final isNovel = context.read<AppStore>().isNovel;
    final label = chapterNumber.isNotEmpty
        ? 'Chapter $chapterNumber'
        : 'Continue reading';
    return SizedBox(
      width: 224,
      child: PressScale(
        child: InkWell(
          onTap: widget.onTap,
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
                      ScrapedImage(
                        url: widget.manga.coverUrl,
                        width: 224,
                        height: 126,
                        cacheWidth: 360,
                        filterQuality: FilterQuality.low,
                        fit: BoxFit.cover,
                        fallbackLabel: coverFallbackInitial(widget.manga.title),
                        onError: _scheduleReresolve,
                      ),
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
                          Icons.menu_book_rounded,
                          color: Colors.white,
                          size: 34,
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
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            isNovel ? 'NOVEL' : 'MANGA',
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
                          label,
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
                          value: 1.0,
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
                widget.manga.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textScaler:
                    MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.15),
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
  }
}
