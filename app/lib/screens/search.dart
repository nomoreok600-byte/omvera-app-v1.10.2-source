import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../fx.dart';
import '../models.dart';
import '../offline_banner.dart';
import '../search_ui.dart';
import '../store.dart';
import '../widgets.dart';
import 'detail.dart';

class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key});

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  static const _pageSize = 48;

  /// Hard deadline for ONE search (v1.4.7, Issue 1): the catalog call
  /// has no deadline of its own. Each source fetch is 40s-bounded,
  /// but without an overall bound a stalled search could sit on the
  /// shimmer grid indefinitely. At 60s — the same deadline the reader
  /// and detail screen use — the screen gives up and shows the error
  /// state with Retry instead.
  static const _kSearchTimeout = Duration(seconds: 60);

  final _controller = TextEditingController();
  final _focusNode = FocusNode();
  final _scroll = ScrollController();
  Timer? _debounce;
  List<Manga> _results = [];
  bool _searching = false;
  bool _searched = false;
  // Per-mode recent searches (manga and novels keep separate lists).
  List<String> _recent = const [];
  SearchMode? _recentMode;
  String? _errorDetail;
  // Mode the current results were searched in. A pushed SearchScreen
  // survives a mode toggle (the AppBar switch remounts tabs, not pushed
  // routes), so a stale safe/adult result list would otherwise stay on
  // screen — see didChangeDependencies.
  bool? _resultsAdult;
  MediaMode? _resultsMedia;
  // Browse-chooser value the current results were searched in
  // (v1.5.2): in adult app mode the chooser picks the partition, so
  // a chooser change invalidates the results just like a mode change.
  String? _resultsBrowseContent;
  // Generation guard (v1.5.2): _search is async and the user can
  // fire a second query before the first resolves — without this, a
  // slow earlier response overwrote the newer query's results.
  int _searchSeq = 0;
  // Pagination (v1.5.2): the screen used to fetch page 0 only (limit
  // 48), silently truncating longer result lists. _nextPage is the
  // next catalog page; _hasMoreSearch is true only while the last
  // fetched page came back full.
  int _nextPage = 0;
  bool _loadingMore = false;
  bool _hasMoreSearch = false;
  // Seen manga keys (v1.7.4): the sites' own search pages overlap
  // the way their Latest pages do (v1.7.2), so the same title can
  // come back on the next catalog page — without this, scrolling
  // appended it again. The key is the manga id (`source--slug`),
  // so the same title from a DIFFERENT source still shows.
  final Set<String> _seenIds = {};
  // Partial-results signal: catalog.search() returns
  // partial/failedSources like browsePage(). Invisible to the user
  // (v1.8.5): it only arms the silent background retry below. A
  // later page can only add to it; a fresh search recomputes it.
  bool _partialResults = false;

  /// Silent auto-retry for partial failures (v1.8.5): never shown.
  final SilentRetry _silentRetry = SilentRetry();

  /// browseContent is prefs-backed (store.dart: `_prefs` is late, set
  /// in init()). A screen can build before init completes — the audit
  /// harness pumps SearchScreen on a store that never ran init(), and
  /// reading browseContent in didChangeDependencies then threw
  /// LateInitializationError on the first build, leaving the screen
  /// blank (no hint, no results). Treat an unreadable value as
  /// unknown (null) instead of crashing: unknown means "chooser not
  /// answered", which searches the mode's partition, the old
  /// behaviour. A store fake that overrides browseContent still
  /// answers through this read; only the real uninitialised store
  /// falls back to null.
  String? _browseContentOrNull(AppStore store) {
    try {
      return store.browseContent;
    } catch (_) {
      return null;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final store = context.watch<AppStore>();
    final adult = store.adult;
    final browseContent = _browseContentOrNull(store);
    final searchMode = store.isNovel ? SearchMode.novels : SearchMode.manga;
    if (_recentMode != searchMode) {
      _recentMode = searchMode;
      _recent = const [];
      unawaited(_loadRecent(searchMode));
    }
    _resultsMedia ??= store.media;
    // A null recorded value means "unknown when last seen" (prefs not
    // ready, or chooser unanswered): a change from unknown to a real
    // value invalidates results too, not just a change between two
    // real values.
    final browseContentChanged = _resultsBrowseContent != browseContent &&
        (_resultsBrowseContent != null || browseContent != null);
    if ((_resultsAdult != null && _resultsAdult != adult) ||
        (_resultsMedia != null && _resultsMedia != store.media) ||
        browseContentChanged) {
      // Mode or Browse chooser changed while this screen was open:
      // drop the stale results and re-run the query (if any) in the
      // new mode.
      _resultsAdult = adult;
      _resultsMedia = store.media;
      _resultsBrowseContent = browseContent;
      final q = _controller.text.trim();
      if (q.length >= 2) {
        _search(q);
      } else {
        // Invalidate any in-flight search (v1.8.2): its results
        // must not land after the mode switch / clear.
        _searchSeq++;
        setState(() {
          _results = [];
          _seenIds.clear();
          _searched = false;
          _searching = false;
          _errorDetail = null;
          _hasMoreSearch = false;
          _nextPage = 0;
          _partialResults = false;
        });
      }
    } else {
      _resultsAdult ??= adult;
      _resultsBrowseContent ??= browseContent;
    }
  }

  /// Effective partition for a search (v1.5.2): in safe app mode the
  /// answer is always safe; in adult app mode the Browse chooser
  /// decides — Safe searches safe titles only, 18+ (or an unanswered
  /// chooser) searches adult titles only. The old code passed
  /// store.adult unconditionally, so safe titles were unsearchable
  /// in adult mode even with the chooser on Safe.
  bool _searchAdult(AppStore store) {
    if (!store.adult) return false;
    return _browseContentOrNull(store) != 'safe';
  }

  SearchMode get _searchMode =>
      _recentMode ??
      (context.read<AppStore>().isNovel ? SearchMode.novels : SearchMode.manga);

  Future<void> _loadRecent(SearchMode mode) async {
    final loaded = await RecentSearches.load(mode);
    if (mounted && _recentMode == mode) {
      setState(() => _recent = loaded);
    }
  }

  Future<void> _saveRecent(String query) async {
    final mode = _searchMode;
    final updated = await RecentSearches.save(mode, query, current: _recent);
    if (mounted && _recentMode == mode) {
      setState(() => _recent = updated);
    }
  }

  void _clearRecent() {
    setState(() => _recent = const []);
    unawaited(RecentSearches.clear(_searchMode));
  }

  void _clearSearch() {
    _controller.clear();
    _onChanged('');
  }

  void _submitSearch(String query) {
    _debounce?.cancel();
    final q = query.trim();
    if (q.length < 2) return;
    setState(() => _searching = true);
    unawaited(_saveRecent(q));
    _search(q);
  }

  /// Recent/trending chip tap: fill the field and run the search.
  void _runSuggestion(String query) {
    _controller.text = query;
    _controller.selection =
        TextSelection.fromPosition(TextPosition(offset: query.length));
    _submitSearch(query);
  }

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_scroll.position.pixels > _scroll.position.maxScrollExtent - 1200 &&
          !_loadingMore &&
          _hasMoreSearch &&
          !_searching) {
        _searchMore();
      }
    });
  }

  @override
  void dispose() {
    _silentRetry.dispose();
    _debounce?.cancel();
    _scroll.dispose();
    _focusNode.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _onChanged(String q) {
    _silentRetry.reset();
    _debounce?.cancel();
    if (q.trim().length < 2) {
      _searchSeq++;
      setState(() {
        _results = [];
        _seenIds.clear();
        _searched = false;
        _searching = false;
        _errorDetail = null;
        _hasMoreSearch = false;
        _nextPage = 0;
        _partialResults = false;
      });
      return;
    }
    setState(() => _searching = true);
    _debounce =
        Timer(const Duration(milliseconds: 500), () => _search(q.trim()));
  }

  /// Partial failure is invisible (v1.8.5): quietly fetch more in
  /// the background and merge; no banner over results.
  void _scheduleSilentRetry() {
    if (!_partialResults) {
      _silentRetry.reset();
      return;
    }
    _silentRetry.schedule(() {
      if (!mounted || _searching || _loadingMore) return;
      if (_hasMoreSearch) {
        _searchMore();
      } else if (_controller.text.trim().length >= 2) {
        // Re-run page 0 and merge only new titles into the grid.
        _silentResearch();
      }
    });
  }

  Future<void> _silentResearch() async {
    final store = context.read<AppStore>();
    final q = _controller.text.trim();
    final seq = _searchSeq;
    try {
      final r = await store.catalog
          .search(q, page: 0, limit: _pageSize, adult: _searchAdult(store))
          .timeout(_kSearchTimeout);
      if (!mounted || seq != _searchSeq) return;
      setState(() {
        for (final m in r.items) {
          if (_seenIds.add(m.id)) _results.add(m);
        }
        _partialResults = r.partial;
        if (r.items.length >= _pageSize) _hasMoreSearch = true;
      });
      _scheduleSilentRetry();
    } catch (_) {
      _scheduleSilentRetry();
    }
  }

  Future<void> _search(String q) async {
    final store = context.read<AppStore>();
    // Generation guard (v1.5.2): only the latest started search may
    // write results — an earlier, slower response is dropped on
    // arrival instead of overwriting the current query's results.
    final seq = ++_searchSeq;
    try {
      final r = await store.catalog
          .search(
            q,
            page: 0,
            limit: _pageSize,
            adult: _searchAdult(store),
          )
          .timeout(_kSearchTimeout);
      if (!mounted || seq != _searchSeq) return;
      setState(() {
        _results = r.items;
        _seenIds
          ..clear()
          ..addAll(r.items.map((m) => m.id));
        _searching = false;
        _searched = true;
        _errorDetail = null;
        _resultsAdult = store.adult;
        _resultsBrowseContent = _browseContentOrNull(store);
        _nextPage = 1;
        _hasMoreSearch = r.items.length >= _pageSize;
        _partialResults = r.partial;
      });
      if (r.items.isNotEmpty) unawaited(_saveRecent(q));
      _scheduleSilentRetry();
    } on TimeoutException {
      // The search hit its deadline (see _kSearchTimeout). Never sit
      // on shimmer: show the error state with Retry. The text is
      // fixed here, not passed through userFacingError: the raw
      // TimeoutException text is techy noise.
      if (!mounted || seq != _searchSeq) return;
      setState(() {
        _results = [];
        _seenIds.clear();
        _searching = false;
        _searched = true;
        _errorDetail = 'Loading timed out. Please try again.';
        _resultsAdult = store.adult;
        _resultsBrowseContent = _browseContentOrNull(store);
        _hasMoreSearch = false;
        _nextPage = 0;
        _partialResults = false;
      });
      store.noteLoadFailed();
    } catch (e) {
      if (!mounted || seq != _searchSeq) return;
      setState(() {
        _results = [];
        _seenIds.clear();
        _searching = false;
        _searched = true;
        // Never show the raw error: catalog errors embed the source
        // URL (v1.3.2 absolute rule — no source names anywhere).
        _errorDetail = userFacingError(e);
        _resultsAdult = store.adult;
        _resultsBrowseContent = _browseContentOrNull(store);
        _hasMoreSearch = false;
        _nextPage = 0;
        _partialResults = false;
      });
      // catalog.search() throws CatalogUnavailableException when every
      // source fails (v1.4.1 offline fix) — the screen then shows
      // "Search failed. Check your connection." with Retry, never a
      // misleading "No titles found." Re-probe connectivity so the
      // offline banner appears promptly.
      store.noteLoadFailed();
    }
  }

  /// Next search page (v1.5.2): appends to [_results] instead of
  /// replacing them. A failed page leaves [_hasMoreSearch] true, so
  /// scrolling retries it — the loaded results stay on screen.
  /// v1.7.4: the sites' own search pages overlap the way their
  /// Latest pages do (v1.7.2) — the same title comes back on the
  /// next catalog page, so appends dedup by manga key (the same
  /// title from a DIFFERENT source still shows) and a page of pure
  /// duplicates advances to the next catalog page (bounded) rather
  /// than stopping early. Commit only on success — a failed fetch
  /// leaves [_nextPage] untouched, so the next scroll retries the
  /// same catalog page instead of skipping it.
  Future<void> _searchMore() async {
    if (_loadingMore || !_hasMoreSearch || _controller.text.trim().length < 2) {
      return;
    }
    final store = context.read<AppStore>();
    final q = _controller.text.trim();
    // Same generation guard as _search: if a fresh search started
    // while this page was in flight, its results belong to the old
    // query and must be dropped, not appended to the new results.
    final seq = _searchSeq;
    setState(() => _loadingMore = true);
    try {
      var page = _nextPage;
      final fresh = <Manga>[];
      final freshIds = <String>{};
      var lastPageFull = false;
      var partial = _partialResults;
      var attempts = 0;
      do {
        final r = await store.catalog
            .search(
              q,
              page: page,
              limit: _pageSize,
              adult: _searchAdult(store),
            )
            .timeout(_kSearchTimeout);
        page += 1;
        attempts += 1;
        lastPageFull = r.items.length >= _pageSize;
        // A partial page makes the whole result set partial
        // (Browse ORs across pages the same way).
        partial = partial || r.partial;
        for (final m in r.items) {
          if (_seenIds.contains(m.id) || freshIds.contains(m.id)) {
            continue;
          }
          freshIds.add(m.id);
          fresh.add(m);
        }
      } while (fresh.isEmpty && lastPageFull && attempts < 4);
      if (!mounted) return;
      if (seq != _searchSeq) {
        // Superseded by a fresh search: drop the page and clear the
        // loading flag so a later scroll can still page.
        setState(() => _loadingMore = false);
        return;
      }
      setState(() {
        _results.addAll(fresh);
        _seenIds.addAll(freshIds);
        _nextPage = page;
        _hasMoreSearch = lastPageFull;
        _loadingMore = false;
        _partialResults = partial;
      });
      _scheduleSilentRetry();
    } catch (_) {
      if (mounted) {
        setState(() {
          _loadingMore = false;
          _partialResults = true;
        });
      }
      _scheduleSilentRetry();
      store.noteLoadFailed();
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AppStore>();
    final mode = store.isNovel ? SearchMode.novels : SearchMode.manga;
    return Scaffold(
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SearchHeader(
            mode: mode,
            controller: _controller,
            focusNode: _focusNode,
            onChanged: _onChanged,
            onSubmitted: _submitSearch,
            onClear: _clearSearch,
          ),
          // Offline banner (v1.3.2): Retry re-runs the current query.
          OfflineBanner(onRetry: () {
            if (_controller.text.trim().length >= 2) {
              setState(() => _searching = true);
              _search(_controller.text.trim());
            }
          }),
          Expanded(
            child: _searching
                ? const SearchSkeletonGrid()
                : !_searched
                    ? SearchSuggestions(
                        recent: _recent,
                        trending: mode.trending,
                        hint: 'Type at least 2 characters to search.',
                        onTap: _runSuggestion,
                        onClearRecent: _clearRecent,
                      )
                    : _results.isEmpty
                        ? SearchEmptyState(
                            icon: _errorDetail != null
                                ? Icons.cloud_off_rounded
                                : Icons.search_off_rounded,
                            isError: _errorDetail != null,
                            title: _errorDetail != null
                                ? 'Search failed. Check your connection.'
                                : 'No titles found.',
                            message: _errorDetail ??
                                'Try a different title or author.',
                            actionLabel:
                                _errorDetail != null ? 'Retry' : 'Clear search',
                            onAction: _errorDetail != null
                                ? () {
                                    setState(() => _searching = true);
                                    _search(_controller.text.trim());
                                  }
                                : _clearSearch,
                          )
                        : MangaGridView(
                            items: _results,
                            controller: _scroll,
                            padding: kSearchGridPadding,
                            childAspectRatio: kSearchGridAspectRatio,
                            trailingShimmer: _loadingMore,
                            onTap: (m) => Navigator.of(context).push(
                              MaterialPageRoute(
                                builder: (_) => DetailScreen(manga: m),
                              ),
                            ),
                          ),
          ),
        ],
      ),
    );
  }
}
