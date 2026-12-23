import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../catalog.dart';
import '../fx.dart';
import '../models.dart';
import '../sources/common.dart';
import '../store.dart';
import '../theme.dart';
import '../widgets.dart';
import 'detail.dart';

/// Client-side filter predicate for one loaded title (v1.4.9, item 12).
///
/// INCLUDE is enforced source-side (the load path fetches one
/// browseGenre listing per included genre and unions them), so this
/// covers exclude + status + type — plus a secondary include guard
/// for titles that actually carry genre data: an item WITH genres
/// that matches none of the included genres is dropped, while an
/// item with NO genre data passes (its membership was already
/// established source-side by the listing it came from; dropping
/// genre-less items would empty the grid, since most listings carry
/// no per-card genres).
///
/// Genre match is by slug ([genreSlug] of the title's genre names),
/// so display names ('Big Breasts') match chip slugs ('big-breasts').
/// Status values are the listing statuses ('Ongoing' / 'Completed' /
/// 'Hiatus'); type is the source type label ('Manga' / 'Manhua' /
/// 'Manhwa' / 'Gallery').
bool browseFilterMatches(
  Manga m, {
  Set<String> included = const {},
  Set<String> excluded = const {},
  String status = 'all',
  String type = 'all',
}) {
  if (included.isNotEmpty && m.genres.isNotEmpty) {
    final slugs = m.genres.map(genreSlug).toSet();
    if (slugs.intersection(included).isEmpty) return false;
  }
  if (excluded.isNotEmpty) {
    final slugs = m.genres.map(genreSlug).toSet();
    if (slugs.intersection(excluded).isNotEmpty) return false;
  }
  if (status != 'all' && m.status != status) return false;
  if (type != 'all' && m.type != type) return false;
  return true;
}

/// One raw catalog browse call, normalised to (items, hasMore,
/// partial) — see [_BrowseScreenState._fetchPage].
///
/// Test seam (v1.5.1): [BrowseScreen.pageFetch], when set, replaces
/// the catalog call with the injected implementation. It exists so
/// tests can script arbitrary page shapes (short pages, partial
/// pages, empty pages) without a live catalog. The production path
/// calls the real browsePage(), which returns ({items, total,
/// hasMore, partial, failedSources}); the screen reads `partial`
/// from that record via _readPartial (see test (e) in
/// browse_v151_load_more_test.dart for the real-path proof).
/// Production code never sets [BrowseScreen.pageFetch] (null = the
/// real catalog call, with the 60s timeout).
typedef BrowsePageFetch = Future<
        ({
          List<Manga> items,
          bool hasMore,
          bool partial,
        })>
    Function({
  required AppStore store,
  required int page,
  required String? genre,
});

/// (multi-select genres with include/exclude, sort, status, type),
/// title grid.
/// - Safe mode: adult titles never appear (adult flag off, safe genres).
/// - 18+ mode with "adult" chooser: adult_only, adult genre chips.
/// - v1.4.9, item 12: the old single-select genre chip row is gone —
/// the filter hub (hamburger/tune button + bottom sheet) is the ONE
/// genre control, so two genre controls can never disagree. Genres
/// are three-state (include / exclude / neither); include loads the
/// union of the included genres' listings, exclude hides any loaded
/// title carrying an excluded genre.
class BrowseScreen extends StatefulWidget {
  const BrowseScreen({super.key, this.pageFetch});

  /// Test seam (v1.5.1) — see [BrowsePageFetch]. Production call
  /// sites leave this null.
  final BrowsePageFetch? pageFetch;

  @override
  State<BrowseScreen> createState() => _BrowseScreenState();
}

class _BrowseScreenState extends State<BrowseScreen> {
  static const _pageSize = 48;

  /// Hard deadline for ONE title-list load (v1.4.7, Issue 1): the
  /// catalog call has no deadline of its own. Each source fetch is
  /// 40s-bounded, but without an overall bound a stalled listing
  /// could sit on the shimmer grid indefinitely. At 60s the screen
  /// gives up and shows the error state with Retry instead — the
  /// same deadline the reader and detail screen use, so a
  /// slow-but-alive source recovers via Retry. The genre chips
  /// already have their own 15s deadline above.
  static const _kBrowseLoadTimeout = Duration(seconds: 60);

  /// Sort orders sent to catalog.browsePage(). null = catalog default (latest).
  static const _sortOptions = <({String? order, String label})>[
    (order: null, label: 'Latest'),
    (order: 'popular', label: 'Most popular'),
    (order: 'title', label: 'A–Z'),
  ];

  List<Genre> _genres = [];
  String? _order; // null = Latest
  // v1.4.9, item 12 — applied filter facets (staged in the sheet,
  // committed on Apply). Genre slugs; status 'all' | 'Ongoing' |
  // 'Completed'; type 'all' | 'Manga' | 'Manhua' | 'Manhwa' | 'Gallery'.
  final Set<String> _includedGenres = {};
  final Set<String> _excludedGenres = {};
  String _statusFilter = 'all';
  String _typeFilter = 'all';
  final List<Manga> _items = [];

  /// Manga ids already shown in [_items] (v1.7.2): a site's paged
  /// listings overlap, so a title can come back on the next catalog
  /// page — the key is the manga id (`source--slug`), so the same
  /// title from a DIFFERENT source (different id) still shows.
  /// Merged into [_seenIds] only when a page is committed to [_items]
  /// (see [_fetchFilledPage]): a failed load must never mark titles
  /// seen, or they would be lost forever.
  final Set<String> _seenIds = {};
  final ScrollController _scroll = ScrollController();
  bool _loadingGenres = true;
  bool _loading = false;
  bool _loadingMore = false;
  bool _loadMoreFailed = false;
  bool _nearBottom = false;

  /// Cursor-session identity for catalog pagination (v1.8.4).
  /// Every reset gets a fresh session so Browse never shares
  /// cursors with Home/Similar or with its own previous filter.
  static int _nextCursorSession = 0;
  int _cursorSession = _nextCursorSession++;

  /// Load generation (v1.8.2): filter/chooser resets bump this so
  /// a stale in-flight load cannot append the wrong partition's
  /// titles into the cleared grid.
  int _loadGeneration = 0;
  bool _error = false;
  String? _errorDetail;
  bool _hasMore = true;
  // Next browse page to fetch (v1.4.9: replaces the old
  // `_offset ~/ _pageSize` arithmetic, which could re-fetch a page
  // when a filtered page came back short).
  int _nextPage = 0;
  // True once the first title load has finished (success or error).
  // The grid shows the shimmer while the first load is pending — never
  // the "No titles found." empty state before any load has happened
  // (v1.4.1: the screen showed shimmer chips AND the empty state at
  // the same time while genres were still loading).
  bool _firstLoadDone = false;

  /// True when the most recent title load came back PARTIAL — some
  /// sources failed. Invisible to the user (v1.8.5): it only arms
  /// the silent background retry below. Cleared on a clean load
  /// and on any filter/chooser reset.
  bool _partialResults = false;

  /// Silent auto-retry for partial failures (v1.8.5): never shown.
  final SilentRetry _silentRetry = SilentRetry();

  /// Backfill cap (v1.5.1, task 3): how many EXTRA catalog pages
  /// one user-visible page may fetch to backfill titles dropped by
  /// the client-side filters (exclude/status/type). Bounded so a
  /// filter that matches almost nothing cannot loop unboundedly on
  /// a slow connection: 1 initial fetch + at most this many extra.
  static const _kMaxBackfillFetches = 6;

  String? _chooser; // 'safe' | 'adult' | null
  // Media+mode the grid was loaded for (v1.9.2): a media switch
  // must rebuild Browse instantly even if this state survives.
  String? _mediaForLoad;
  bool _chooserDismissed = false;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_maybeLoadMore);
    TabScrollTop.register(1, _scroll);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _chooser = context.read<AppStore>().browseContent;
      // Titles and genres load INDEPENDENTLY (v1.4.1): the title grid
      // must never wait on the genre fetch — if genres stall or fail,
      // the titles still load and the chips simply stay hidden.
      _loadGenres();
      _load();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final store = context.watch<AppStore>();
    final key = '${store.media.name}-${store.adult}';
    if (_mediaForLoad == null) {
      _mediaForLoad = key;
      return;
    }
    if (key != _mediaForLoad) {
      _mediaForLoad = key;
      _chooser = store.browseContent;
      _includedGenres.clear();
      _excludedGenres.clear();
      _genres = [];
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _loadGenres();
        _resetAndLoad();
      });
    }
  }

  void _maybeLoadMore() {
    if (!_scroll.hasClients) return;
    final position = _scroll.position;
    final threshold = position.viewportDimension * 1.5 > 1600
        ? position.viewportDimension * 1.5
        : 1600.0;
    final nearBottom = position.pixels >= position.maxScrollExtent - threshold;
    final showEndFooter = nearBottom && !_hasMore && _items.isNotEmpty;
    if (showEndFooter != _nearBottom && mounted) {
      setState(() => _nearBottom = showEndFooter);
    }
    if (nearBottom && !_loadingMore && !_loading && _hasMore) {
      _loadMore();
    }
  }

  /// After a page lands, the grid may still be shorter than the
  /// viewport (few adult titles, heavy client filtering) or the
  /// user may already be parked at the bottom, so no further
  /// scroll event would ever fire. Re-check once layout settles.
  /// Only auto-continue when the last fetch made progress; a
  /// zero-progress page shows the footer Retry instead of looping.
  void _schedulePrefetchCheck({required bool madeProgress}) {
    if (!madeProgress || _loadMoreFailed) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _maybeLoadMore();
    });
  }

  bool get _in18Mode => context.read<AppStore>().adult;

  /// Effective content: in 18+ app mode the chooser picks safe vs 18+ titles.
  /// In safe app mode everything is safe-only.
  String get _effectiveContent {
    if (!_in18Mode) return 'safe';
    return _chooser ?? 'safe';
  }

  /// Genre fetch for one partition, guarded: a failed/timed-out genre
  /// index yields an empty list instead of failing the whole load
  /// (genres are a filter nicety, never a gate — see _loadGenres).
  Future<List<Genre>> _guardedGenres(AppStore store, bool adult) async {
    try {
      return await store.catalog
          .genres(adult: adult)
          .timeout(const Duration(seconds: 15));
    } catch (_) {
      return const [];
    }
  }

  /// Genre chips are a filter nicety, never a gate: they load on their
  /// own, time out after 15s, and a failure leaves the chips hidden
  /// while the title grid (loaded independently) still shows titles.
  /// The old flow chained titles behind genres, so a slow/failed
  /// genre fetch left Browse empty forever (v1.4.1).
  ///
  /// v1.5.2: in adult app mode BOTH partitions are fetched. The
  /// catalog is mode-pure per call — genres(adult: true) returns only
  /// adult sources' genres — so the old single call
  /// genres(adult: store.adult) left the Safe chooser with NO genres
  /// at all in adult mode (the filter sheet said "Genres could not
  /// be loaded"). Each partition is guarded separately, so one dead
  /// genre index never takes the other partition down with it.
  ///
  /// Returns the loaded list (v1.7.4): the filter sheet's Retry
  /// re-runs this and shows the result in place — the sheet is a
  /// separate route, so the parent's setState cannot refresh it.
  Future<List<Genre>> _loadGenres() async {
    final store = context.read<AppStore>();
    setState(() => _loadingGenres = true);
    try {
      final List<Genre> gs;
      if (store.adult) {
        final results = await Future.wait([
          _guardedGenres(store, false),
          _guardedGenres(store, true),
        ]);
        final seen = <String>{};
        gs = [
          for (final g in [...results[0], ...results[1]])
            if (seen.add('${g.partition}:${g.slug}')) g,
        ];
      } else {
        gs = await _guardedGenres(store, false);
      }
      if (!mounted) return gs;
      setState(() {
        _genres = gs;
        _loadingGenres = false;
      });
      return gs;
    } catch (_) {
      // Genres failed or timed out: hide the chips, keep the titles.
      // Never surface this as a screen error and never show the raw
      // error (catalog errors embed the source URL — v1.3.2 absolute
      // rule: no source names anywhere). Re-probe connectivity so the
      // offline banner appears promptly when the device is offline
      // (v1.4.1 offline fix).
      store.noteLoadFailed();
      if (mounted) {
        setState(() => _loadingGenres = false);
      }
      return const [];
    }
  }

  List<Genre> get _visibleGenres {
    if (_effectiveContent == 'adult') {
      return _genres.where((g) => g.partition == 'adult').toList();
    }
    return _genres.where((g) => g.partition == 'safe').toList();
  }

  void _resetAndLoad() {
    _silentRetry.reset();
    _loadGeneration++;
    _cursorSession = _nextCursorSession++;
    setState(() {
      _items.clear();
      _seenIds.clear();
      _nextPage = 0;
      _hasMore = true;
      _error = false;
      _errorDetail = null;
      _partialResults = false;
      _loadMoreFailed = false;
    });
    _load();
  }

  /// Partial failure is invisible (v1.8.5 user rule): schedule a
  /// quiet background retry that merges whatever the failed sources
  /// deliver next time. No banner, no Retry button over content.
  void _scheduleSilentRetry() {
    if (!_partialResults && !_loadMoreFailed) {
      _silentRetry.reset();
      return;
    }
    _silentRetry.schedule(() {
      if (mounted && !_loading && !_loadingMore) {
        _loadMore(force: true);
      }
    });
  }

  /// Whether a catalog page result reports failed sources (v1.5.1).
  ///
  /// browsePage() returns ({items, total, hasMore, partial,
  /// failedSources}): `partial` is true when any source failed on
  /// this call (after its retry) and `failedSources` names those
  /// sources' keys. This probe reads `partial` first, and also
  /// accepts a `partialResults` / `hasPartialResults` bool or a
  /// non-empty `failedSources` list/count, so scripted page-fetch
  /// records and future catalog shapes are picked up with no
  /// change. A missing field means "not partial" — the screen
  /// never shows the notice on a guess.
  static bool _readPartial(dynamic result) {
    try {
      final v = result.partial;
      if (v is bool) return v;
    } catch (e) { debugPrint('ignored error: $e'); }
    try {
      final v = result.partialResults;
      if (v is bool) return v;
    } catch (e) { debugPrint('ignored error: $e'); }
    try {
      final v = result.hasPartialResults;
      if (v is bool) return v;
    } catch (e) { debugPrint('ignored error: $e'); }
    try {
      final v = result.failedSources;
      if (v is List && v.isNotEmpty) return true;
      if (v is int && v > 0) return true;
    } catch (e) { debugPrint('ignored error: $e'); }
    return false;
  }

  /// Display name for a genre slug (from the loaded genre list),
  /// or '' when the slug is not in the list. Prefers the effective
  /// content's partition (v1.5.2): a slug can exist in both
  /// partitions under different display names, now that _loadGenres
  /// loads both partitions in adult mode.
  String _genreDisplayName(String slug) {
    for (final g in _genres) {
      if (g.slug == slug && g.partition == _effectiveContent) {
        return g.name;
      }
    }
    for (final g in _genres) {
      if (g.slug == slug) return g.name;
    }
    return '';
  }

  /// The loaded [Genre] for [slug], or null when the genre list
  /// has not loaded (yet). Passed to browsePage() as genreObj so
  /// the catalog can send each source ITS OWN slug (Genre
  /// .slugsBySource) instead of the merged slug verbatim; null
  /// falls back to the catalog's cached resolution / verbatim slug.
  /// Prefers the effective content's partition (v1.5.2): the same
  /// slug can exist in both partitions with different per-source
  /// slugs, now that _loadGenres loads both in adult mode.
  Genre? _genreForSlug(String slug) {
    for (final g in _genres) {
      if (g.slug == slug && g.partition == _effectiveContent) return g;
    }
    for (final g in _genres) {
      if (g.slug == slug) return g;
    }
    return null;
  }

  /// One raw browse call for [page] of [genre] (null = unfiltered),
  /// normalised to (items, hasMore, partial). The production path
  /// calls catalog.browsePage() under the 60s load timeout and
  /// reads hasMore from its ({items, total, hasMore, partial,
  /// failedSources}) record — true when ANY source has further
  /// pages, never the merged-count heuristic (v1.5.1). The test seam
  /// ([BrowseScreen.pageFetch]) replaces the call.
  ///
  /// NOTE on browsePage()'s genre state: the catalog keeps
  /// per-genre fill-up cursors keyed by partition|genre|order, and
  /// page 0 RESETS them. The screen must therefore call pages in
  /// strict sequence (0, 1, 2, ...) per genre and never re-fetch
  /// page 0 for the same filter — the [_nextPage] mechanism in
  /// [_fetchFilledPage] guarantees exactly that.
  Future<({List<Manga> items, bool hasMore, bool partial})> _fetchPage(
    AppStore store, {
    required int page,
    required String? genre,
  }) async {
    final fetch = widget.pageFetch;
    if (fetch != null) {
      return fetch(store: store, page: page, genre: genre);
    }
    final r = await store.catalog
        .browsePage(
          page: page,
          limit: _pageSize,
          genre: genre,
          adult: store.adult,
          adultOnly: _effectiveContent == 'adult',
          order: _order,
          genreObj: genre == null ? null : _genreForSlug(genre),
          cursorScope: 'browse-$_cursorSession',
        )
        .timeout(_kBrowseLoadTimeout);
    return (items: r.items, hasMore: r.hasMore, partial: _readPartial(r));
  }

  /// One page of the current filter (v1.4.9, item 12; v1.5.1 hasMore
  /// / partial).
  ///
  /// No included genres: the old single browse() call (latest /
  /// popular / A–Z by [_order]).
  ///
  /// Included genres: one browseGenre call per included slug
  /// (sequential, not parallel — kinder to the user's slow
  /// connection and to source rate limits), unioned by manga id.
  /// A title found under two included genres appears once and is
  /// stamped with both genre names (it genuinely carries them —
  /// each listing it came from IS that genre — which is also what
  /// makes the client-side exclude meaningful for these items).
  /// One failed genre contributes nothing; only a TOTAL failure
  /// (every genre call failed) throws, so the screen shows the
  /// error state with Retry instead of an empty grid.
  ///
  /// hasMore / partial (v1.5.1): hasMore is the catalog's own
  /// answer — true when ANY source (or, with genres, ANY genre
  /// call) has further pages — NEVER the merged-count heuristic
  /// (the old `items.length >= _pageSize` stranded the user on one
  /// source's first page whenever a short page came back). partial
  /// is true when ANY call reported failed sources, so the screen
  /// can say so instead of showing a partial set as complete.
  ///
  /// NOTE: with a genre set, catalog.browsePage() ignores the
  /// 'popular' sort (each source serves its genre listing in its
  /// own order); the 'A–Z' sort still applies to the merged list.
  Future<({List<Manga> items, bool hasMore, bool partial})> _loadFilteredPage(
      AppStore store, int page) async {
    if (_includedGenres.isEmpty) {
      return _fetchPage(store, page: page, genre: null);
    }
    final byId = <String, Manga>{};
    var anyOk = false;
    var hasMore = false;
    var partial = false;
    for (final slug in _includedGenres) {
      try {
        final pageResult = await _fetchPage(store, page: page, genre: slug);
        anyOk = true;
        if (pageResult.hasMore) hasMore = true;
        if (pageResult.partial) partial = true;
        final display = _genreDisplayName(slug);
        for (final m in pageResult.items) {
          final existing = byId[m.id];
          if (existing == null) {
            byId[m.id] = display.isEmpty ? m : _stampGenre(m, display);
          } else if (display.isNotEmpty) {
            byId[m.id] = _stampGenre(existing, display);
          }
        }
      } catch (_) {
        // One dead genre must not kill the others (fail-skip).
        // A genre call that throws outright is also a partial
        // result, not a complete one.
        partial = true;
        continue;
      }
    }
    if (!anyOk) throw const CatalogUnavailableException();
    var items = byId.values.toList();
    // v1.5.2: with included genres the catalog serves each genre
    // listing in its own order and ignores 'popular' (see the NOTE
    // above) — so the screen sorts the merged page itself. 'A–Z'
    // is sorted here too, keeping the two orders consistent when
    // backfill pages merge (the catalog also sorts it; sorting twice
    // is a no-op).
    if (_order == 'popular') {
      items.sort((a, b) => b.views.compareTo(a.views));
    } else if (_order == 'title') {
      items.sort(
          (a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
    }
    return (items: items, hasMore: hasMore, partial: partial);
  }

  /// Copy of [m] carrying [genreName] in its genre list (no-op when
  /// it already does). Manga has no copyWith, so every field is
  /// carried over explicitly.
  Manga _stampGenre(Manga m, String genreName) {
    if (m.genres.contains(genreName)) return m;
    return Manga(
      id: m.id,
      slug: m.slug,
      title: m.title,
      coverUrl: m.coverUrl,
      status: m.status,
      type: m.type,
      isAdult: m.isAdult,
      views: m.views,
      chapterCount: m.chapterCount,
      avgRating: m.avgRating,
      latestChapter: m.latestChapter,
      lastChapterAt: m.lastChapterAt,
      updatedAt: m.updatedAt,
      followsCount: m.followsCount,
      source: m.source,
      sourceUrl: m.sourceUrl,
      genres: [...m.genres, genreName],
    );
  }

  /// Client-side facets over one loaded page (exclude + status +
  /// type, and the include guard for items that carry genre data —
  /// see [browseFilterMatches]).
  List<Manga> _applyClientFilters(List<Manga> loaded) => loaded
      .where(
        (m) => browseFilterMatches(
          m,
          included: _includedGenres,
          excluded: _excludedGenres,
          status: _statusFilter,
          // v1.6.1: never filter adult results by type (see
          // [_effectiveTypeFilter] — a stale safe-mode type is 'all'
          // here, so the adult grid is unfiltered).
          type: _effectiveTypeFilter,
        ),
      )
      .toList();

  /// Fetch catalog pages starting at [startPage] until one
  /// user-visible page is filled (v1.5.1, task 3).
  ///
  /// Each fetched page is client-filtered (exclude/status/type) and
  /// the filtered titles accumulate. When the filters shrink a page
  /// below [_pageSize] and the catalog says there are more pages,
  /// the NEXT page is fetched to backfill — up to
  /// [_kMaxBackfillFetches] extra fetches per user-visible page,
  /// then it stops cleanly with whatever matched. Stops early when
  /// a full page is collected or the catalog reports no more pages.
  /// [nextPage] is the next catalog page to fetch (the v1.4.9
  /// mechanism: pages are never re-fetched, even when a page came
  /// back short). [partial] is true when ANY fetched page reported
  /// failed sources.
  ///
  /// v1.7.2: the same dedup as Home's Latest list — a site's paged
  /// listings overlap, so a title can come back on the next catalog
  /// page (the genre fill-up buffers have the same exposure: a
  /// source's next page repeats titles its previous page already
  /// served, and the buffer hands them back). Each fetched page is
  /// filtered against the already-shown ids ([_seenIds]) and the ids
  /// collected in THIS call, before it joins `collected` — so the
  /// backfill loop above naturally keeps fetching until the page
  /// holds [_pageSize] NEW titles (bounded by the cap). Ids are
  /// merged into [_seenIds] only by [_load]/[_loadMore] on commit,
  /// never here: a failed load must not mark titles seen.
  Future<
      ({
        List<Manga> items,
        bool hasMore,
        bool partial,
        int nextPage,
      })> _fetchFilledPage(AppStore store, int startPage) async {
    final collected = <Manga>[];
    final seenInCall = <String>{};
    var page = startPage;
    var hasMore = true;
    var partial = false;
    var extraFetches = 0;
    while (true) {
      final ({List<Manga> items, bool hasMore, bool partial}) r;
      try {
        r = await _loadFilteredPage(store, page);
      } catch (_) {
        // A later backfill page failing must not discard titles
        // already collected from a partial first page. Keep them,
        // report partial, and leave nextPage on the failed page so
        // footer Retry / load-more tries it again.
        if (collected.isEmpty) rethrow;
        return (
          items: collected,
          hasMore: true,
          partial: true,
          nextPage: page,
        );
      }
      page += 1;
      if (r.partial) partial = true;
      hasMore = r.hasMore;
      collected.addAll(_applyClientFilters(r.items).where((m) {
        if (_seenIds.contains(m.id) || seenInCall.contains(m.id)) {
          return false;
        }
        seenInCall.add(m.id);
        return true;
      }));
      if (collected.length >= _pageSize) break;
      if (!hasMore) break;
      if (extraFetches >= _kMaxBackfillFetches) break;
      extraFetches += 1;
    }
    return (
      items: collected,
      hasMore: hasMore,
      partial: partial,
      nextPage: page,
    );
  }

  Future<void> _load() async {
    final store = context.read<AppStore>();
    final generation = _loadGeneration;
    setState(() => _loading = true);
    try {
      final r = await _fetchFilledPage(store, 0);
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _items.addAll(r.items);
        _seenIds.addAll(r.items.map((m) => m.id));
        _nextPage = r.nextPage;
        _hasMore = r.hasMore;
        _partialResults = r.partial;
        _loading = false;
        _firstLoadDone = true;
        _loadMoreFailed = false;
      });
      _schedulePrefetchCheck(madeProgress: r.items.isNotEmpty);
      _scheduleSilentRetry();
    } on TimeoutException {
      if (generation != _loadGeneration) return;
      // The title load hit its deadline (see _kBrowseLoadTimeout).
      // Never sit on shimmer: show the error state with Retry. The
      // text is fixed here, not passed through userFacingError: the
      // raw TimeoutException text is techy noise.
      if (mounted) {
        setState(() {
          _loading = false;
          _firstLoadDone = true;
          _error = true;
          _partialResults = false;
          _errorDetail = 'Loading timed out. Please try again.';
        });
      }
      store.noteLoadFailed();
    } catch (e) {
      if (generation != _loadGeneration) return;
      if (mounted) {
        setState(() {
          _loading = false;
          _firstLoadDone = true;
          _error = true;
          _partialResults = false;
          // Never show the raw error: catalog errors embed the source
          // URL (v1.3.2 absolute rule — no source names anywhere).
          _errorDetail = userFacingError(e);
        });
      }
      // A failed load is an ERROR state with Retry, never an empty
      // result: catalog.browse() throws CatalogUnavailableException
      // when every source fails (v1.4.1 offline fix). Re-probe
      // connectivity so the offline banner appears promptly.
      store.noteLoadFailed();
    }
  }

  Future<void> _loadMore({bool force = false}) async {
    if (_loadingMore || _loading || (!_hasMore && !force)) return;
    final store = context.read<AppStore>();
    final generation = _loadGeneration;
    setState(() {
      _loadingMore = true;
      _loadMoreFailed = false;
    });
    try {
      final r = await _fetchFilledPage(store, _nextPage);
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _items.addAll(r.items);
        _seenIds.addAll(r.items.map((m) => m.id));
        _nextPage = r.nextPage;
        _hasMore = r.hasMore;
        // The most recent load decides the notice: a clean page
        // clears a stale notice, a partial page raises it.
        _partialResults = r.partial;
        _loadingMore = false;
        // A zero-progress page with hasMore still true (every new
        // title was filtered/duplicate, or sources failed) must not
        // silently strand the user at the bottom: surface Retry.
        _loadMoreFailed = r.items.isEmpty && r.hasMore;
      });
      _schedulePrefetchCheck(madeProgress: r.items.isNotEmpty);
      _scheduleSilentRetry();
    } catch (_) {
      if (generation != _loadGeneration) return;
      if (mounted) {
        setState(() {
          _loadingMore = false;
          // Load-more failing keeps the loaded titles on screen and
          // raises the partial notice (with Retry) instead of
          // failing silently — the next pages may still be
          // fetchable. _hasMore stays true so scrolling retries too.
          _partialResults = true;
          _loadMoreFailed = true;
        });
      }
      _scheduleSilentRetry();
      // The probe only decides whether the offline banner shows.
      store.noteLoadFailed();
    }
  }

  /// Effective type facet (v1.6.1): TYPE does nothing in adult mode —
  /// adult listings carry only their source default (Gallery/Manhwa)
  /// and the section is hidden there — so a type picked in safe mode
  /// must never filter adult results. Every consumer reads this,
  /// never [_typeFilter] directly, so a stale safe-mode selection is
  /// ignored the moment the effective content becomes adult,
  /// whichever path got it there (chooser switch, app-mode switch,
  /// sheet Apply). [_setChooser] also clears the stored value on a
  /// switch to adult, so the stale selection does not linger.
  String get _effectiveTypeFilter =>
      _effectiveContent == 'adult' ? 'all' : _typeFilter;

  /// Number of active filter facets, for the badge on the filter
  /// button (genres in/out + status + type; sort is not a filter).
  int get _activeFilterCount =>
      _includedGenres.length +
      _excludedGenres.length +
      (_statusFilter == 'all' ? 0 : 1) +
      (_effectiveTypeFilter == 'all' ? 0 : 1);

  /// One-line summary of the active filters for the filter row
  /// ('+Action · -Anal · Completed · Most popular', or just the
  /// sort label when nothing is filtered).
  String _filterSummary() {
    final parts = <String>[];
    for (final slug in _includedGenres) {
      final name = _genreDisplayName(slug);
      parts.add('+${name.isEmpty ? slug : name}');
    }
    for (final slug in _excludedGenres) {
      final name = _genreDisplayName(slug);
      parts.add('-${name.isEmpty ? slug : name}');
    }
    if (_statusFilter != 'all') parts.add(_statusFilter);
    if (_effectiveTypeFilter != 'all') parts.add(_effectiveTypeFilter);
    final sortLabel = _sortOptions
        .firstWhere((o) => o.order == _order, orElse: () => _sortOptions.first)
        .label;
    parts.add(sortLabel);
    return parts.join(' · ');
  }

  /// Type options for the filter sheet, from the EFFECTIVE content
  /// (v1.5.0, Item 4b): the types titles in the mode actually carry —
  /// listing type AND detail-parsed type, not just the listing
  /// default. (v1.6.1: the adult branch below is no longer SHOWN —
  /// the whole TYPE section is hidden in adult mode because it does
  /// nothing there — but the list is kept as the per-mode type
  /// vocabulary, and the safe branch still drives the sheet.) Listing items only ever carry their source's
  /// defaultType, but the detail path re-derives the type, so the
  /// full set per mode is wider than the listing defaults:
  /// - Safe: Manga (Katana / Manganato / MangaTown listings + details),
  ///   Manhua (ManhuaHot listings + details; Katana details whose
  ///   genres list Manhua), Manhwa (Katana DETAILS whose genres list
  ///   Manhwa/Webtoon — live 2026-11-11: "The Regressed Mercenary's
  ///   Machinations" carries Seinen/Drama/Time Travel/Action/Fantasy/
  ///   Manhwa/Webtoon, so its detail type is Manhwa; the old list
  ///   omitted Manhwa entirely, so such titles could never be
  ///   filtered to). The user reported safe was missing Manhwa.
  /// - Adult: Gallery (nhentai / HentaiFox / HentaiDB listings +
  ///   details — a gallery's site category, e.g. doujinshi, is never
  ///   parsed into the type field, so 'Doujinshi' is NOT a type any
  ///   title carries and is deliberately not listed), Manhwa (Buddy
  ///   listings + details), Manga + Manhua (Buddy DETAILS whose genre
  ///   block lists Manga / Manhua — Buddy's _meta derives the type
  ///   from its genres; rare in practice, since Buddy's 23-genre
  ///   taxonomy has no Manga/Manhua term, but the derivation exists
  ///   and fires when a title carries one).
  /// NOTE (follow-up for the catalog owner): Browse filters LISTING
  /// items, whose type is always the source defaultType (catalog
  /// _merge), so Manhwa in safe mode and Manga/Manhua in adult mode
  /// can only match once the catalog carries detail-derived types
  /// into listings — until then those options select titles that
  /// only exist at detail depth. See the v1.5.0 handoff for the exact
  /// catalog change needed.
  List<String> get _typeOptions => context.read<AppStore>().isNovel
      ? ['Novel']
      : _effectiveContent == 'adult'
          ? ['Gallery', 'Manhwa', 'Manga', 'Manhua']
          : ['Manga', 'Manhua', 'Manhwa'];

  /// Filter hub (v1.4.9, item 12): a bottom sheet — the app's idiom
  /// (Library's status picker) — staging every facet; Apply commits
  /// and reloads, Clear resets the staged values. A null return
  /// (dismissed) changes nothing.
  Future<void> _showFilterSheet() async {
    final result = await showModalBottomSheet<_FilterResult>(
      context: context,
      isScrollControlled: true,
      backgroundColor: XcomixTheme.background2,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => _BrowseFilterSheet(
        genres: _visibleGenres,
        genresLoading: _loadingGenres,
        // v1.7.4 (B15): a failed genre load used to leave the sheet
        // with a dead "could not be loaded" note and no way back —
        // _loadGenres only ran in initState. The sheet's Retry
        // re-runs the load and shows the result in place.
        onRetryGenres: () async {
          await _loadGenres();
          return _visibleGenres;
        },
        included: _includedGenres,
        excluded: _excludedGenres,
        status: _statusFilter,
        type: _effectiveTypeFilter,
        typeOptions: _typeOptions,
        // v1.6.1: TYPE does nothing in adult mode — the whole
        // section is hidden there, never just disabled.
        showType: _effectiveContent != 'adult',
        order: _order,
        sortOptions: _sortOptions,
        adult: _effectiveContent == 'adult',
      ),
    );
    if (result == null || !mounted) return;
    setState(() {
      _includedGenres
        ..clear()
        ..addAll(result.included);
      _excludedGenres
        ..clear()
        ..addAll(result.excluded);
      _statusFilter = result.status;
      // v1.6.1: the sheet returns 'all' for type when hidden, but
      // force it here too — a type must never be committed while
      // the effective content is adult.
      _typeFilter = _effectiveContent == 'adult' ? 'all' : result.type;
      _order = result.order;
    });
    _resetAndLoad();
  }

  Future<void> _setChooser(String mode) async {
    await context.read<AppStore>().setBrowseContent(mode);
    if (!mounted) return;
    setState(() {
      _chooser = mode;
      _chooserDismissed = true;
      // Genre slugs belong to a partition: the old partition's
      // included/excluded genres are meaningless after the switch.
      // Status/type/sort survive (they are partition-independent,
      // except a type the new mode cannot produce — reset that).
      _includedGenres.clear();
      _excludedGenres.clear();
      if (mode == 'adult') {
        // v1.6.1: TYPE is hidden in adult mode and does nothing
        // there — a safe-mode type must not survive the switch and
        // silently filter the adult grid. This clears even a type
        // the adult options contain (e.g. 'Manhwa'): the user can
        // no longer see or clear it in adult mode, so keeping it
        // would be a filter with no visible control.
        _typeFilter = 'all';
      } else if (_typeFilter != 'all' && !_typeOptions.contains(_typeFilter)) {
        _typeFilter = 'all';
      }
    });
    _resetAndLoad();
  }

  @override
  void dispose() {
    _silentRetry.dispose();
    TabScrollTop.unregister(1, _scroll);
    _scroll.dispose();
    super.dispose();
  }

  Widget _browseFooter() {
    final adult = _effectiveContent == 'adult';
    if (_loadingMore) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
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
      // Quiet auto-retry in flight: subtle loading footer only.
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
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
    if (!_hasMore && _items.isNotEmpty && _nearBottom) {
      return const Padding(
        padding: EdgeInsets.fromLTRB(16, 6, 16, 16),
        child: Center(
          child: Text(
            "You've reached the end",
            style: TextStyle(color: XcomixTheme.dimText, fontSize: 13),
          ),
        ),
      );
    }
    return const SizedBox.shrink();
  }

  Widget _shimmerGrid() {
    return GridView.builder(
      controller: _scroll,
      padding:
          const EdgeInsets.fromLTRB(12, 12, 12, 12 + kFloatingNavClearance),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        mainAxisSpacing: 12,
        crossAxisSpacing: 10,
        childAspectRatio: 0.62,
      ),
      itemCount: 9,
      itemBuilder: (_, __) => const ShimmerCard(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AppStore>();
    final showChooser = store.adult &&
        _chooser == null &&
        !_chooserDismissed &&
        !_loadingGenres;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Futuristic header.
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 20, 16, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('FIND YOUR NEXT READ', style: XcomixTheme.microLabel),
              SizedBox(height: 6),
              Text('Browse', style: XcomixTheme.displayLarge),
            ],
          ),
        ),
        if (showChooser)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
            child: GlassPanel(
              glowColor: XcomixTheme.violet,
              // v1.4.7 (issues 3 + 6): the panel used to have NO padding,
              // so the title clipped at the panel edge and the two
              // buttons touched the panel sides. The two options were
              // also identical crimson NeonButtons, so the pair read as
              // ONE merged bar instead of two separate choices. Each
              // option is now its own button with its own fill
              // (violet = Safe, crimson = 18+), label and caption,
              // with a 12px gap between them.
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    'What do you want to browse?',
                    style: XcomixTheme.titleMedium,
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'Pick one — you can change it anytime.',
                    style: TextStyle(color: XcomixTheme.dimText, fontSize: 13),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: _ChooserOption(
                          label: 'Safe',
                          caption: 'All ages',
                          fill: XcomixTheme.violet,
                          onTap: () => _setChooser('safe'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: _ChooserOption(
                          label: '18+',
                          caption: 'Adults only',
                          fill: XcomixTheme.crimson,
                          onTap: () => _setChooser('adult'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        // Pill switch to change content after choosing.
        if (store.adult && _chooser != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
            child: Row(
              children: [
                NeonPill(
                  label: 'Safe',
                  selected: _chooser == 'safe',
                  selectedColor: XcomixTheme.violet,
                  onTap: () => _setChooser('safe'),
                ),
                const SizedBox(width: 8),
                NeonPill(
                  label: '18+',
                  selected: _chooser == 'adult',
                  selectedColor: XcomixTheme.ember,
                  onTap: () => _setChooser('adult'),
                ),
              ],
            ),
          ),
        // Filter hub entry (v1.4.9, item 12): the ONE genre control —
        // the old single-select chip row and the standalone sort
        // dropdown are gone, both live in the bottom sheet now, so
        // two genre controls can never disagree. The row shows the
        // active facets (or just the sort) and a badge with the
        // active filter count; tapping opens the sheet.
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
          child: GlassPanel(
            key: const Key('browse-filter-button'),
            radius: 16,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            onTap: _showFilterSheet,
            child: Row(
              children: [
                Icon(Icons.tune,
                    size: 18,
                    color:
                        XcomixTheme.modePrimary(_effectiveContent == 'adult')),
                const SizedBox(width: 8),
                const Text(
                  'Filters',
                  style: TextStyle(
                    color: XcomixTheme.text,
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _filterSummary(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        color: XcomixTheme.dimText, fontSize: 13),
                  ),
                ),
                if (_activeFilterCount > 0) ...[
                  const SizedBox(width: 8),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                    decoration: BoxDecoration(
                      color: XcomixTheme.modeSecondary(
                          _effectiveContent == 'adult'),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      '$_activeFilterCount',
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w800,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ],
                const SizedBox(width: 4),
                const Icon(
                  Icons.keyboard_arrow_right,
                  size: 18,
                  color: XcomixTheme.dimText,
                ),
              ],
            ),
          ),
        ),
        Expanded(
          // Exactly one state at a time (v1.4.1): loading shimmer while
          // the first load (or a reload) is pending, the error state
          // with Retry when the load failed, the empty state with Retry
          // only when a load finished with zero titles — never shimmer
          // and the empty state together.
          child: (_loading || !_firstLoadDone) && _items.isEmpty && !_error
              ? _shimmerGrid()
              : _error && _items.isEmpty
                  ? EmptyState(
                      icon: Icons.cloud_off_outlined,
                      message: 'Could not load titles.',
                      detail: _errorDetail,
                      onRetry: () {
                        setState(() {
                          _error = false;
                          _errorDetail = null;
                        });
                        _load();
                      })
                  : _items.isEmpty
                      ? EmptyState(
                          icon: Icons.search_off_outlined,
                          message: 'No titles found.',
                          onRetry: _load,
                        )
                      : Stack(
                          children: [
                            // v1.8.5: footer OVERLAYS the grid instead
                            // of sitting below it in a Column — the
                            // old layout resized the grid viewport
                            // every time loading/end state toggled,
                            // visibly jumping the scroll position.
                            Positioned.fill(
                              child: RepaintBoundary(
                                child: MangaGridView(
                                  items: _items,
                                  controller: _scroll,
                                  padding: const EdgeInsets.fromLTRB(
                                      12, 12, 12, 72 + kFloatingNavClearance),
                                  onTap: (m) => Navigator.of(context).push(
                                      MaterialPageRoute(
                                          builder: (_) =>
                                              DetailScreen(manga: m))),
                                ),
                              ),
                            ),
                            Positioned(
                              left: 0,
                              right: 0,
                              // v1.8.9: above the floating nav, not
                              // hidden behind its glass.
                              bottom: kFloatingNavClearance,
                              child: _browseFooter(),
                            ),
                          ],
                        ),
        ),
      ],
    );
  }
}

/// One of the two first-visit Browse chooser options (v1.4.7, issues
/// 3 + 6): a fully separate button of its own — its own fill, label
/// and caption — never a half of one combined control. Safe is violet,
/// 18+ is crimson (the existing design language); white bold label
/// over the solid fill keeps both readable at phone size.
class _ChooserOption extends StatelessWidget {
  final String label;
  final String caption;
  final Color fill;
  final VoidCallback onTap;

  const _ChooserOption({
    required this.label,
    required this.caption,
    required this.fill,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Ink(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
          decoration: BoxDecoration(
            color: fill,
            borderRadius: BorderRadius.circular(16),
            boxShadow: [
              BoxShadow(
                color: fill.withOpacity(0.28),
                blurRadius: 16,
                spreadRadius: 0,
              ),
            ],
          ),
          child: Column(
            children: [
              Text(
                label,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 16,
                  color: Colors.white,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                caption,
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  color: Colors.white.withOpacity(0.85),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Committed filter facets returned by [_BrowseFilterSheet] on Apply
/// (null when the sheet is dismissed without applying).
typedef _FilterResult = ({
  Set<String> included,
  Set<String> excluded,
  String status,
  String type,
  String? order,
});

/// Filter hub bottom sheet (v1.4.9, item 12): multi-select genres
/// with include/exclude, plus sort, status and type — the app's
/// bottom-sheet idiom (Library's status picker). Every facet is
/// STAGED here; Apply returns the staged values, Clear resets the
/// staged values to "no filter". Dismissing the sheet (drag / back)
/// returns null and changes nothing.
class _BrowseFilterSheet extends StatefulWidget {
  final List<Genre> genres;
  final bool genresLoading;

  /// v1.7.4 (B15): re-runs the genre load, returning the visible
  /// genres for this partition. Null when the sheet has no retry
  /// (never in production — the parent always passes it).
  final Future<List<Genre>> Function()? onRetryGenres;
  final Set<String> included;
  final Set<String> excluded;
  final String status;
  final String type;
  final List<String> typeOptions;

  /// v1.6.1: false in adult mode — the whole TYPE section (label +
  /// chips) is hidden, never just disabled. The staged type is
  /// forced to 'all' (see initState) so Apply cannot commit a type
  /// the user never saw.
  final bool showType;
  final String? order;
  final List<({String? order, String label})> sortOptions;
  final bool adult;

  const _BrowseFilterSheet({
    required this.genres,
    required this.genresLoading,
    this.onRetryGenres,
    required this.included,
    required this.excluded,
    required this.status,
    required this.type,
    required this.typeOptions,
    required this.showType,
    required this.order,
    required this.sortOptions,
    this.adult = false,
  });

  @override
  State<_BrowseFilterSheet> createState() => _BrowseFilterSheetState();
}

class _BrowseFilterSheetState extends State<_BrowseFilterSheet> {
  late Set<String> _included;
  late Set<String> _excluded;
  late String _status;
  late String _type;
  late String? _order;
  // Local genre list (v1.7.4 B15): the sheet is a separate route,
  // so the parent's reload cannot refresh it — the sheet keeps its
  // own copy (seeded from the parent's list at open) and the Retry
  // replaces it in place.
  late List<Genre> _genres;
  bool _genresRetrying = false;
  String _genreQuery = '';

  @override
  void initState() {
    super.initState();
    _genres = List.of(widget.genres);
    _included = Set.of(widget.included);
    _excluded = Set.of(widget.excluded);
    _status = widget.status;
    // v1.6.1: when the TYPE section is hidden (adult mode) the
    // staged type is 'all' regardless of what was passed in — a
    // stale safe-mode type must not be staged, counted, or applied.
    _type = widget.showType ? widget.type : 'all';
    _order = widget.order;
  }

  int get _stagedCount =>
      _included.length +
      _excluded.length +
      (_status == 'all' ? 0 : 1) +
      (_type == 'all' ? 0 : 1);

  List<Genre> get _visibleSheetGenres {
    final q = _genreQuery.trim().toLowerCase();
    final matches = [
      for (final g in _genres)
        if (q.isEmpty || g.name.toLowerCase().contains(q)) g,
    ];
    // Selected genres stay pinned first so a long adult list never
    // hides the user's active choices below the fold.
    matches.sort((a, b) {
      final aSelected =
          _included.contains(a.slug) || _excluded.contains(a.slug);
      final bSelected =
          _included.contains(b.slug) || _excluded.contains(b.slug);
      if (aSelected != bSelected) return aSelected ? -1 : 1;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return matches;
  }

  /// Tap cycles a genre: neither -> include -> exclude -> neither.
  void _cycleGenre(String slug) {
    setState(() {
      if (_included.contains(slug)) {
        _included.remove(slug);
        _excluded.add(slug);
      } else if (_excluded.contains(slug)) {
        _excluded.remove(slug);
      } else {
        _included.add(slug);
      }
    });
  }

  void _clearStaged() {
    setState(() {
      _included.clear();
      _excluded.clear();
      _status = 'all';
      _type = 'all';
      _order = null;
    });
  }

  Widget _sectionLabel(String text) {
    return Padding(
      padding: const EdgeInsets.only(top: 18, bottom: 8),
      child: Text(
        text,
        style: const TextStyle(
          color: XcomixTheme.dimText,
          fontSize: 12,
          fontWeight: FontWeight.w800,
          letterSpacing: 1.2,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      key: const Key('browse-filter-sheet'),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.85,
          ),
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
                      child: Text(
                        'Filters',
                        style: XcomixTheme.titleMedium,
                      ),
                    ),
                    TextButton(
                      onPressed: _clearStaged,
                      child: const Text('Clear all'),
                    ),
                  ],
                ),
                // Genres — three-state chips.
                _sectionLabel('GENRES'),
                const Text(
                  'Tap a genre to include it, again to exclude it, '
                  'again to clear it.',
                  style: TextStyle(color: XcomixTheme.dimText, fontSize: 12),
                ),
                const SizedBox(height: 10),
                if (_genres.length > 18) ...[
                  TextField(
                    key: const Key('browse-genre-search'),
                    onChanged: (v) => setState(() => _genreQuery = v),
                    style: const TextStyle(color: XcomixTheme.text),
                    decoration: InputDecoration(
                      hintText: 'Search genres',
                      hintStyle: const TextStyle(color: XcomixTheme.dimText),
                      prefixIcon: Icon(
                        Icons.search,
                        color: XcomixTheme.modePrimary(widget.adult),
                      ),
                      filled: true,
                      fillColor: Colors.white.withOpacity(0.06),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide:
                            BorderSide(color: Colors.white.withOpacity(0.12)),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide:
                            BorderSide(color: Colors.white.withOpacity(0.12)),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: BorderSide(
                            color: XcomixTheme.modePrimary(widget.adult)),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '${_visibleSheetGenres.length} genres',
                    style: const TextStyle(
                        color: XcomixTheme.dimText, fontSize: 12),
                  ),
                  const SizedBox(height: 10),
                ],
                if (widget.genresLoading || _genresRetrying)
                  const Row(
                    children: [
                      ShimmerBox(width: 64, height: 36, radius: 18),
                      SizedBox(width: 8),
                      ShimmerBox(width: 92, height: 36, radius: 18),
                      SizedBox(width: 8),
                      ShimmerBox(width: 78, height: 36, radius: 18),
                    ],
                  )
                else if (_genres.isEmpty)
                  // v1.7.4 (B15): a failed genre load used to end
                  // here with no way back — the sheet now offers a
                  // Retry that reloads the genres in place.
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Expanded(
                        child: Text(
                          'Genres could not be loaded. Titles still '
                          'load without a genre filter.',
                          style: TextStyle(
                              color: XcomixTheme.dimText, fontSize: 13),
                        ),
                      ),
                      const SizedBox(width: 8),
                      TextButton(
                        onPressed: widget.onRetryGenres == null
                            ? null
                            : () async {
                                setState(() => _genresRetrying = true);
                                final gs = await widget.onRetryGenres!();
                                if (!mounted) return;
                                setState(() {
                                  _genres = gs;
                                  _genresRetrying = false;
                                });
                              },
                        child: const Text('Retry'),
                      ),
                    ],
                  )
                else if (_visibleSheetGenres.isEmpty)
                  const Text(
                    'No genres match your search.',
                    style: TextStyle(color: XcomixTheme.dimText, fontSize: 13),
                  )
                else
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: _visibleSheetGenres
                        .map(
                          (g) => _TriStateGenreChip(
                            label: g.name,
                            included: _included.contains(g.slug),
                            excluded: _excluded.contains(g.slug),
                            adult: widget.adult,
                            onTap: () => _cycleGenre(g.slug),
                          ),
                        )
                        .toList(),
                  ),
                // Sort.
                _sectionLabel('SORT BY'),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: widget.sortOptions
                      .map(
                        (o) => NeonPill(
                          label: o.label,
                          selected: _order == o.order,
                          selectedColor:
                              XcomixTheme.modeSecondary(widget.adult),
                          onTap: () => setState(() => _order = o.order),
                        ),
                      )
                      .toList(),
                ),
                // Status.
                _sectionLabel('STATUS'),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final s in ['all', 'Ongoing', 'Completed'])
                      NeonPill(
                        label: s == 'all' ? 'All' : s,
                        selected: _status == s,
                        selectedColor: XcomixTheme.modeSecondary(widget.adult),
                        onTap: () => setState(() => _status = s),
                      ),
                  ],
                ),
                // Type (v1.6.1: hidden entirely in adult mode —
                // the section does nothing there, so it is not
                // shown at all rather than shown disabled).
                if (widget.showType) ...[
                  _sectionLabel('TYPE'),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      NeonPill(
                        label: 'All',
                        selected: _type == 'all',
                        selectedColor: XcomixTheme.modeSecondary(widget.adult),
                        onTap: () => setState(() => _type = 'all'),
                      ),
                      for (final t in widget.typeOptions)
                        NeonPill(
                          label: t,
                          selected: _type == t,
                          selectedColor:
                              XcomixTheme.modeSecondary(widget.adult),
                          onTap: () => setState(() => _type = t),
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: 20),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: _clearStaged,
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size.fromHeight(52),
                          side:
                              BorderSide(color: Colors.white.withOpacity(0.2)),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16),
                          ),
                        ),
                        child: const Text('Clear'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      flex: 2,
                      child: NeonButton(
                        label: _stagedCount > 0
                            ? 'Apply ($_stagedCount)'
                            : 'Apply',
                        onPressed: () => Navigator.of(context).pop(
                          (
                            included: _included,
                            excluded: _excluded,
                            status: _status,
                            type: _type,
                            order: _order,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// One genre chip with three visible states (v1.4.9, item 12):
/// - neither: dim outline, plain label.
/// - include: violet fill, '+' mark, bold white label — the title
///   list will only show titles carrying this genre.
/// - exclude: crimson fill, '-' mark, struck-through label — any
///   title carrying this genre is hidden.
/// The mark is a separate Text from the name so tests (and screen
/// readers) can find the genre by its plain name.
class _TriStateGenreChip extends StatelessWidget {
  final String label;
  final bool included;
  final bool excluded;
  final bool adult;
  final VoidCallback onTap;

  const _TriStateGenreChip({
    required this.label,
    required this.included,
    required this.excluded,
    this.adult = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final Color? fill = included
        ? XcomixTheme.modeSecondary(adult)
        : excluded
            ? (adult ? XcomixTheme.emberDeep : XcomixTheme.crimson)
            : null;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: fill ?? Colors.white.withOpacity(0.06),
            borderRadius: BorderRadius.circular(999),
            border: fill == null
                ? Border.all(color: Colors.white.withOpacity(0.12))
                : null,
            boxShadow: fill == null
                ? null
                : [
                    BoxShadow(
                      color: fill.withOpacity(0.28),
                      blurRadius: 12,
                      spreadRadius: 0,
                    ),
                  ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (included || excluded)
                Text(
                  included ? '+' : '-',
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w800,
                    fontSize: 13,
                  ),
                ),
              if (included || excluded) const SizedBox(width: 4),
              Text(
                label,
                style: TextStyle(
                  color: fill == null ? XcomixTheme.text : Colors.white,
                  fontWeight: fill == null ? FontWeight.w600 : FontWeight.w800,
                  fontSize: 13,
                  decoration: excluded ? TextDecoration.lineThrough : null,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
