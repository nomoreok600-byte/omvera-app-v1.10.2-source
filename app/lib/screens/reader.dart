import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../adult_confirm_dialog.dart';
import '../api.dart';
import '../comments.dart';
import '../download_settings.dart';
import '../downloads.dart';
import '../fx.dart';
import '../image_scraper.dart';
import '../models.dart';
import '../offline_banner.dart';
import '../reader_page_loader.dart';
import '../reader_settings.dart';
import '../reading_stats.dart';
import '../store.dart';
import '../theme.dart';
import '../widgets.dart';
import 'detail.dart';

/// In-memory chapter page cache (mirrors the web's session cache, max 8).
final Map<String, ChapterPages> _pagesCache = {};

/// Persisted reading mode key ('webtoon' | 'paged').
const _kReaderMode = ReaderSettings.kMode;

/// Hard deadline for ONE chapter load: download-index init + offline
/// lookup + the catalog fetch, including the catalog's fallback chain
/// (see _loadChapter).
///
/// TOTAL time, not activity — but deliberately generous (v1.4.8). A
/// truly activity-based deadline is impossible at this layer:
/// `catalog.pages()` / `catalog.detail()` return plain Futures with
/// no progress signal, and plumbing progress through the catalog and
/// the sources is outside the reader. The raise is safe because the
/// layer below IS activity-bounded since v1.4.8 (fetchText: 60 s
/// stall budget, 15 min total per call): a dead fetch dies in <=30 s
/// connect + 60 s stall (~90 s), so in the common dead case the
/// reader still errors in ~90 s — this cap only ever binds while
/// bytes keep flowing, or across a long chain of sequential fetches.
/// The old 60 s total killed exactly the case the user reported: a
/// 62 KB chapter page needs ~69 s at 0.9 KB/s and ~3.5 min at
/// 0.3 KB/s, so it survived the fetch layer and then died here, and
/// Retry failed the same way again.
///
/// 10 minutes covers, with margin:
/// - the reported case: 62 KB at 0.3 KB/s (~3.5 min), ~3x margin;
/// - a slow-but-alive fallback chain (only when the primary source
///   is already unhealthy): primary stall + fallback detail +
///   fallback pages on the same slow link, ~8 min;
/// - a ~180 KB chapter page at 0.3 KB/s (~10 min).
/// The reader can never sit on shimmer indefinitely: past the cap
/// it shows the error state with Retry instead. The same cap bounds
/// [_ensureChapterList], [_refreshPages] and [_warmNextChapter]:
/// none of them may reintroduce a 60 s total kill.
const _kChapterLoadTimeout = Duration(minutes: 10);

/// Reader with two modes:
/// - Webtoon: vertical continuous scroll (aggressive preloading, next-chapter
///   warm-up, scroll-position memory).
/// - Paged: one page per screen — swipe or tap the page edges to advance,
///   center tap toggles the UI, page indicator overlay, page-index memory.
/// Both modes use ScrapedImage (direct fetch) for page images.
class ReaderScreen extends StatefulWidget {
  final Manga manga;
  final Chapter chapter;
  final List<Chapter> allChapters; // oldest -> newest

  /// True when this reader was pushed from the series detail page: the
  /// "Series" button then just pops back to that page instead of
  /// pushing a duplicate detail page (and needs no network, so it works
  /// for downloaded/offline chapters too). Defaults to false — readers
  /// opened from Home/Library/Downloads push a fresh DetailScreen.
  final bool openedFromDetail;

  const ReaderScreen({
    super.key,
    required this.manga,
    required this.chapter,
    required this.allChapters,
    this.openedFromDetail = false,
  });

  @override
  State<ReaderScreen> createState() => _ReaderScreenState();
}

class _ReaderScreenState extends State<ReaderScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final ScrollController _scroll = ScrollController();
  PageController? _pageController;
  SharedPreferences? _prefs;

  ChapterPages? _data;
  bool _loading = true;
  bool _error = false;
  bool _adultBlocked = false;
  String? _errorMsg;
  late Chapter _chapter;
  final Set<String> _precached = {};

  /// Effective chapter list (oldest -> newest) for prev/next and the
  /// chapter picker. Starts as the list the opener passed in; when the
  /// opener passed none (history / continue-reading launch with an
  /// empty list), it is filled in from the series detail on open
  /// (v1.4.5, Issue 1) — the reader is never stranded with no list.
  /// The chapter load is NOT blocked on it: the list loads in
  /// parallel and the siblings are re-applied when it arrives.

  List<Chapter> _chapters = [];
  bool _chaptersLoading = false;

  /// Per-page retry counts, keyed by page index (v1.4.3): bumping one
  /// remounts just that [ReaderPageImage] (see [_pageImage]), so its
  /// error tile retries the single failed page instead of reloading
  /// the whole chapter. Cleared when a (new) chapter loads.
  final Map<int, int> _pageRetryCount = {};

  /// True aspects of decoded pages, keyed by 0-based page index
  /// (v1.7.4 scroll anchor): a page's rendered height is
  /// width / aspect, so the reader can compute any page's top offset
  /// and compensate the scroll when a page above the viewport
  /// resizes on decode. Cleared when a (new) chapter loads.
  final Map<int, double> _pageAspects = {};

  /// Viewport width captured in build: the page-height model
  /// (width / aspect) needs it, and the aspect callback arrives
  /// outside build.
  double _viewportWidth = 0;

  /// Background page loader (v1.7.0, advanced loading): fetches up
  /// to 3 pages at once, position-aware (pages ahead of the reader
  /// first), auto-retrying failed pages until they load. Stopped
  /// whenever the chapter changes or the reader is disposed;
  /// recreated per chapter load.
  ReaderPageLoader? _pageLoader;

  /// Background loader for the NEXT chapter (v1.7.0 warm-up):
  /// started only once the current chapter is fully loaded, so it
  /// never competes with unread pages. Its bytes land in the
  /// scraper's disk cache, so the next chapter opens with pages
  /// already local. Stopped with the current loader.
  ReaderPageLoader? _nextChapterLoader;

  /// Streaming page list (v1.7.1): the reader no longer blocks on
  /// the full list. [_streamByPage] is the source of truth (page
  /// number → image URL); [_streamUrls] is the dense list built
  /// from it (index = page - 1, '' = not yet resolved) — the SAME
  /// list object the background loader holds, so appends and healed
  /// holes reach it via [ReaderPageLoader.notifyUrlsChanged].
  /// [_crawlComplete] is false until the crawl ends; [_crawlStalled]
  /// is true when the crawl ended (timeout/error) with pages still
  /// missing — the reader keeps showing the resolved pages with a
  /// Retry note instead of the bare error state. [_openedRecorded]
  /// keeps the open-recording exactly-once. [_loadGeneration]
  /// guards late callbacks: a timed-out crawl keeps emitting into
  /// its own generation, and a Retry or chapter change bumps it so
  /// those callbacks can never touch the new chapter's list.
  final Map<int, String> _streamByPage = {};
  final List<String> _streamUrls = [];
  bool _crawlComplete = false;
  bool _crawlStalled = false;
  bool _openedRecorded = false;
  int _loadGeneration = 0;

  /// Pages whose bytes are actually local (v1.7.0, honest
  /// progress): the loader reports its pages via onPageReady, and
  /// the page widget reports its own first frame via _onPageLoaded
  /// — a page counts once its bytes are in hand, whichever path
  /// got them first. Shown in the bottom bar as "Loaded X / Y"
  /// while the background load is still running. (Precached pages
  /// join the set when the loader's fetch confirms them — a
  /// cache hit, so near-instant — rather than on precache
  /// completion.)
  final Set<int> _loadedPageIndices = {};

  /// "Loaded X / Y" count for the bottom bar.
  int get _loadedPages => _loadedPageIndices.length;

  /// Page indexes whose slot currently shows the error tile (the
  /// provider failed): when the loader later fetches one of them,
  /// the slot is remounted so the page appears without a tap.
  final Set<int> _failedPageSlots = {};

  /// Page indexes whose slot currently shows the "taking too long"
  /// stall tile (v1.7.0): like the error tile, the slot is
  /// remounted when the loader delivers the page's bytes, so a
  /// stalled page heals without a tap once its bytes arrive — the
  /// user no longer has to wait for the provider's own attempts to
  /// give up first.
  final Set<int> _stalledPageSlots = {};

  /// 1-based page numbers that are STILL holes after the crawl
  /// finished (v1.7.5): the crawl ended (repair + probes exhausted)
  /// with these pages unresolvable, so they are not "still loading"
  /// anymore — they failed, and the slot shows a retryable failed
  /// tile (see [_holeSlot]) instead of an endless "Still loading"
  /// shimmer. A page leaves this set the moment the crawl heals it
  /// ([_onStreamPage]); the set is rebuilt on every
  /// [_onCrawlComplete] and on every [_openCompleteChapter]. Empty
  /// while the crawl is still running — a hole then is genuinely
  /// still on its way.
  final Set<int> _failedHolePages = {};

  /// A hole re-crawl is in flight ([_retryMissingPages]): guards the
  /// per-hole Retry button against double-tap storms (each tap
  /// would start another full gap crawl on a ~1 KB/s pipe).
  bool _holeRetryRunning = false;

  /// Final dense length of the streaming list (v1.7.5): set by
  /// [_onCrawlComplete] from the dense onComplete list, so
  /// [_rebuildStreamData] keeps trailing holes (a chapter whose last
  /// pages never resolved keeps its true length instead of shrinking
  /// to the highest resolved page). Null while the crawl is still
  /// running — the list is still growing then. Cleared on chapter load.
  int? _streamFinalLength;
  Timer? _saveTimer;
  bool _uiHidden = false;

  /// 'webtoon' | 'paged'
  String _mode = 'webtoon';
  int _pageIndex = 0;
  int _lastPageIndex = 0;

  /// Store captured for dispose-time position flush (v1.8.2):
  /// context is unusable in dispose, and the 800ms debounced scroll
  /// save was cancelled there — closing within 800ms of scrolling
  /// lost the resume point.
  AppStore? _store;
  String? _warmingNextId;

  /// Webtoon restore target not yet reachable (v1.8.2): pages are
  /// still placeholders/streaming, so maxScrollExtent is far below
  /// the saved offset and a single clamped jump landed near the
  /// top. Re-applied as the extent grows until reached or the user
  /// scrolls manually.
  double? _pendingRestoreOffset;
  bool _applyingRestore = false;
  // Webtoon progress (v1.4.1): the scroll-derived page estimate and
  // fraction shown in the bottom progress row. Updated from _onScroll
  // only when the displayed values change (page, or >=1% of progress),
  // so scrolling does not rebuild the screen on every pixel.
  int _webtoonPage = 1;
  double _webtoonFraction = 0.0; // last paged page this chapter, this session

  /// Display settings (v1.8.3): in-app brightness dimming + webtoon
  /// page gap, persisted via [ReaderSettings] keys and editable
  /// from the reader chrome sheet and the Settings screen.
  double _brightness = ReaderSettings.defaultBrightness;
  double _pageGap = ReaderSettings.defaultPageGap;
  double _warmth = ReaderSettings.defaultWarmth;
  String _readingDirection = ReaderSettings.defaultDirection;
  String _pageFit = ReaderSettings.defaultPageFit;
  String _background = ReaderSettings.defaultBackground;
  bool _edgeTapChapterNav = ReaderSettings.defaultEdgeTapChapterNav;

  /// Zoom (v1.8.3): one transformation controller for the webtoon
  /// viewport, one per paged page (created lazily, disposed with
  /// the reader). [_webtoonZoomed]/[_pagedZoomed] mirror whether
  /// the current view is past [ReaderZoom.zoomedThreshold] — while
  /// zoomed, scrolling/paging locks so one finger pans instead.
  final TransformationController _webtoonZoom = TransformationController();
  final Map<int, TransformationController> _pagedZoom = {};
  final GlobalKey _webtoonViewKey = GlobalKey();
  bool _webtoonZoomed = false;
  bool _pagedZoomed = false;
  Offset? _doubleTapPoint;
  AnimationController? _zoomAnim;
  Animation<Matrix4>? _zoomTween;

  /// Auto-scroll (v1.8.3): smooth constant scroll in webtoon mode,
  /// timed page advance in paged mode. Any touch pauses it; it
  /// stops at the chapter end. Speed persists.
  bool _autoScroll = false;
  double _autoScrollSpeed = ReaderSettings.defaultAutoScrollSpeed;
  Timer? _autoScrollTimer;
  DateTime? _autoScrollLastTick;
  DateTime? _autoAdvanceAt;

  /// Reading-stats session tracking (v1.8.3): elapsed reader time
  /// flushes to local stats every 15s, on background, and on
  /// dispose — under the current account's bucket only.
  String _statsAccountKey = 'guest';
  DateTime? _statsSessionStart;
  Timer? _statsTimer;


  @override
  void initState() {
    super.initState();
    _chapter = widget.chapter;
    _chapters = widget.allChapters;
    WakelockPlus.enable();
    _scroll.addListener(_onScroll);
    _webtoonZoom.addListener(_onWebtoonZoomChanged);
    WidgetsBinding.instance.addObserver(this);
    _statsSessionStart = DateTime.now();
    _statsTimer = Timer.periodic(
        const Duration(seconds: 15), (_) => _flushReadingStats());
    _initReader();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _store = context.read<AppStore>();
    _statsAccountKey =
        ReadingStatsStore.accountKey(_store!.user, _store!.loggedIn);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden) {
      _flushReadingStats();
      _stopAutoScroll();
    } else if (state == AppLifecycleState.resumed) {
      _statsSessionStart = DateTime.now();
      _applySystemUiMode();
    }
  }

  void _applySystemUiMode() {
    unawaited(SystemChrome.setEnabledSystemUIMode(
      _uiHidden ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
    ).catchError((_) {}));
  }

  void _setUiHidden(bool hidden) {
    if (_uiHidden == hidden) return;
    setState(() => _uiHidden = hidden);
    _applySystemUiMode();
  }

  /// Flush elapsed reader time into local stats and restart the
  /// session clock. Fire-and-forget; stats never block reading.
  void _flushReadingStats({String? chapterId}) {
    final start = _statsSessionStart;
    final now = DateTime.now();
    _statsSessionStart = now;
    final seconds =
        start == null ? 0 : now.difference(start).inSeconds;
    if (seconds <= 0 && chapterId == null) return;
    unawaited(ReadingStatsStore.record(
      _statsAccountKey,
      seconds: seconds,
      chapterId: chapterId,
      now: now,
    ));
  }

  @override
  void dispose() {
    // Flush the exact position before the debounced save is
    // cancelled below (v1.8.2).
    final store = _store;
    if (store != null && _data != null) {
      if (_mode == 'paged') {
        unawaited(
            store.savePosition(_chapter.id, _pageIndex.toDouble(), mode: 'paged'));
      } else if (_scroll.hasClients) {
        unawaited(store.savePosition(_chapter.id, _scroll.offset,
            mode: 'webtoon'));
      }
    }
    _flushReadingStats();
    _statsTimer?.cancel();
    _autoScrollTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _maybeDeleteAfterRead();
    _pageLoader?.stop();
    _nextChapterLoader?.stop();
    _saveTimer?.cancel();
    _scroll.dispose();
    _pageController?.dispose();
    _zoomAnim?.dispose();
    _webtoonZoom.removeListener(_onWebtoonZoomChanged);
    _webtoonZoom.dispose();
    for (final c in _pagedZoom.values) {
      c.dispose();
    }
    _pagedZoom.clear();
    unawaited(
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge)
            .catchError((_) {}));
    WakelockPlus.disable();
    super.dispose();
  }

  /// Load the persisted reading mode first, then the chapter, so position
  /// restore knows which mode it is restoring for.
  Future<void> _initReader() async {
    SharedPreferences? prefs;
    try {
      // A stalled prefs read must not strand the reader on shimmer
      // forever either: fall back to defaults (webtoon mode) and load
      // the chapter anyway. _loadChapter has its own deadline below.
      prefs = await SharedPreferences.getInstance()
          .timeout(const Duration(seconds: 10));
    } catch (_) {
      prefs = null;
    }
    if (!mounted) return;
    _prefs = prefs;
    if (prefs?.getString(_kReaderMode) == 'paged') {
      _mode = 'paged';
    }
    _brightness =
        ReaderSettings.clampBrightness(prefs?.getDouble(ReaderSettings.kBrightness));
    _pageGap =
        ReaderSettings.clampPageGap(prefs?.getDouble(ReaderSettings.kPageGap));
    _autoScrollSpeed = ReaderSettings.clampAutoScrollSpeed(
        prefs?.getDouble(ReaderSettings.kAutoScrollSpeed));
    _warmth =
        ReaderSettings.clampWarmth(prefs?.getDouble(ReaderSettings.kWarmth));
    _readingDirection = ReaderSettings.normalizeDirection(
        prefs?.getString(ReaderSettings.kReadingDirection));
    _pageFit =
        ReaderSettings.normalizePageFit(prefs?.getString(ReaderSettings.kPageFit));
    _background = ReaderSettings.normalizeBackground(
        prefs?.getString(ReaderSettings.kBackground));
    _edgeTapChapterNav = prefs?.getBool(ReaderSettings.kEdgeTapChapterNav) ??
        ReaderSettings.defaultEdgeTapChapterNav;
    // Fetch the chapter list in parallel when the opener passed none
    // (history / continue-reading): _loadChapter must not wait for it.
    unawaited(_ensureChapterList());
    _loadChapter(_chapter, restorePosition: true);
  }

  /// Load the series' chapter list when the opener passed none
  /// (v1.4.5, Issue 1): history and continue-reading open the reader
  /// with an empty list and a bare chapter, which left prev/next
  /// disabled until the user went to Series and back. The detail
  /// fetch fills [_chapters] in, and any chapter already loaded gets
  /// its siblings re-applied so the buttons enable in place.
  /// Best effort only: an offline chapter, or a title whose detail
  /// cannot load, simply keeps working without prev/next — exactly
  /// as before. The chapter load itself never depends on this.
  /// Bounded by [_kChapterLoadTimeout] (v1.4.8 — was 60 s in v1.4.7):
  /// the detail fetch stacks the catalog's fallback chain (see the
  /// detail screen's _kDetailLoadTimeout), so an unbounded wait here
  /// would leak a minutes-long fetch and hold [_chaptersLoading]
  /// forever. A timeout is swallowed like any other best-effort
  /// failure. Same 10 min cap as the chapter load: a slow-but-alive
  /// detail fetch (a long chapter list on a 0.3 KB/s link) must not
  /// be cut off early and silently strand prev/next either.
  Future<void> _ensureChapterList() async {
    if (widget.allChapters.isNotEmpty || _chaptersLoading) return;
    _chaptersLoading = true;
    try {
      final store = context.read<AppStore>();
      // v1.7.4: enrich from the local snapshot / derived chapter URL
      // first, so a history open fetches its detail directly instead
      // of by title search (which cannot find alternative titles).
      final manga = store.mangaWithLocalSource(widget.manga);
      final detail =
          await store.catalog.detail(manga).timeout(_kChapterLoadTimeout);
      if (!mounted) return;
      final list = detail.chapters;
      // Only adopt a list that contains the chapter being read: a
      // fallback detail for a different title must not replace the
      // picker / prev-next with another series' chapters.
      if (list.isEmpty || list.indexWhere((c) => c.id == _chapter.id) < 0) {
        return;
      }
      setState(() {
        _chapters = list;
        final data = _data;
        if (data != null) {
          _data = _withSiblings(data, _chapter);
        }
      });
      // The detail load succeeded: keep its chapter list too, so a
      // later failed detail open for this title still shows its
      // chapters (v1.7.1 saved chapter lists). Saved under the
      // requested id and the live id when they differ (v1.7.4, same
      // as the detail screen), with the title for the normalized-
      // title fallback lookup. Best-effort — the reader works the
      // same whether or not the save lands.
      unawaited(store.saveChapterList(widget.manga.id, list,
          title: widget.manga.title));
      if (detail.manga.id.isNotEmpty && detail.manga.id != widget.manga.id) {
        unawaited(store.saveChapterList(detail.manga.id, list,
            title: detail.manga.title));
      }
      final current = _data;
      if (current != null) _warmNextChapter(current);
    } catch (_) {
      // Best effort: see the doc comment above.
    } finally {
      _chaptersLoading = false;
    }
  }

  void _onScroll() {
    if (_mode != 'webtoon') return;
    // Manual scroll cancels a pending restore (v1.8.2); our own
    // restore jumps and the chapter-change jumpTo(0) do not count
    // as manual while data is still loading.
    if (!_applyingRestore && _data != null && _pendingRestoreOffset != null) {
      final target = _pendingRestoreOffset!;
      if (_scroll.hasClients &&
          _scroll.position.maxScrollExtent >= target &&
          (_scroll.offset - target).abs() > 1) {
        _pendingRestoreOffset = null;
      }
    }
    // Debounced position save.
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 800), () {
      if (_scroll.hasClients) {
        context.read<AppStore>().savePosition(_chapter.id, _scroll.offset,
            mode: 'webtoon');
      }
    });
    // Webtoon progress row (v1.4.1): scroll fraction -> page estimate.
    // Rebuild only when the displayed page or >=1% of progress changes.
    final data = _data;
    if (data != null && data.pages.isNotEmpty && _scroll.hasClients) {
      final max = _scroll.position.maxScrollExtent;
      final fraction = max > 0 ? (_scroll.offset / max).clamp(0.0, 1.0) : 0.0;
      final page = webtoonPageFromFraction(fraction, data.pages.length);
      final prevPage = _webtoonPage;
      if (page != prevPage || (fraction - _webtoonFraction).abs() >= 0.01) {
        setState(() {
          _webtoonPage = page;
          _webtoonFraction = fraction;
        });
        // v1.7.0: scrolling to a new page re-prioritises the
        // loader around it, like _onPageChanged in paged mode.
        if (page != prevPage) {
          _pageLoader?.setPosition(page - 1);
        }
      }
    }
  }

  String _cacheKey(String id, bool adult) => '$id:${adult ? 'a' : ''}';

  /// Build a ChapterPages from a completed local download, or null when
  /// the chapter is not downloaded or its files are incomplete/corrupt
  /// (fewer files than the index expects) — the caller then falls back
  /// to the network. Local pages keep the same ChapterPages shape, with
  /// each ReaderPage's sourceUrl set to the absolute local file path.
  ChapterPages? _offlinePages(Chapter chapter) {
    final dm = DownloadManager.instance;
    if (!dm.isDownloaded(chapter.id)) return null;
    final entry = dm.downloadedChapters
        .where((c) => c.chapterId == chapter.id)
        .firstOrNull;
    final paths = dm.localPagePaths(chapter.id);
    if (entry == null || paths.isEmpty || paths.length < entry.pageCount) {
      return null;
    }
    return ChapterPages(
      chapter: ChapterMeta(
        id: chapter.id,
        mangaId: widget.manga.id,
        mangaSlug: widget.manga.slug,
        mangaTitle: widget.manga.title,
        mangaCover: widget.manga.coverUrl,
        number: chapter.number,
        title: chapter.title,
      ),
      pages: [
        for (var i = 0; i < paths.length; i++)
          ReaderPage(pageNumber: i + 1, sourceUrl: paths[i]),
      ],
    );
  }

  /// A page sourceUrl that points at a downloaded file on disk.
  bool _isLocalPage(String url) =>
      url.startsWith('/') && File(url).existsSync();

  /// Find a Chapter object for a chapter id (the chapter page URL for
  /// direct sources); fall back to a minimal Chapter when the id is not in
  /// the known list (e.g. prev/next ids from the catalog).
  Chapter _chapterForId(String id) {
    return _chapters.where((c) => c.id == id).firstOrNull ??
        Chapter(id: id, mangaId: widget.manga.id, number: '', title: '');
  }

  /// Open a chapter whose page list is already complete (memory
  /// cache or a downloaded chapter): no crawl, no streaming. Syncs
  /// the streaming structures so the loader and the persistence see
  /// the same list, then opens it like a finished stream.
  void _openCompleteChapter(ChapterPages data, Chapter chapter, AppStore store,
      {required bool restorePosition}) {
    _streamByPage.clear();
    for (var i = 0; i < data.pages.length; i++) {
      if (data.pages[i].sourceUrl.isNotEmpty) {
        _streamByPage[i + 1] = data.pages[i].sourceUrl;
      }
    }
    _streamUrls
      ..clear()
      ..addAll([for (final p in data.pages) p.sourceUrl]);
    _streamFinalLength = _streamUrls.length;
    _crawlComplete = true;
    // A cached/offline list can carry holes too (a dense persisted
    // list from an earlier crawl that lost pages): they are failed,
    // not loading — the crawl is already done — so they get the
    // retryable failed tile at once instead of an endless shimmer.
    _refreshFailedHoles();
    if (!mounted) return;
    setState(() {
      _data = _withSiblings(data, chapter);
      _loading = false;
    });
    // The full page list is resolved, so the background loader can
    // now walk it in reading order (v1.6.2 count-then-load).
    _startPageLoader();
    if (_mode == 'paged') {
      _setupPagedController(restorePosition: restorePosition);
    }
    _recordChapterOpened(chapter, store);
    if (restorePosition && _mode == 'webtoon') {
      _restoreWebtoonPosition(chapter, store);
    }
    // Warm the next chapter in the background (uses the
    // sibling-enriched pages held in state, not the raw catalog data).
    final current = _data;
    if (current != null) _warmNextChapter(current);
  }

  /// Restore the saved webtoon scroll offset (v1.8.2). The extent
  /// is usually far too small at open (placeholder heights, list
  /// still streaming), so the target stays pending and is
  /// re-applied as pages append / aspects land, until reached.
  /// A manual scroll cancels it (see _onScroll).
  void _restoreWebtoonPosition(Chapter chapter, AppStore store) {
    final pos = store.getPosition(chapter.id, mode: 'webtoon');
    if (pos == null || pos <= 0) return;
    _pendingRestoreOffset = pos;
    WidgetsBinding.instance.addPostFrameCallback((_) => _applyPendingRestore());
  }

  void _applyPendingRestore() {
    final target = _pendingRestoreOffset;
    if (target == null || !mounted || _mode != 'webtoon') return;
    if (!_scroll.hasClients) return;
    final max = _scroll.position.maxScrollExtent;
    _applyingRestore = true;
    _scroll.jumpTo(target.clamp(0.0, max));
    _applyingRestore = false;
    if (max >= target) _pendingRestoreOffset = null;
  }

  /// Record continue-reading + view event + server history for the
  /// chapter (best effort). Called exactly once per chapter load,
  /// when the chapter FIRST OPENS — on the first resolved page in
  /// the streaming path — not at crawl completion, which may be
  /// minutes later or never.
  void _recordChapterOpened(Chapter chapter, AppStore store) {
    if (_openedRecorded) return;
    _openedRecorded = true;
    store.recordContinue(widget.manga, chapter.id);
    _flushReadingStats(chapterId: chapter.id);
    // v1.7.7: opening a chapter marks it read (the same moment
    // history has always been recorded), so returning to the
    // chapter list dims it immediately. The history push below is
    // the reader's own, so the mark does not push a second row.
    unawaited(
        store.setChapterRead(widget.manga, chapter, true, syncHistory: false));
    // View event (v1.4.0): chapter opened — fire-and-forget.
    store.viewEvents.recordChapter(
      widget.manga.id,
      chapter.id,
      title: widget.manga.title,
    );
    if (store.loggedIn) {
      store.api
          .pushHistory(widget.manga.id, chapter.id,
              title: widget.manga.title,
              slug: widget.manga.slug,
              coverUrl: widget.manga.coverUrl,
              // STRICT TWO-MODE (v1.3.1 assembly, gap 3): the flag
              // must be sent so server history splits by mode.
              isAdult: widget.manga.isAdult,
              sourceUrl: widget.manga.sourceUrl)
          .catchError((_) {});
    }
  }

  /// Rebuild [_data] (and [_streamUrls], in place — the loader holds
  /// the same list object) from [_streamByPage]. Holes stay as
  /// empty-URL pages in their true positions; the reader renders
  /// them as loading slots and fills them when the crawl heals them.
  void _rebuildStreamData(Chapter chapter) {
    var maxPage = _streamByPage.isEmpty
        ? 0
        : _streamByPage.keys.reduce((a, b) => a > b ? a : b);
    // The final dense length (set at crawl completion) is the floor:
    // trailing holes are real pages the crawl could not resolve, not
    // a shorter chapter — without this the list would shrink to the
    // highest resolved page and the trailing holes would vanish.
    final finalLength = _streamFinalLength;
    if (finalLength != null && finalLength > maxPage) {
      maxPage = finalLength;
    }
    while (_streamUrls.length < maxPage) {
      _streamUrls.add('');
    }
    for (final entry in _streamByPage.entries) {
      _streamUrls[entry.key - 1] = entry.value;
    }
    _data = _withSiblings(
      ChapterPages(
        chapter: ChapterMeta(
          id: chapter.id,
          mangaId: widget.manga.id,
          mangaSlug: widget.manga.slug,
          mangaTitle: widget.manga.title,
          mangaCover: widget.manga.coverUrl,
          number: chapter.number,
          title: chapter.title,
        ),
        pages: [
          for (var i = 0; i < _streamUrls.length; i++)
            ReaderPage(pageNumber: i + 1, sourceUrl: _streamUrls[i]),
        ],
      ),
      chapter,
    );
  }

  /// One page resolved (v1.7.1 streaming): record it, persist the
  /// list, and open the reader on it when it is the first page.
  /// Already-known pages (the crawl re-reporting the persisted
  /// list) are no-ops. Called from the crawl's onPage — never from
  /// a stale generation (the caller guards that).
  void _onStreamPage(int page, String url, Chapter chapter, AppStore store,
      {required bool restorePosition}) {
    if (page < 1 || url.isEmpty) return;
    if (_streamByPage[page] == url && _data != null) return;
    final hadData = _data != null;
    _streamByPage[page] = url;
    // A healed hole leaves the failed set at once (v1.7.5): the slot
    // stops showing the failed tile the moment its URL arrives, even
    // before the loader fetches its bytes.
    _failedHolePages.remove(page);
    _rebuildStreamData(chapter);
    unawaited(store.savePageList(chapter.id, _streamUrls));
    if (!mounted) return;
    if (!hadData) {
      // First resolved page: open the reader on it now — reading
      // must never wait for the rest of the crawl.
      setState(() {
        _loading = false;
      });
      _startPageLoader();
      if (_mode == 'paged') {
        _setupPagedController(restorePosition: restorePosition);
      }
      _recordChapterOpened(chapter, store);
      if (restorePosition && _mode == 'webtoon') {
        _restoreWebtoonPosition(chapter, store);
      }
    } else {
      // Append / fill in place; the loader picks the new URLs up.
      _pageLoader?.notifyUrlsChanged();
      setState(() {});
      WidgetsBinding.instance
          .addPostFrameCallback((_) => _applyPendingRestore());
    }
  }

  /// The crawl finished (v1.7.1): the list is final — persist it,
  /// mark the loader complete (its onDone then warms the next
  /// chapter), and clear any stalled note. Called from the crawl's
  /// onComplete, which still fires after a timeout — the timeout
  /// ends the wait, not the crawl. The onComplete list is DENSE
  /// (v1.7.5): '' entries are pages the crawl could not resolve, and
  /// they stay holes in their true positions — the chapter is never
  /// silently renumbered around them, and each surviving hole gets
  /// a retryable failed tile (see [_refreshFailedHoles]).
  void _onCrawlComplete(
      List<String> urls, Chapter chapter, AppStore store, String key) {
    _streamByPage.clear();
    for (var i = 0; i < urls.length; i++) {
      if (urls[i].isNotEmpty) _streamByPage[i + 1] = urls[i];
    }
    // The dense list's length is the chapter's true length: a
    // trailing '' is a page that exists but never resolved, not a
    // shorter chapter. Without this the rebuild below would shrink
    // the list to the highest resolved page and drop the holes.
    _streamFinalLength = urls.length;
    _rebuildStreamData(chapter);
    _refreshFailedHoles();
    _crawlComplete = true;
    _crawlStalled = false;
    // Replace (v1.8.2): a completed list is authoritative — merge
    // kept stale/mixed-source URLs alive forever.
    unawaited(store.savePageList(chapter.id, _streamUrls, replace: true));
    final data = _data;
    if (data != null) {
      _pagesCache[key] = data;
      while (_pagesCache.length > 8) {
        _pagesCache.remove(_pagesCache.keys.first);
      }
    }
    _pageLoader?.markUrlsComplete();
    if (!mounted) return;
    setState(() {});
    WidgetsBinding.instance
        .addPostFrameCallback((_) => _applyPendingRestore());
    final current = _data;
    if (current != null) _warmNextChapter(current);
  }

  /// Recompute [_failedHolePages] from the current [_streamUrls]
  /// (v1.7.5): every still-empty slot AFTER the crawl finished is a
  /// failed page, not a loading one. Called at crawl completion and
  /// when a complete (cached/offline) list opens with holes in it.
  /// Never called while the crawl is still running — a hole then is
  /// genuinely still on its way and must keep its "Still loading"
  /// slot.
  void _refreshFailedHoles() {
    _failedHolePages.clear();
    for (var i = 0; i < _streamUrls.length; i++) {
      if (_streamUrls[i].isEmpty) _failedHolePages.add(i + 1);
    }
  }

  /// The crawl ended (timeout or error) with pages already resolved
  /// (v1.7.1): keep them on screen instead of the bare error state,
  /// persist them, and show the stalled note with Retry — Retry
  /// resumes from the persisted list. With no pages at all this is
  /// the old error state.
  void _onCrawlFailed(Chapter chapter, AppStore store, String errorMsg) {
    if (!mounted) return;
    if (_streamByPage.isNotEmpty && _data != null) {
      unawaited(store.savePageList(chapter.id, _streamUrls));
      setState(() {
        _loading = false;
        _crawlStalled = true;
      });
      store.noteLoadFailed();
      return;
    }
    setState(() {
      _loading = false;
      _error = true;
      _errorMsg = errorMsg;
    });
    store.noteLoadFailed();
  }

  /// Network chapter load: stream the page list in as it resolves
  /// (v1.7.1). Opens on the persisted partial list at once when one
  /// exists, then crawls with it as alreadyKnown — resolved pages
  /// are never re-fetched, only gaps and pages past the frontier.
  /// The 10-min [_kChapterLoadTimeout] still bounds the WAIT: a
  /// timeout ends the wait (stalled note when pages exist, error
  /// when none do) but never cancels the crawl — its callbacks keep
  /// appending into this generation, and a later onComplete still
  /// finishes the chapter.
  Future<void> _loadChapterStreaming(
    Chapter chapter,
    AppStore store,
    String key, {
    required bool restorePosition,
    required int generation,
  }) async {
    final persisted = store.savedPageList(chapter.id);
    if (persisted != null && persisted.isNotEmpty) {
      for (var i = 0; i < persisted.length; i++) {
        if (persisted[i].isNotEmpty) _streamByPage[i + 1] = persisted[i];
      }
      _rebuildStreamData(chapter);
      if (!mounted) return;
      setState(() {
        _loading = false;
      });
      _startPageLoader();
      if (_mode == 'paged') {
        _setupPagedController(restorePosition: restorePosition);
      }
      _recordChapterOpened(chapter, store);
      // v1.8.2: the persisted-list open never restored the webtoon
      // position (the common second-open case started at the top).
      if (restorePosition && _mode == 'webtoon') {
        _restoreWebtoonPosition(chapter, store);
      }
    }
    final alreadyKnown = Map<int, String>.from(_streamByPage);
    final data = await store.catalog.pages(
      widget.manga,
      chapter,
      onPage: (page, url) {
        if (generation != _loadGeneration || !mounted) return;
        _onStreamPage(page, url, chapter, store,
            restorePosition: restorePosition);
      },
      onClear: () {
        // The silent fallback engaged after the primary streamed
        // partial pages: drop them — the loader's list empties
        // and idles — before the fallback's arrive. The stale
        // _data stays on screen (same chapter) until the first
        // fallback page rebuilds it; it is never mixed with the
        // new list because _streamByPage was cleared first.
        if (generation != _loadGeneration || !mounted) return;
        _streamByPage.clear();
        _streamUrls.clear();
        _streamFinalLength = null;
        _crawlComplete = false;
        _failedHolePages.clear();
        _loadedPageIndices.clear();
        _failedPageSlots.clear();
        _stalledPageSlots.clear();
        // v1.8.2: the loader kept the primary list's index state,
        // so fallback pages were never background-loaded.
        _pageLoader?.reset();
      },
      onComplete: (urls) {
        if (generation != _loadGeneration || !mounted) return;
        _onCrawlComplete(urls, chapter, store, key);
      },
      alreadyKnown: alreadyKnown.isEmpty ? null : alreadyKnown,
    ).timeout(_kChapterLoadTimeout);
    // v1.8.2: the user may have moved to another chapter while the
    // crawl ran — a stale completion must not touch the new
    // chapter's state (callbacks were guarded, this await was not).
    if (generation != _loadGeneration || !mounted) return;
    _pagesCache[key] = data;
    while (_pagesCache.length > 8) {
      _pagesCache.remove(_pagesCache.keys.first);
    }
    // The awaited list is the same final list onComplete already
    // delivered. If onComplete never fired (a source that returns
    // without calling it), finish here instead.
    if (!_crawlComplete) {
      _onCrawlComplete(
          [for (final p in data.pages) p.sourceUrl], chapter, store, key);
    }
  }

  Future<void> _loadChapter(Chapter chapter,
      {bool restorePosition = false}) async {
    // A zoomed view never carries into the next chapter (v1.8.3).
    _resetZoom();
    _stopAutoScroll();
    final store = context.read<AppStore>();
    // A new chapter replaces the old background load (v1.6.2).
    _pageLoader?.stop();
    _pageLoader = null;
    _nextChapterLoader?.stop();
    _nextChapterLoader = null;
    // Generation guard (v1.7.1): a timed-out crawl keeps emitting
    // into its own generation; a Retry or chapter change bumps the
    // generation so late callbacks from the old load can never touch
    // the new chapter's list.
    _loadGeneration += 1;
    final generation = _loadGeneration;
    setState(() {
      _loading = true;
      _error = false;
      _adultBlocked = false;
      _errorMsg = null;
      _crawlStalled = false;
      _crawlComplete = false;
      _openedRecorded = false;
      _chapter = chapter;
      _data = null;
      _streamByPage.clear();
      _streamUrls.clear();
      _streamFinalLength = null;
      _failedHolePages.clear();
      _holeRetryRunning = false;
      _precached.clear();
      _pageRetryCount.clear();
      _pageAspects.clear();
      _loadedPageIndices.clear();
      _failedPageSlots.clear();
      _stalledPageSlots.clear();
      _pageIndex = 0;
      _lastPageIndex = 0;
      _pendingRestoreOffset = null;
      _webtoonPage = 1;
      _webtoonFraction = 0.0;
      _pageController?.dispose();
      _pageController = null;
    });
    try {
      final key = _cacheKey(chapter.id, store.adult);
      final cached = _pagesCache[key];
      if (cached != null) {
        // Memory cache: complete list, no crawl.
        _openCompleteChapter(cached, chapter, store,
            restorePosition: restorePosition);
        return;
      }
      await DownloadManager.instance.init();
      if (generation != _loadGeneration || !mounted) return;
      final offline = _offlinePages(chapter);
      if (offline != null) {
        // Downloaded chapter: complete list from local files.
        _openCompleteChapter(offline, chapter, store,
            restorePosition: restorePosition);
        return;
      }
      // Network: stream the page list in as it resolves.
      await _loadChapterStreaming(chapter, store, key,
          restorePosition: restorePosition, generation: generation);
    } on TimeoutException {
      if (generation != _loadGeneration) return; // stale load (v1.8.2)
      // The chapter load hit its deadline (a stalled source fetch, or
      // the catalog's stacked fallback chain — see
      // _kChapterLoadTimeout: 10 min total, so this only fires when
      // nothing has completed for that long; a dead fetch underneath
      // already errors in ~90 s via fetchText's stall budget).
      // Never sit on shimmer: with resolved pages, keep them and
      // show the stalled note (v1.7.1 — the crawl keeps appending
      // underneath); with none, the error state with Retry.
      // The user-facing text is fixed here, not passed through
      // userFacingError: the raw TimeoutException text
      // ("TimeoutException after 0:10:00...") is techy noise.
      if (!mounted) return;
      _onCrawlFailed(chapter, store, 'Loading timed out. Please try again.');
    } on ApiException catch (e) {
      if (generation != _loadGeneration) return; // stale load (v1.8.2)
      _pagesCache.remove(_cacheKey(chapter.id, store.adult));
      if (!mounted) return;
      if (e.code == 'ADULT_REQUIRED') {
        setState(() {
          _loading = false;
          _adultBlocked = true;
        });
        return;
      }
      if (_streamByPage.isNotEmpty && _data != null) {
        // Pages already resolved: keep them, show the stalled note.
        _onCrawlFailed(chapter, store,
            userFacingError(e.message) ?? 'Could not load chapter pages.');
        return;
      }
      setState(() {
        _loading = false;
        _error = true;
        // Never show the raw error: catalog errors embed the source
        // URL (v1.3.2 absolute rule — no source names anywhere).
        // Null falls back to the generic 'Could not load chapter
        // pages.' message in the build.
        _errorMsg = userFacingError(e.message);
      });
      store.noteLoadFailed();
    } catch (e) {
      if (!mounted || generation != _loadGeneration) return;
      if (_streamByPage.isNotEmpty && _data != null) {
        _onCrawlFailed(chapter, store,
            userFacingError(e) ?? 'Could not load chapter pages.');
        return;
      }
      setState(() {
        _loading = false;
        _error = true;
        _errorMsg = userFacingError(e);
      });
      // Re-probe connectivity so the offline banner appears promptly
      // when the device is offline (v1.4.1 offline fix). Downloaded
      // chapters never reach here — they load from local files first.
      store.noteLoadFailed();
    }
  }

  /// Create the paged-mode controller at the restored page. A saved value
  /// is only treated as a page index when it is plausibly one (smaller than
  /// the page count) — webtoon scroll offsets are much larger and must not
  /// jump the reader to the last page.
  void _setupPagedController({bool restorePosition = false}) {
    final data = _data;
    if (data == null || data.pages.isEmpty) return;
    var start = 0;
    if (restorePosition) {
      if (_lastPageIndex > 0) {
        start = _lastPageIndex;
      } else {
        final saved =
            context.read<AppStore>().getPosition(_chapter.id, mode: 'paged');
        if (saved != null && saved >= 0 && saved < data.pages.length) {
          start = saved.round();
        }
      }
    } else {
      start = _lastPageIndex;
    }
    start = start.clamp(0, data.pages.length - 1);
    _pageController?.dispose();
    _pageController = PageController(initialPage: start);
    _pageIndex = start;
    _lastPageIndex = start;
    // Warm the pages just ahead of the restored page.
    WidgetsBinding.instance.addPostFrameCallback((_) => _precacheAhead(start));
  }

  Future<void> _setMode(String mode) async {
    if (mode == _mode) return;
    // Keep the reading position across modes (v1.5.2): webtoon tracks
    // the position as [_webtoonPage] (1-based estimate) while paged
    // tracks [_pageIndex] (0-based) — switching modes used to restart
    // the chapter at page 1 / the top either way, because
    // [_setupPagedController] read [_lastPageIndex] (0 in webtoon
    // mode) and the webtoon list never scrolled to the paged index.
    final data = _data;
    double? webtoonFraction;
    if (mode == 'paged' && data != null && data.pages.isNotEmpty) {
      _lastPageIndex = (_webtoonPage - 1).clamp(0, data.pages.length - 1);
    } else if (mode == 'webtoon' && data != null && data.pages.isNotEmpty) {
      // The webtoon page at 0-based index i starts at scroll fraction
      // i / total (see [webtoonPageFromFraction]).
      webtoonFraction = _pageIndex / data.pages.length;
    }
    _prefs ??= await SharedPreferences.getInstance();
    await _prefs!.setString(_kReaderMode, mode);
    if (!mounted) return;
    _resetZoom();
    _stopAutoScroll();
    setState(() {
      _mode = mode;
      if (mode == 'paged') {
        _setupPagedController();
      } else {
        _pageController?.dispose();
        _pageController = null;
      }
    });
    if (mode == 'webtoon' && webtoonFraction != null) {
      final fraction = webtoonFraction;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scroll.hasClients) return;
        _scroll.jumpTo(
          (fraction * _scroll.position.maxScrollExtent)
              .clamp(0.0, _scroll.position.maxScrollExtent),
        );
      });
    }
  }

  /// Prev/next chapter ids from the detail chapter list (oldest ->
  /// newest). The catalog returns null prev/next ids, so the reader
  /// derives them from the known list — this also powers the warm-up
  /// of the next chapter and the bottom-bar buttons.
  ChapterPages _withSiblings(ChapterPages data, Chapter chapter) {
    final list = _chapters;
    final idx = list.indexWhere((c) => c.id == chapter.id);
    if (idx < 0) return data;
    return ChapterPages(
      chapter: data.chapter,
      pages: data.pages,
      prevChapterId: idx > 0 ? list[idx - 1].id : null,
      nextChapterId: idx < list.length - 1 ? list[idx + 1].id : null,
    );
  }

  /// Fire-and-forget: fetch next chapter's pages and precache its first
  /// images so tapping "next" swaps in instantly.
  Future<void> _warmNextChapter(ChapterPages data) async {
    final nextId = data.nextChapterId;
    if (nextId == null) return;
    // Single-flight (v1.8.2): open/crawl-complete/chapter-list all
    // call this; concurrent calls crawled the next chapter twice
    // on the same slow pipe.
    if (_warmingNextId == nextId) return;
    _warmingNextId = nextId;
    final store = context.read<AppStore>();
    try {
      await DownloadManager.instance.init();
      final dm = DownloadManager.instance;
      if (dm.isDownloaded(nextId)) {
        // Next chapter is offline: warm its local files, not the network.
        if (!mounted) return;
        for (final p in dm.localPagePaths(nextId).take(5)) {
          if (_precached.contains('warm:$p')) continue;
          _precached.add('warm:$p');
          precacheImage(FileImage(File(p)), context).catchError((_) {});
        }
        return;
      }
      final key = _cacheKey(nextId, store.adult);
      // Bounded like the chapter load itself (v1.4.8 — was 60 s in
      // v1.4.7): the pages fetch stacks the catalog's fallback
      // chain, so an unbounded warm-up could run for minutes in the
      // background. A timeout is swallowed like any other
      // best-effort failure below. Same 10 min cap as
      // [_kChapterLoadTimeout]: a slow-but-alive next-chapter fetch
      // must be allowed to finish warming, not killed at 60 s.
      final pages = _pagesCache[key] ??
          await store.catalog
              .pages(widget.manga, _chapterForId(nextId))
              .timeout(_kChapterLoadTimeout);
      _pagesCache[key] = pages;
      if (!mounted) return;
      for (final p in pages.pages.take(5)) {
        final url = p.sourceUrl;
        if (url.isEmpty || _precached.contains('warm:$url')) continue;
        _precached.add('warm:$url');
        precacheImage(ScrapedImageProvider(url), context).catchError((_) {});
      }
      // v1.7.0: if the current chapter is already fully loaded, go
      // beyond the first 5 pages — load the whole next chapter in
      // the background (see _startNextChapterLoader). If it is not
      // done yet, the loader's onDone fires _maybeStartNextChapterLoader
      // when it finishes, so the warm-up still happens, just later.
      if (_pageLoader?.isDone ?? false) _startNextChapterLoader(pages);
    } catch (_) {
      // Warm-up is best effort; the reader's own load is the fallback.
    } finally {
      if (_warmingNextId == nextId) _warmingNextId = null;
    }
  }

  /// Start a background loader for the next chapter's full page
  /// list (v1.7.0 warm-up). Only called when the current chapter is
  /// fully loaded, so it never steals bandwidth from pages the user
  /// is about to read; its bytes land in the scraper's disk cache,
  /// so the next chapter opens with pages already local and its own
  /// loader's fetches are cache hits. Best effort and silent: the
  /// next chapter loads normally if this never runs.
  void _startNextChapterLoader(ChapterPages pages) {
    if (pages.pages.isEmpty || _nextChapterLoader != null) return;
    final loader = ReaderPageLoader(
      urls: [for (final p in pages.pages) p.sourceUrl],
      isLocal: _isLocalPage,
    );
    _nextChapterLoader = loader;
    unawaited(loader.start());
  }

  /// Called when the current chapter's loader finishes naturally:
  /// if the next chapter's pages were already resolved by
  /// [_warmNextChapter], start its full background load now.
  void _maybeStartNextChapterLoader() {
    if (!mounted || _nextChapterLoader != null) return;
    final current = _data;
    final nextId = current?.nextChapterId;
    if (nextId == null) return;
    final store = context.read<AppStore>();
    final pages = _pagesCache[_cacheKey(nextId, store.adult)];
    if (pages != null) _startNextChapterLoader(pages);
  }

  /// When page [index] finishes loading, precache the next few pages.
  /// Six ahead (v1.3.2, was four): pages are tall, so a couple of
  /// screens of look-ahead keeps scrolling free of blank waits.
  void _precacheAhead(int index) {
    final data = _data;
    if (data == null || !mounted) return;
    for (var i = index + 1; i <= index + 6 && i < data.pages.length; i++) {
      final url = data.pages[i].sourceUrl;
      if (url.isEmpty || _precached.contains(url)) continue;
      _precached.add(url);
      final ImageProvider provider =
          _isLocalPage(url) ? FileImage(File(url)) : ScrapedImageProvider(url);
      precacheImage(provider, context).catchError((_) {});
    }
  }

  /// Start the background page loader for the loaded chapter
  /// (v1.7.0, advanced loading): up to 3 pages at once, the pages
  /// ahead of the reader first, failed pages auto-retried until
  /// they load. When a page's bytes arrive, its error / stall tile
  /// is remounted here so the page appears without a tap. Reading
  /// never waits for the loader — page 1 loads through its own
  /// widget first, and the loader trails behind it. When the
  /// loader finishes, the next chapter's warm-up load starts.
  ///
  /// Streaming (v1.7.1): the loader holds the LIVE [_streamUrls]
  /// list (not a snapshot), so pages the crawl resolves later join
  /// the run via [ReaderPageLoader.notifyUrlsChanged]; it starts
  /// with urlsComplete false and the crawl marks it complete, so
  /// onDone (next-chapter warm-up) cannot fire on a partial list.
  /// Created once per chapter load — the streaming path calls this
  /// on the first resolved page, the complete path on open; a
  /// second call is a no-op (refresh stops the loader first).
  void _startPageLoader() {
    final data = _data;
    if (data == null || data.pages.isEmpty) return;
    if (_pageLoader != null) return;
    final loader = ReaderPageLoader(
      urls: _streamUrls,
      isLocal: _isLocalPage,
      maxConcurrent: 3,
      urlsComplete: _crawlComplete,
      onPageReady: (index) {
        if (!mounted) return;
        setState(() {
          _loadedPageIndices.add(index);
          if (_failedPageSlots.remove(index) ||
              _stalledPageSlots.remove(index)) {
            _pageRetryCount[index] = (_pageRetryCount[index] ?? 0) + 1;
          }
        });
      },
      onDone: () {
        if (!mounted) return;
        _maybeStartNextChapterLoader();
      },
    );
    _pageLoader = loader;
    unawaited(loader.start());
  }

  /// A page's first frame arrived: warm the pages ahead, clear the
  /// failed/stall flags (v1.6.2/v1.7.0) so a later loader event
  /// does not remount a page that already shows, and count the
  /// page as loaded for the "Loaded X / Y" label (v1.7.0 honest
  /// progress — bytes in hand via the widget count too).
  void _onPageLoaded(int index) {
    _failedPageSlots.remove(index);
    _stalledPageSlots.remove(index);
    // The count moved: refresh the "Loaded X / Y" label. Guarded
    // by mounted — a post-frame callback from a disposed chapter's
    // widget must not touch the new chapter's set.
    if (mounted && _loadedPageIndices.add(index)) {
      setState(() {});
    }
    _precacheAhead(index);
  }

  /// Rendered height of page [index] in webtoon mode: the width /
  /// the page's true aspect once decoded, else the 2:3 placeholder
  /// height — exactly what the slot lays out (see [ReaderPageImage]
  /// and [_holeSlot]).
  double _pageHeight(int index) =>
      _viewportWidth / (_pageAspects[index] ?? kReaderPageAspectRatio);

  /// Scroll offset of the TOP of page [index] in webtoon mode: the
  /// sum of the rendered heights of every page before it. Pages
  /// after the current data length are not counted (the list only
  /// ever grows at the end, below the viewport).
  double _pageTopOffset(int index) {
    var top = 0.0;
    for (var j = 0; j < index; j++) {
      // Each page above contributes its height plus the webtoon
      // page gap below it (v1.8.3) — exactly what the list lays
      // out, so the scroll anchor stays exact with a gap set.
      top += _pageHeight(j) + _pageGap;
    }
    return top;
  }

  /// A page's true aspect is known (v1.7.4 scroll anchor — the fix
  /// for "mid-chapter the view suddenly goes up to old pages",
  /// 2026-12-03): a webtoon slot reserves the 2:3 placeholder
  /// height until its first frame decodes, then resizes once to
  /// the true aspect. When that page sits ABOVE the viewport, the
  /// resize shifts every page below it — including the one being
  /// read — by the height delta, while the scroll offset stays
  /// fixed, so the viewport lands on older pages. On a slow
  /// connection the pages above the reader decode minutes after
  /// he scrolled past them, so the v1.4.3 assumption ("pages above
  /// the viewport have already decoded") does not hold for him.
  ///
  /// The fix: move the scroll offset by the same delta, so the
  /// viewport keeps showing the same content. Only when the page
  /// starts above the viewport top — a resize at or below the
  /// viewport top cannot move what the viewport shows. Applied in
  /// a post-frame callback, after the new height has laid out, so
  /// the correction is exact; [jumpTo] is the right call there
  /// (not in layout). A page whose aspect was already known
  /// (a retry remount re-reports the same aspect) is a no-op.
  void _onPageAspectKnown(int index, double aspect) {
    if (_mode != 'webtoon' || _viewportWidth <= 0) return;
    final oldAspect = _pageAspects[index] ?? kReaderPageAspectRatio;
    if (aspect == oldAspect) return;
    _pageAspects[index] = aspect;
    final oldHeight = _viewportWidth / oldAspect;
    final delta = _viewportWidth / aspect - oldHeight;
    if (delta == 0) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _mode != 'webtoon' || !_scroll.hasClients) return;
      // Re-check at apply time: the user may have scrolled since
      // the frame arrived, and other pages may have resized in the
      // same frame — the top offset is recomputed from the current
      // heights, so the correction stays exact. The correction is
      // the fraction of the page that sits above the viewport top,
      // times the height delta: a page ENTIRELY above the viewport
      // shifts everything below it by the full delta, but a page
      // the viewport top sits INSIDE (the page being read) only
      // shifts the viewport-top content by the fraction of the
      // page above that line — the image rescales with its box, so
      // the same fraction of the image must stay at the top. A
      // full-delta jump on a straddling page would shove the view
      // back onto the previous page: the very bug this fixes.
      // Judged on the OLD geometry (oldHeight, captured above):
      // the correction preserves the content that was at the
      // viewport top before the resize.
      final pageTop = _pageTopOffset(index);
      final offset = _scroll.offset;
      double correction;
      if (offset >= pageTop + oldHeight) {
        correction = delta;
      } else if (offset > pageTop) {
        correction = delta * (offset - pageTop) / oldHeight;
      } else {
        return;
      }
      _scroll.jumpTo(
        (offset + correction).clamp(0.0, _scroll.position.maxScrollExtent),
      );
    });
  }

  void _onPageChanged(int i) {
    // The page being left returns to 1x, so swiping back to it
    // never lands on a stale zoomed view (v1.8.3).
    final previous = _pagedZoom[_pageIndex];
    if (previous != null && i != _pageIndex) {
      previous.value = Matrix4.identity();
    }
    _pagedZoomed =
        ReaderZoom.isZoomed(ReaderZoom.scaleOf(_pagedZoomFor(i).value));
    _pageIndex = i;
    _lastPageIndex = i;
    context.read<AppStore>().savePosition(_chapter.id, i.toDouble(),
        mode: 'paged');
    _precacheAhead(i);
    // v1.7.0: the loader re-prioritises around the new position —
    // the pages ahead of where the user jumped to load first.
    _pageLoader?.setPosition(i);
    setState(() {}); // refresh the page indicator
  }

  void _saveCurrentPosition() {
    final store = context.read<AppStore>();
    if (_mode == 'paged') {
      store.savePosition(_chapter.id, _pageIndex.toDouble(), mode: 'paged');
    } else if (_scroll.hasClients) {
      store.savePosition(_chapter.id, _scroll.offset, mode: 'webtoon');
    }
  }

  /// Retry ONE failed page (the error tile's button, v1.4.3): evict
  /// the page from Flutter's image cache and remount it (via the
  /// retry count in its key — see [_pageImage]) so it re-fetches.
  /// The rest of the chapter is untouched. The old behaviour reloaded
  /// the whole chapter (re-scrape + reload every page), which on a
  /// flaky connection usually failed the same pages again; the
  /// whole-chapter reload still lives on the top bar's refresh button
  /// ([_refreshPages]).
  Future<void> _retryPage(int index) async {
    final data = _data;
    if (!mounted || data == null || index < 0 || index >= data.pages.length) {
      return;
    }
    final url = data.pages[index].sourceUrl;
    final provider =
        _isLocalPage(url) ? FileImage(File(url)) : ScrapedImageProvider(url);
    PaintingBinding.instance.imageCache.evict(provider);
    if (_isLocalPage(url)) {
      // Downloaded page that fails to decode (v1.8.2): remounting
      // the same corrupt file can never heal. Delete it and
      // re-queue the chapter download — resume re-fetches only
      // missing/incomplete pages.
      try {
        await File(url).delete();
      } catch (e) { debugPrint('ignored error: $e'); }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('That downloaded page was damaged — '
              're-downloading it.')));
      unawaited(
          DownloadManager.instance.downloadChapter(widget.manga, _chapter));
    }
    // Also evict the scraper's own caches (v1.4.4): a fetch that
    // returned the WRONG bytes with a 200 (an HTML error page, or
    // a truncated image cached before v1.4.4's truncation check)
    // would otherwise be re-served from memory/disk and fail the
    // decode again — Retry must re-fetch for real, not re-show a
    // cached failure. A plain network failure never wrote to
    // those caches, so this is a no-op for the common case.
    if (!_isLocalPage(url)) {
      // Evict + remount immediately (v1.8.2): evict's synchronous
      // part drops memory/in-flight, and the scraper's
      // recently-evicted set stops the remount re-reading the
      // not-yet-deleted disk entry.
      unawaited(ImageScraper.instance.evict(url));
    }
    setState(() {
      _pageRetryCount[index] = (_pageRetryCount[index] ?? 0) + 1;
    });
  }

  /// Retry the pages the crawl could not resolve (v1.7.5 — the
  /// failed-hole tile's button): re-run the chapter crawl with the
  /// resolved pages as alreadyKnown, so only the gaps (and pages
  /// past the frontier) are fetched. The crawl reports healed pages
  /// through onPage — each fills its hole in place — and finishes
  /// through onComplete, which rebuilds the failed set from whatever
  /// is still missing. Guards: only after the crawl completed (the
  /// button only exists then), and one re-crawl at a time.
  /// A re-crawl that itself times out or errors restores the failed
  /// tiles instead of stranding the chapter on "Still loading" — the
  /// timed-out crawl keeps running in the background and can still
  /// heal holes late through the same generation's callbacks.
  Future<void> _retryMissingPages() async {
    if (!mounted ||
        _holeRetryRunning ||
        _failedHolePages.isEmpty ||
        !_crawlComplete) {
      return;
    }
    final store = context.read<AppStore>();
    final chapter = _chapter;
    final generation = _loadGeneration;
    _holeRetryRunning = true;
    setState(() {
      _crawlComplete = false;
      _crawlStalled = false;
      _failedHolePages.clear();
    });
    final alreadyKnown = Map<int, String>.from(_streamByPage);
    try {
      final data = await store.catalog.pages(
        widget.manga,
        chapter,
        onPage: (page, url) {
          if (generation != _loadGeneration || !mounted) return;
          _onStreamPage(page, url, chapter, store, restorePosition: false);
        },
        onComplete: (urls) {
          if (generation != _loadGeneration || !mounted) return;
          _onCrawlComplete(
              urls, chapter, store, _cacheKey(chapter.id, store.adult));
        },
        alreadyKnown: alreadyKnown.isEmpty ? null : alreadyKnown,
      ).timeout(_kChapterLoadTimeout);
      // v1.8.2: a source returning without onComplete stranded the
      // chapter on "Still loading" with no Retry. Finish here, and
      // restart the loader if it had already finished so healed
      // pages background-load.
      if (generation == _loadGeneration && mounted && !_crawlComplete) {
        _onCrawlComplete([for (final p in data.pages) p.sourceUrl], chapter,
            store, _cacheKey(chapter.id, store.adult));
        if (_pageLoader != null && !_pageLoader!.isRunning) {
          _pageLoader = null;
          _startPageLoader();
        }
      }
    } catch (_) {
      // The re-crawl died (timeout/error) before finishing: the holes
      // stay holes, and the crawl is marked complete again so the
      // failed tiles come back with Retry instead of the chapter
      // sitting on "Still loading" with nothing to tap.
      if (!mounted || generation != _loadGeneration) {
        _holeRetryRunning = false;
        return;
      }
      _refreshFailedHoles();
      setState(() {
        _crawlComplete = true;
      });
    }
    _holeRetryRunning = false;
  }

  Future<void> _refreshPages() async {
    // Force a re-scrape (heals expired image URLs). Bounded by
    // [_kChapterLoadTimeout] (v1.4.8 — was 60 s in v1.4.7): the old
    // unbounded pages fetch could stall for minutes (stacked
    // fallback chain, gallery / MangaTown crawls) with no feedback
    // at all — the refresh button appeared to do nothing. A timeout
    // shows the same SnackBar a failed refresh shows, with fixed
    // text (never the raw TimeoutException text). Same 10 min cap
    // as the chapter load: a slow-but-alive refresh on a 0.3 KB/s
    // link must be allowed to finish, not killed at 60 s.
    final store = context.read<AppStore>();
    // v1.8.2: capture identity at entry — after the long await the
    // user may be reading another chapter, and the refreshed list
    // was saved/cached under THAT chapter's id.
    final chapter = _chapter;
    final generation = _loadGeneration;
    _pagesCache.remove(_cacheKey(chapter.id, store.adult));
    // A refresh replaces the page list: stop the old background load
    // (v1.6.2) so it cannot keep fetching the stale list.
    _pageLoader?.stop();
    _pageLoader = null;
    _nextChapterLoader?.stop();
    _nextChapterLoader = null;
    try {
      final data = await store.catalog
          .pages(widget.manga, chapter, refresh: true)
          .timeout(_kChapterLoadTimeout);
      if (!mounted || generation != _loadGeneration) return;
      _pagesCache[_cacheKey(chapter.id, store.adult)] = data;
      // A refresh replaces the page list: sync the streaming
      // structures (v1.7.1) so the loader and the persisted list see
      // the fresh URLs, not the stale ones — and persist them, so a
      // later load resumes from the refreshed list.
      _streamByPage.clear();
      for (var i = 0; i < data.pages.length; i++) {
        if (data.pages[i].sourceUrl.isNotEmpty) {
          _streamByPage[i + 1] = data.pages[i].sourceUrl;
        }
      }
      _streamUrls
        ..clear()
        ..addAll([for (final p in data.pages) p.sourceUrl]);
      _crawlComplete = true;
      _crawlStalled = false;
      _streamFinalLength = _streamUrls.length;
      _refreshFailedHoles();
      unawaited(store.savePageList(chapter.id, _streamUrls, replace: true));
      setState(() {
        _data = _withSiblings(data, chapter);
        _error = false;
        _errorMsg = null;
        _precached.clear();
        _loadedPageIndices.clear();
        _failedPageSlots.clear();
        _stalledPageSlots.clear();
        // v1.8.2: stale aspects/retry counts from the old list made
        // scroll-anchor math wrong after a refresh.
        _pageAspects.clear();
        _pageRetryCount.clear();
        if (data.pages.isNotEmpty) {
          _pageIndex = _pageIndex.clamp(0, data.pages.length - 1);
          _lastPageIndex = _pageIndex;
        }
      });
      _startPageLoader();
      if (_mode == 'paged') _setupPagedController();
      final current = _data;
      if (current != null) _warmNextChapter(current);
    } on TimeoutException {
      if (mounted && generation == _loadGeneration) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Loading timed out. Please try again.')));
      }
    } catch (e) {
      if (mounted && generation == _loadGeneration) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(
                userFacingError(e) ?? 'Could not refresh. Please try again.')));
      }
    }
  }

  /// Delete-after-reading (v1.7.7, opt-in, default off): when the
  /// user finished (>=90% of pages) a downloaded chapter and leaves
  /// it, remove the download. Read marks/history are untouched.
  void _maybeDeleteAfterRead() {
    final data = _data;
    if (data == null || data.pages.isEmpty) return;
    final dm = DownloadManager.instance;
    if (!dm.isDownloaded(_chapter.id)) return;
    final reached = _mode == 'paged'
        ? (_pageIndex + 1) / data.pages.length
        : _webtoonPage / data.pages.length;
    if (reached < 0.9) return;
    final chapterId = _chapter.id;
    unawaited(DownloadSettings.deleteAfterRead().then((on) async {
      if (on) await dm.deleteChapter(chapterId);
    }));
  }

  void _goToChapter(String? id) {
    if (id == null || id.isEmpty) return;
    // Offline integrity (v1.7.7): next/prev into a chapter that is
    // not downloaded while offline shows a clean message instead of
    // a network stall. Downloaded chapters navigate freely.
    final store = context.read<AppStore>();
    if (store.offline && !DownloadManager.instance.isDownloaded(id)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content:
              Text('That chapter is not downloaded — it needs a connection.'),
        ),
      );
      return;
    }
    _maybeDeleteAfterRead();
    // Save current position before leaving.
    _saveCurrentPosition();
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _loadChapter(_chapterForId(id));
  }

  /// Go to the series detail page for the title being read. The reader
  /// already holds the full [Manga] (widget.manga), so nothing is
  /// re-fetched here — DetailScreen loads its own detail from it, the
  /// same as opening a title from Home. Works in both reading modes
  /// and for downloaded chapters: the button is in the shared top bar
  /// and chapter picker, never inside a mode-specific view. When the
  /// reader was opened from the detail page, just pop back to it —
  /// no duplicate page, no network needed.
  void _openSeries() {
    _saveCurrentPosition();
    if (widget.openedFromDetail) {
      Navigator.of(context).maybePop();
      return;
    }
    final offlineDetail =
        DownloadManager.instance.offlineDetailFor(widget.manga.id);
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => DetailScreen(
        manga: widget.manga,
        initialDetail: context.read<AppStore>().offline ? offlineDetail : null,
      ),
    ));
  }

  void _goToPage(int index) {
    final data = _data;
    final controller = _pageController;
    if (data == null || controller == null || !controller.hasClients) return;
    final target = index.clamp(0, data.pages.length - 1);
    if (target == _pageIndex) return;
    controller.animateToPage(
      target,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
  }


  // ---------- Zoom + display settings (v1.8.3) ----------

  void _onWebtoonZoomChanged() {
    final zoomed =
        ReaderZoom.isZoomed(ReaderZoom.scaleOf(_webtoonZoom.value));
    if (zoomed != _webtoonZoomed && mounted) {
      setState(() => _webtoonZoomed = zoomed);
    }
  }

  TransformationController _pagedZoomFor(int index) {
    return _pagedZoom.putIfAbsent(index, () {
      final controller = TransformationController();
      controller.addListener(() {
        if (index != _pageIndex || !mounted) return;
        final zoomed =
            ReaderZoom.isZoomed(ReaderZoom.scaleOf(controller.value));
        if (zoomed != _pagedZoomed) {
          setState(() => _pagedZoomed = zoomed);
        }
      });
      return controller;
    });
  }

  /// Reset every zoom transform to identity. Called on chapter
  /// change and mode switch so a zoomed view never leaks into the
  /// next chapter/mode; paged page changes reset just the page
  /// being left (see [_onPageChanged]).
  void _resetZoom() {
    _zoomAnim?.stop();
    _webtoonZoom.value = Matrix4.identity();
    for (final c in _pagedZoom.values) {
      c.value = Matrix4.identity();
    }
    _webtoonZoomed = false;
    _pagedZoomed = false;
  }

  /// Double-tap zoom toggle with a short eased animation toward
  /// the tap point (or back to identity when already zoomed).
  void _doubleTapZoom(
      TransformationController controller, Offset globalPoint, Size viewport,
      {GlobalKey? viewKey}) {
    var local = globalPoint;
    final box = viewKey?.currentContext?.findRenderObject() as RenderBox?;
    if (box != null && box.hasSize) {
      local = box.globalToLocal(globalPoint);
    }
    final target = ReaderZoom.doubleTapMatrix(
      currentScale: ReaderZoom.scaleOf(controller.value),
      tap: local,
      viewport: viewport,
    );
    _zoomAnim?.dispose();
    final anim = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
    );
    _zoomAnim = anim;
    _zoomTween = Matrix4Tween(begin: controller.value, end: target)
        .animate(CurvedAnimation(parent: anim, curve: Curves.easeOut));
    _zoomTween!.addListener(() {
      controller.value = _zoomTween!.value;
    });
    anim.forward();
  }

  Future<void> _setBrightness(double value) async {
    final v = ReaderSettings.clampBrightness(value);
    if (mounted) setState(() => _brightness = v);
    _prefs ??= await SharedPreferences.getInstance();
    await _prefs!.setDouble(ReaderSettings.kBrightness, v);
  }

  Future<void> _setPageGap(double value) async {
    final v = ReaderSettings.clampPageGap(value);
    if (v == _pageGap) return;
    // Preserve the reading fraction across the gap change: the
    // extent grows/shrinks by gap x pages, so the same pixel
    // offset would land on different content.
    double? fraction;
    if (_mode == 'webtoon' && _scroll.hasClients) {
      final max = _scroll.position.maxScrollExtent;
      if (max > 0) fraction = (_scroll.offset / max).clamp(0.0, 1.0);
    }
    if (mounted) setState(() => _pageGap = v);
    if (fraction != null) {
      final f = fraction;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scroll.hasClients) return;
        _scroll.jumpTo(
          (f * _scroll.position.maxScrollExtent)
              .clamp(0.0, _scroll.position.maxScrollExtent),
        );
      });
    }
    _prefs ??= await SharedPreferences.getInstance();
    await _prefs!.setDouble(ReaderSettings.kPageGap, v);
  }

  Future<void> _setWarmth(double value) async {
    final v = ReaderSettings.clampWarmth(value);
    if (mounted) setState(() => _warmth = v);
    _prefs ??= await SharedPreferences.getInstance();
    await _prefs!.setDouble(ReaderSettings.kWarmth, v);
  }

  Future<void> _setReadingDirection(String value) async {
    final v = ReaderSettings.normalizeDirection(value);
    if (v == _readingDirection) return;
    if (mounted) setState(() => _readingDirection = v);
    _prefs ??= await SharedPreferences.getInstance();
    await _prefs!.setString(ReaderSettings.kReadingDirection, v);
  }

  Future<void> _setPageFit(String value) async {
    final v = ReaderSettings.normalizePageFit(value);
    if (v == _pageFit) return;
    if (mounted) setState(() => _pageFit = v);
    _prefs ??= await SharedPreferences.getInstance();
    await _prefs!.setString(ReaderSettings.kPageFit, v);
  }

  Future<void> _setBackground(String value) async {
    final v = ReaderSettings.normalizeBackground(value);
    if (v == _background) return;
    if (mounted) setState(() => _background = v);
    _prefs ??= await SharedPreferences.getInstance();
    await _prefs!.setString(ReaderSettings.kBackground, v);
  }

  Future<void> _setEdgeTapChapterNav(bool value) async {
    if (value == _edgeTapChapterNav) return;
    if (mounted) setState(() => _edgeTapChapterNav = value);
    _prefs ??= await SharedPreferences.getInstance();
    await _prefs!.setBool(ReaderSettings.kEdgeTapChapterNav, value);
  }

  BoxFit _pagedBoxFit() => switch (_pageFit) {
        'width' => BoxFit.fitWidth,
        'height' => BoxFit.fitHeight,
        _ => BoxFit.contain,
      };

  void _seekToFraction(double fraction, ChapterPages data) {
    final f = fraction.clamp(0.0, 1.0);
    _stopAutoScroll();
    if (_mode == 'paged') {
      final total = data.pages.length;
      if (total <= 0) return;
      final target = (f * (total - 1)).round().clamp(0, total - 1);
      final controller = _pageController;
      if (controller != null && controller.hasClients) {
        controller.jumpToPage(target);
      }
      return;
    }
    if (!_scroll.hasClients) return;
    final max = _scroll.position.maxScrollExtent;
    if (max <= 0) return;
    _scroll.jumpTo((f * max).clamp(0.0, max));
  }

  /// Reader display settings sheet (v1.8.3+): brightness dimming,
  /// warmth tint, background, page gap, auto-scroll, reading mode,
  /// reading direction (LTR/RTL), paged fit, and edge-tap chapter nav.
  void _showReaderSettings() {
    final adult = context.read<AppStore>().adult;
    final accent = XcomixTheme.modePrimary(adult);
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: XcomixTheme.background2,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) => SafeArea(
          key: const Key('reader-settings-sheet'),
          child: SingleChildScrollView(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 22),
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
                  const SizedBox(height: 16),
                  const Text('Reader settings',
                      style: XcomixTheme.titleMedium),
                  const SizedBox(height: 18),
                  Row(
                    children: [
                      Icon(Icons.brightness_6_outlined,
                          size: 20, color: accent),
                      const SizedBox(width: 12),
                      const Expanded(
                        child: Text('Brightness',
                            style: TextStyle(
                                color: XcomixTheme.text,
                                fontWeight: FontWeight.w600)),
                      ),
                      Text('${(_brightness * 100).round()}%',
                          style: const TextStyle(
                              color: XcomixTheme.dimText, fontSize: 13)),
                    ],
                  ),
                  Slider(
                    key: const Key('reader-brightness-slider'),
                    value: _brightness,
                    min: ReaderSettings.minBrightness,
                    max: ReaderSettings.maxBrightness,
                    activeColor: accent,
                    onChanged: (v) {
                      setSheetState(() {});
                      _setBrightness(v);
                    },
                  ),
                  Row(
                    children: [
                      Icon(Icons.wb_sunny_outlined, size: 20, color: accent),
                      const SizedBox(width: 12),
                      const Expanded(
                        child: Text('Eye comfort warmth',
                            style: TextStyle(
                                color: XcomixTheme.text,
                                fontWeight: FontWeight.w600)),
                      ),
                      Text(
                          _warmth <= 0.005
                              ? 'Off'
                              : '${((_warmth / ReaderSettings.maxWarmth) * 100).round()}%',
                          style: const TextStyle(
                              color: XcomixTheme.dimText, fontSize: 13)),
                    ],
                  ),
                  Slider(
                    key: const Key('reader-warmth-slider'),
                    value: _warmth,
                    min: ReaderSettings.minWarmth,
                    max: ReaderSettings.maxWarmth,
                    activeColor: const Color(0xFFD96C33),
                    onChanged: (v) {
                      setSheetState(() {});
                      _setWarmth(v);
                    },
                  ),
                  Row(
                    children: [
                      Icon(Icons.vertical_align_center,
                          size: 20, color: accent),
                      const SizedBox(width: 12),
                      const Expanded(
                        child: Text('Page gap',
                            style: TextStyle(
                                color: XcomixTheme.text,
                                fontWeight: FontWeight.w600)),
                      ),
                      Text(
                          _pageGap == 0
                              ? 'None'
                              : '${_pageGap.round()} px',
                          style: const TextStyle(
                              color: XcomixTheme.dimText, fontSize: 13)),
                    ],
                  ),
                  Slider(
                    key: const Key('reader-page-gap-slider'),
                    value: _pageGap,
                    min: ReaderSettings.minPageGap,
                    max: ReaderSettings.maxPageGap,
                    divisions: 16,
                    activeColor: accent,
                    onChanged: (v) {
                      setSheetState(() {});
                      _setPageGap(v);
                    },
                  ),
                  Row(
                    children: [
                      Icon(Icons.play_circle_outline, size: 20, color: accent),
                      const SizedBox(width: 12),
                      const Expanded(
                        child: Text('Auto-scroll speed',
                            style: TextStyle(
                                color: XcomixTheme.text,
                                fontWeight: FontWeight.w600)),
                      ),
                      Text(
                          _mode == 'paged'
                              ? 'Page every ${ReaderSettings.autoAdvanceInterval(_autoScrollSpeed).inSeconds}s'
                              : '${_autoScrollSpeed.round()} px/s',
                          style: const TextStyle(
                              color: XcomixTheme.dimText, fontSize: 13)),
                    ],
                  ),
                  Slider(
                    key: const Key('reader-auto-scroll-speed-slider'),
                    value: _autoScrollSpeed,
                    min: ReaderSettings.minAutoScrollSpeed,
                    max: ReaderSettings.maxAutoScrollSpeed,
                    divisions: 18,
                    activeColor: accent,
                    onChanged: (v) {
                      setSheetState(() {});
                      _setAutoScrollSpeed(v);
                    },
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Icon(Icons.menu_book_outlined, size: 20, color: accent),
                      const SizedBox(width: 12),
                      const Expanded(
                        child: Text('Reading mode',
                            style: TextStyle(
                                color: XcomixTheme.text,
                                fontWeight: FontWeight.w600)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      NeonPill(
                        label: 'Webtoon',
                        icon: Icons.view_stream,
                        selected: _mode == 'webtoon',
                        onTap: () {
                          setSheetState(() {});
                          _setMode('webtoon');
                        },
                      ),
                      NeonPill(
                        label: 'Paginated',
                        icon: Icons.view_carousel_outlined,
                        selected: _mode == 'paged',
                        onTap: () {
                          setSheetState(() {});
                          _setMode('paged');
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  const Text('Direction (Paginated)',
                      style: TextStyle(
                          color: XcomixTheme.dimText,
                          fontSize: 12,
                          fontWeight: FontWeight.w700)),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    children: [
                      ChoiceChip(
                        label: const Text('Left → Right'),
                        selected: _readingDirection == 'ltr',
                        onSelected: (_) {
                          setSheetState(() {});
                          _setReadingDirection('ltr');
                        },
                      ),
                      ChoiceChip(
                        label: const Text('Right → Left (Manga)'),
                        selected: _readingDirection == 'rtl',
                        onSelected: (_) {
                          setSheetState(() {});
                          _setReadingDirection('rtl');
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  const Text('Page fit (Paginated)',
                      style: TextStyle(
                          color: XcomixTheme.dimText,
                          fontSize: 12,
                          fontWeight: FontWeight.w700)),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final entry in const [
                        ('contain', 'Contain'),
                        ('width', 'Fit Width'),
                        ('height', 'Fit Height'),
                      ])
                        ChoiceChip(
                          label: Text(entry.$2),
                          selected: _pageFit == entry.$1,
                          onSelected: (_) {
                            setSheetState(() {});
                            _setPageFit(entry.$1);
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  const Text('Background',
                      style: TextStyle(
                          color: XcomixTheme.dimText,
                          fontSize: 12,
                          fontWeight: FontWeight.w700)),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      for (final entry in const [
                        ('nearBlack', 'Near Black'),
                        ('black', 'Pure Black'),
                        ('darkGray', 'Dark Gray'),
                        ('white', 'White'),
                      ])
                        ChoiceChip(
                          label: Text(entry.$2),
                          selected: _background == entry.$1,
                          onSelected: (_) {
                            setSheetState(() {});
                            _setBackground(entry.$1);
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    activeColor: accent,
                    title: const Text('Edge-tap chapter jump (Webtoon)',
                        style: TextStyle(
                            color: XcomixTheme.text,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600)),
                    subtitle: const Text(
                        'Tap left/right edges to jump chapters',
                        style: TextStyle(
                            color: XcomixTheme.dimText, fontSize: 11.5)),
                    value: _edgeTapChapterNav,
                    onChanged: (v) {
                      setSheetState(() {});
                      _setEdgeTapChapterNav(v);
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }


  // ---------- Auto-scroll (v1.8.3) ----------

  void _toggleAutoScroll() {
    if (_autoScroll) {
      _stopAutoScroll();
    } else {
      _startAutoScroll();
    }
  }

  void _startAutoScroll() {
    if (_data == null) return;
    _autoScrollTimer?.cancel();
    _autoScrollLastTick = DateTime.now();
    _autoAdvanceAt =
        DateTime.now().add(ReaderSettings.autoAdvanceInterval(_autoScrollSpeed));
    if (mounted) setState(() => _autoScroll = true);
    _autoScrollTimer =
        Timer.periodic(const Duration(milliseconds: 16), (_) {
      if (!mounted || !_autoScroll) return;
      final now = DateTime.now();
      if (_mode == 'paged') {
        final data = _data;
        if (data == null) return;
        if (_pagedZoomed) {
          _autoAdvanceAt =
              now.add(ReaderSettings.autoAdvanceInterval(_autoScrollSpeed));
          return;
        }
        if (_autoAdvanceAt != null && now.isBefore(_autoAdvanceAt!)) return;
        _autoAdvanceAt =
            now.add(ReaderSettings.autoAdvanceInterval(_autoScrollSpeed));
        if (_pageIndex >= data.pages.length - 1) {
          _autoScrollReachedEnd(data);
        } else {
          _goToPage(_pageIndex + 1);
        }
        return;
      }
      // Webtoon: constant-velocity scroll. Zoomed view pauses the
      // motion (the user is inspecting, not reading forward).
      if (_webtoonZoomed || !_scroll.hasClients) {
        _autoScrollLastTick = now;
        return;
      }
      final last = _autoScrollLastTick ?? now;
      _autoScrollLastTick = now;
      final dt = now.difference(last).inMilliseconds / 1000.0;
      if (dt <= 0 || dt > 0.25) return;
      final pos = _scroll.position;
      final target = _scroll.offset + _autoScrollSpeed * dt;
      if (target >= pos.maxScrollExtent) {
        _scroll.jumpTo(pos.maxScrollExtent);
        final data = _data;
        if (data != null) _autoScrollReachedEnd(data);
        return;
      }
      _scroll.jumpTo(target);
    });
  }

  void _stopAutoScroll() {
    _autoScrollTimer?.cancel();
    _autoScrollTimer = null;
    _autoScrollLastTick = null;
    _autoAdvanceAt = null;
    if (_autoScroll && mounted) {
      setState(() => _autoScroll = false);
    } else {
      _autoScroll = false;
    }
  }

  /// Auto-scroll hit the chapter end: stop and offer the next
  /// chapter through the existing navigation flow.
  void _autoScrollReachedEnd(ChapterPages data) {
    _stopAutoScroll();
    if (!mounted) return;
    final nextId = data.nextChapterId;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text('End of chapter'),
        action: nextId == null
            ? SnackBarAction(
                label: 'Back to series',
                onPressed: () => Navigator.of(context).maybePop(),
              )
            : SnackBarAction(
                label: 'Next chapter',
                onPressed: () => _goToChapter(nextId),
              ),
      ),
    );
  }

  Future<void> _setAutoScrollSpeed(double value) async {
    final v = ReaderSettings.clampAutoScrollSpeed(value);
    if (mounted) setState(() => _autoScrollSpeed = v);
    _autoAdvanceAt =
        DateTime.now().add(ReaderSettings.autoAdvanceInterval(v));
    _prefs ??= await SharedPreferences.getInstance();
    await _prefs!.setDouble(ReaderSettings.kAutoScrollSpeed, v);
  }

  /// Chapter comments bottom sheet (v1.8.3 polish): pinned header
  /// naming the chapter + pinned composer, scrolling list between.
  /// Chapter identity is the chapter's own id within the series id
  /// (the existing manga_key/chapter_key convention) — stable for
  /// the copy of the series the user is reading, including
  /// downloaded chapters, whose ids are the same persisted ids.
  /// Reading/posting needs a connection; offline the sheet shows
  /// the honest unavailable state with Retry.
  void _showComments() {
    _stopAutoScroll();
    final num = _chapter.number.trim();
    final label =
        num.isNotEmpty ? 'Chapter $num comments' : 'Chapter comments';
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: XcomixTheme.background2,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
        child: SizedBox(
          height: MediaQuery.of(ctx).size.height * 0.82,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
            child: CommentsWidget(
              mangaId: widget.manga.id,
              chapterId: _chapter.id,
              chapterLabel: label,
              inSheet: true,
            ),
          ),
        ),
      ),
    );
  }

  void _showChapterPicker() {
    final data = _data;
    // Mode-aware accent (v1.7.5 audit): the picker's selection
    // colour follows the mode (cyan safe / ember adult) instead of
    // staying cyan in adult mode. Safe-mode pixels are unchanged:
    // modePrimary(false) is cyan.
    final adult = context.read<AppStore>().adult;
    final list = _chapters.isNotEmpty ? _chapters : <Chapter>[];
    final chapters = list.isNotEmpty
        ? list
        : (data != null
            ? [
                Chapter(
                    id: data.chapter.id,
                    mangaId: data.chapter.mangaId,
                    number: data.chapter.number,
                    title: data.chapter.title)
              ]
            : <Chapter>[]);
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: XcomixTheme.background2,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => _MangaChapterPickerSheet(
        mangaTitle: widget.manga.title,
        chapters: chapters,
        currentChapterId: _chapter.id,
        accent: XcomixTheme.modePrimary(adult),
        onViewSeries: () {
          Navigator.pop(ctx);
          _openSeries();
        },
        onSelect: (c) {
          Navigator.pop(ctx);
          if (c.id != _chapter.id) _goToChapter(c.id);
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final data = _data;
    final isPaged = _mode == 'paged';
    // v1.7.4: the scroll anchor's height model (width / aspect)
    // needs the viewport width; captured here because the aspect
    // callback arrives outside build.
    _viewportWidth = MediaQuery.sizeOf(context).width;
    final bgColor = ReaderSettings.backgroundColor(_background);
    return Scaffold(
      backgroundColor: bgColor,
      // Offline banner (v1.4.1): the reader is a pushed screen, so the
      // shell banner does not cover it. Retry reloads the current
      // chapter — downloaded chapters load from local files either way.
      body: Column(
        children: [
          OfflineBanner(onRetry: () => _loadChapter(_chapter)),
          Expanded(
            child: _loading
                ? _loadingState()
                : _adultBlocked
                    ? Stack(children: [
                        _adultGate(),
                        _topBar(_loadingChapterTitle, forceShow: true),
                      ])
                    : _error
                        ? Stack(children: [
                            EmptyState(
                                icon: Icons.broken_image_outlined,
                                message: _errorMsg ??
                                    'Could not load chapter pages.',
                                onRetry: () => _loadChapter(_chapter)),
                            _topBar(_loadingChapterTitle, forceShow: true),
                          ])
                        : data == null || data.pages.isEmpty
                            ? Stack(children: [
                                EmptyState(
                                    icon: Icons.broken_image_outlined,
                                    message:
                                        'No pages found for this chapter.',
                                    onRetry: _refreshPages),
                                _topBar(_loadingChapterTitle,
                                    forceShow: true),
                              ])
                            : Stack(
                                children: [
                                  Listener(
                                    // Any touch pauses auto-scroll
                                    // (v1.8.3): the reader taking
                                    // over always wins.
                                    onPointerDown: (_) {
                                      if (_autoScroll) _stopAutoScroll();
                                    },
                                    child: isPaged
                                        ? _buildPagedReader(data)
                                        : _buildWebtoonReader(data),
                                  ),
                                  if (_warmth > 0.005)
                                    Positioned.fill(
                                      child: IgnorePointer(
                                        child: Container(
                                          color: const Color(0xFFD96C33)
                                              .withOpacity(_warmth),
                                        ),
                                      ),
                                    ),
                                  // Brightness dimming (v1.8.3): black
                                  // overlay over the pages only — the
                                  // chrome above it stays full-bright
                                  // so controls remain readable.
                                  if (_brightness < 1)
                                    Positioned.fill(
                                      child: IgnorePointer(
                                        child: Container(
                                          color: Colors.black.withOpacity(
                                              ReaderSettings.dimOpacity(
                                                  _brightness)),
                                        ),
                                      ),
                                    ),
                                  _pagePill(data),
                                  _topBar(_chapterTitle(data),
                                      onRefresh: _refreshPages),
                                  _bottomBar(data),
                                ],
                              ),
          ),
        ],
      ),
    );
  }

  Widget _adultGate() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: GlassPanel(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
          glowColor: XcomixTheme.crimson,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.no_adult_content,
                  size: 48, color: XcomixTheme.crimson),
              const SizedBox(height: 16),
              const Text('This chapter belongs to an 18+ series.',
                  textAlign: TextAlign.center, style: XcomixTheme.titleMedium),
              const SizedBox(height: 20),
              NeonButton(
                label: 'Turn on 18+ mode',
                onPressed: () async {
                  // v1.7.5: this used to flip to adult with NO confirm
                  // at all — an age-gate bypass. Same shared dialog as
                  // every other switch to adult.
                  final store = context.read<AppStore>();
                  final ok = await showAdultConfirmDialog(context);
                  if (!ok) return;
                  if (!mounted) return;
                  store.setMode(ContentMode.adult);
                  _loadChapter(_chapter);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Loading state (v1.4.9, Issue 9): the old state was three dim
  /// shimmer boxes on the near-black reader background (#05060D) —
  /// white at 6% opacity, effectively invisible — so opening a
  /// chapter showed a black void with empty bars until the first
  /// page's "Downloading… 14 KB" pill appeared (video seq073–075).
  /// The reader now shows its real chrome from the first frame: the
  /// top bar with the chapter title (known synchronously from the
  /// opener — no network needed), a centered spinner with the series
  /// + chapter titles and an indeterminate progress bar, and the
  /// bottom bar with an indeterminate progress row. No image or
  /// network code changed — this is a UI-state fix only.
  Widget _loadingState() {
    return Stack(
      children: [
        Center(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(32, 96, 32, 110),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(
                  width: 44,
                  height: 44,
                  child: CircularProgressIndicator(
                    color: XcomixTheme.crimson,
                    strokeWidth: 3.5,
                  ),
                ),
                const SizedBox(height: 20),
                Text(
                  widget.manga.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: XcomixTheme.titleText,
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  _loadingChapterTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: XcomixTheme.dimText,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 16),
                SizedBox(
                  width: 160,
                  child: LinearProgressIndicator(
                    backgroundColor: Colors.white.withOpacity(0.2),
                    valueColor: AlwaysStoppedAnimation<Color>(
                      Theme.of(context).colorScheme.secondary,
                    ),
                    minHeight: 4,
                  ),
                ),
                const SizedBox(height: 10),
                const Text(
                  'Loading chapter…',
                  style: TextStyle(
                    color: XcomixTheme.dimText,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
        // Real chrome from the first frame: the top bar names the
        // chapter being loaded (refresh is disabled while a load is
        // already running) and the bottom bar shows indeterminate
        // progress instead of a page count it cannot know yet.
        _topBar(_loadingChapterTitle),
        _bottomBar(null),
      ],
    );
  }

  /// Chapter title for the loading state: the chapter itself carries
  /// its title/number synchronously (no network needed), so the
  /// reader can name what it is loading from the first frame. Falls
  /// back to the series title when the chapter has neither.
  String get _loadingChapterTitle {
    // Current chapter, not the opener's (v1.8.2): after Next/Prev
    // the loading screen named the previous chapter.
    final chapter = _chapter;
    if (chapter.title.isNotEmpty) return chapter.title;
    if (chapter.number.isNotEmpty) return 'Chapter ${chapter.number}';
    return widget.manga.title;
  }

  String _chapterTitle(ChapterPages? data) {
    if (data != null) {
      return data.chapter.title.isNotEmpty
          ? data.chapter.title
          : 'Chapter ${data.chapter.number}';
    }
    return _loadingChapterTitle;
  }


  /// Small page indicator shown only while the chrome is hidden
  /// (v1.8.3): the reader can always see where they are without
  /// bringing the full bars back. Fades with the chrome state.
  Widget _pagePill(ChapterPages data) {
    final progress = _progressFor(data);
    // Only built while chrome is hidden: with bars up, the bottom
    // bar already shows the same count, and a second invisible
    // copy is duplicate UI (and duplicate semantics).
    if (progress.total == 0 || !_uiHidden) {
      return const SizedBox.shrink();
    }
    return Positioned(
      bottom: 14,
      left: 0,
      right: 0,
      child: IgnorePointer(
        child: TweenAnimationBuilder<double>(
          tween: Tween(begin: 0, end: 1),
          duration: const Duration(milliseconds: 250),
          builder: (_, opacity, child) =>
              Opacity(opacity: opacity, child: child),
          child: Center(
            child: Container(
              key: const Key('reader-page-pill'),
              padding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
              decoration: BoxDecoration(
                color: const Color(0xB30C0E1D),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: Colors.white.withOpacity(0.14)),
              ),
              child: Text(
                '${progress.current} / ${progress.total}',
                style: const TextStyle(
                  color: XcomixTheme.titleText,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Floating top bar: close + chapter title + Series + reload.
  /// Slides/fades away with the bottom bar when the UI is hidden.
  /// Shared by both reading modes, so the Series button is always there.
  /// The panel is near-opaque dark (no glow) so page art behind it
  /// cannot wash the bar's text out.
  /// [title] is passed in (v1.4.9): the loading state reuses this
  /// bar with the chapter title known synchronously, before any
  /// pages exist. [onRefresh] is null while loading — a second
  /// reload must not start while a load is already running.
  Widget _topBar(String title,
      {VoidCallback? onRefresh, bool forceShow = false}) {
    // Mode-aware accent (v1.7.5 audit): the 'Series' icon follows
    // the mode (cyan safe / ember adult). Safe-mode pixels are
    // unchanged: modePrimary(false) is cyan.
    final adult = context.read<AppStore>().adult;
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: IgnorePointer(
        ignoring: _uiHidden && !forceShow,
        child: AnimatedSlide(
          offset: (_uiHidden && !forceShow)
              ? const Offset(0, -1.4)
              : Offset.zero,
          duration: const Duration(milliseconds: 320),
          curve: Curves.easeOutBack,
          child: AnimatedOpacity(
            opacity: (_uiHidden && !forceShow) ? 0 : 1,
            duration: const Duration(milliseconds: 250),
            child: SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: GlassPanel(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                  radius: 18,
                  fillColor: const Color(0xF20C0E1D),
                  child: Row(
                    children: [
                      IconButton(
                        icon: const Icon(Icons.close, color: XcomixTheme.text),
                        tooltip: 'Close reader',
                        onPressed: () => Navigator.of(context).maybePop(),
                      ),
                      Expanded(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              color: XcomixTheme.titleText,
                              fontSize: 15,
                              fontWeight: FontWeight.w700),
                        ),
                      ),
                      TextButton.icon(
                        onPressed: _openSeries,
                        icon: Icon(Icons.menu_book,
                            size: 18, color: XcomixTheme.modePrimary(adult)),
                        label: const Text(
                          'Series',
                          style: TextStyle(
                              color: XcomixTheme.titleText,
                              fontWeight: FontWeight.w700),
                        ),
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          minimumSize: const Size(0, 40),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                      ),
                      IconButton(
                        icon:
                            const Icon(Icons.refresh, color: XcomixTheme.text),
                        tooltip: 'Reload pages',
                        onPressed: onRefresh,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Floating bottom bar: prev / chapter picker / mode switch / next,
  /// plus the progress row (solid bar + plain page count) in BOTH
  /// reading modes. Near-opaque dark panel (no glow) so page art
  /// behind it cannot wash the controls out; all labels are solid
  /// near-white, no gradients anywhere in the bar (v1.4.1).
  /// [data] is null while the chapter loads (v1.4.9): prev/next are
  /// then disabled and the progress row is an indeterminate bar +
  /// "Loading…" instead of a page count the reader cannot know yet.
  Widget _bottomBar(ChapterPages? data) {
    final isPaged = _mode == 'paged';
    // Mode-aware accent (v1.7.5 audit): the reading-mode toggle icon
    // follows the mode (cyan safe / ember adult). Safe-mode pixels
    // are unchanged: modePrimary(false) is cyan.
    final adult = context.read<AppStore>().adult;
    final progress = data == null ? null : _progressFor(data);
    final prevId = data?.prevChapterId;
    final nextId = data?.nextChapterId;
    return Positioned(
      bottom: 0,
      left: 0,
      right: 0,
      child: IgnorePointer(
        ignoring: _uiHidden,
        child: AnimatedSlide(
          offset: _uiHidden ? const Offset(0, 1.4) : Offset.zero,
          duration: const Duration(milliseconds: 320),
          curve: Curves.easeOutBack,
          child: AnimatedOpacity(
            opacity: _uiHidden ? 0 : 1,
            duration: const Duration(milliseconds: 250),
            child: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: GlassPanel(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                  radius: 18,
                  fillColor: const Color(0xF20C0E1D),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButtonTheme(
                        data: IconButtonThemeData(
                          style: IconButton.styleFrom(
                            minimumSize: const Size(40, 44),
                            padding: EdgeInsets.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                        ),
                        child: Row(
                        children: [
                          IconButton(
                            icon: const Icon(Icons.skip_previous,
                                color: XcomixTheme.text),
                            tooltip: 'Previous chapter',
                            onPressed: prevId == null
                                ? null
                                : () => _goToChapter(prevId),
                          ),
                          Expanded(
                            child: TextButton(
                              onPressed: _showChapterPicker,
                              child: Text(
                                _chapterTitle(data),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    color: XcomixTheme.titleText,
                                    fontWeight: FontWeight.w600),
                              ),
                            ),
                          ),
                          IconButton(
                            icon: Icon(
                                isPaged
                                    ? Icons.view_agenda
                                    : Icons.auto_stories,
                                color: XcomixTheme.modePrimary(adult)),
                            tooltip: isPaged
                                ? 'Webtoon reading'
                                : 'Paginated reading',
                            onPressed: () =>
                                _setMode(isPaged ? 'webtoon' : 'paged'),
                          ),
                          IconButton(
                            key: const Key('reader-auto-scroll-button'),
                            icon: Icon(
                                _autoScroll
                                    ? Icons.pause_circle_filled
                                    : Icons.play_circle_outline,
                                color: _autoScroll
                                    ? XcomixTheme.modePrimary(adult)
                                    : XcomixTheme.text),
                            tooltip: _autoScroll
                                ? 'Stop auto-scroll'
                                : 'Auto-scroll',
                            onPressed: data == null ? null : _toggleAutoScroll,
                          ),
                          IconButton(
                            key: const Key('reader-settings-button'),
                            icon: const Icon(Icons.tune,
                                color: XcomixTheme.text),
                            tooltip: 'Reader settings',
                            onPressed: _showReaderSettings,
                          ),
                          IconButton(
                            key: const Key('reader-comments-button'),
                            icon: const Icon(Icons.chat_bubble_outline,
                                color: XcomixTheme.text),
                            tooltip: 'Chapter comments',
                            onPressed: _showComments,
                          ),
                          IconButton(
                            icon: const Icon(Icons.skip_next,
                                color: XcomixTheme.text),
                            tooltip: 'Next chapter',
                            onPressed: nextId == null
                                ? null
                                : () => _goToChapter(nextId),
                          ),
                        ],
                        ),
                      ),
                      // Progress row (v1.4.1): one clean row in both
                      // modes — solid bar + plain "3 / 165" text. The
                      // old gradient "Page 3 / 165" pill and the
                      // 3px gradient track are gone: the pill looked
                      // cheap and a 2% fill read as a broken sliver.
                      // While loading (data == null, v1.4.9) the row
                      // is an indeterminate bar + "Loading…" — the
                      // page count does not exist yet.
                      const SizedBox(height: 6),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        child: progress == null
                            ? Row(
                                children: [
                                  Expanded(
                                    child: LinearProgressIndicator(
                                      backgroundColor:
                                          Colors.white.withOpacity(0.14),
                                      valueColor: AlwaysStoppedAnimation<Color>(
                                        Theme.of(context).colorScheme.secondary,
                                      ),
                                      minHeight: 6,
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  const Text(
                                    'Loading…',
                                    style: TextStyle(
                                      color: XcomixTheme.titleText,
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              )
                            : ReaderProgressRow(
                                current: progress.current,
                                total: progress.total,
                                fraction: progress.fraction,
                                fillColor:
                                    Theme.of(context).colorScheme.secondary,
                                onSeek: data == null
                                    ? null
                                    : (f) => _seekToFraction(f, data),
                              ),
                      ),
                      // Background-load state (v1.6.2, count-then-load):
                      // "Loaded X / Y" while pages are still arriving
                      // in the background. The widget hides itself at
                      // 0 and at complete, so the bar is unchanged
                      // when there is nothing to report.
                      if (data != null)
                        ReaderLoadedLabel(
                          loaded: _loadedPages,
                          total: data.pages.length,
                          stillLoading: !_crawlComplete,
                        ),
                      // Stalled crawl (v1.7.1): the crawl ended with
                      // pages still missing, but the resolved pages
                      // are on screen. Say so plainly and offer
                      // Retry — it resumes from the persisted list,
                      // it never restarts the crawl from zero.
                      if (_crawlStalled)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          child: Row(
                            children: [
                              const Expanded(
                                child: Text(
                                  "Couldn't finish loading this chapter — showing the pages found so far.",
                                  style: TextStyle(
                                    color: XcomixTheme.dimText,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              TextButton(
                                onPressed: () => _loadChapter(_chapter),
                                child: const Text('Retry'),
                              ),
                            ],
                          ),
                        ),
                      const SizedBox(height: 2),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Current reading progress for the bottom bar, in either mode.
  /// Paged: exact page index. Webtoon: scroll-derived estimate
  /// (_webtoonPage / _webtoonFraction, kept current by _onScroll).
  ({int current, int total, double fraction}) _progressFor(ChapterPages data) {
    final total = data.pages.length;
    if (total == 0) return (current: 0, total: 0, fraction: 0.0);
    if (_mode == 'paged') {
      final current = (_pageIndex + 1).clamp(1, total);
      return (current: current, total: total, fraction: current / total);
    }
    final current = _webtoonPage.clamp(1, total);
    return (
      current: current,
      total: total,
      fraction: _webtoonFraction.clamp(0.0, 1.0)
    );
  }

  /// One page image, shared by both modes. Local (downloaded) pages
  /// render from the file on disk; remote pages go through ScrapedImage.
  /// The page itself is a [ReaderPageImage]: a reserved slot that
  /// starts at the 2:3 placeholder aspect and resizes once to the
  /// page's true aspect when its first frame decodes, so consecutive
  /// pages render at a uniform full width (see [ReaderPageImage]).
  Widget _pageImage(ChapterPages data, int i, {required bool paged}) {
    final page = data.pages[i];
    final url = page.sourceUrl;
    if (url.isEmpty) {
      // Streaming hole (v1.7.1): the crawl has not resolved this
      // page yet. A reserved slot in the page's true position — the
      // same size as a loaded page's placeholder — so the list never
      // shifts when the URL arrives and the slot remounts as the
      // image. While the crawl is still running the slot says
      // "Still loading" (nothing failed, the page is simply still on
      // its way); once the crawl has ENDED with the page still
      // missing it is a failed page with Retry (v1.7.5 — see
      // [_failedHolePages]).
      return _holeSlot(
        i + 1,
        paged: paged,
        failed: _failedHolePages.contains(i + 1),
        onRetry: _retryMissingPages,
      );
    }
    final ImageProvider imageProvider =
        _isLocalPage(url) ? FileImage(File(url)) : ScrapedImageProvider(url);
    final pageImage = ReaderPageImage(
      // The retry count is part of the key: bumping it remounts the
      // page (fresh state, fresh image resolution) so a per-page
      // retry re-fetches just this page instead of reloading the
      // chapter. The count is 0 (and the key stable) until a retry.
      key: ValueKey('reader-page-$i-${_pageRetryCount[i] ?? 0}'),
      imageProvider: imageProvider,
      pageNumber: i + 1,
      paged: paged,
      fit: paged ? _pagedBoxFit() : BoxFit.contain,
      onLoaded: () => _onPageLoaded(i),
      onRetry: () => _retryPage(i),
      // v1.6.2: a failed slot is recorded so the background loader
      // can remount it when the page's bytes arrive.
      onError: () => _failedPageSlots.add(i),
      // v1.7.0: a stalled slot is recorded the same way, so the
      // loader can heal it without waiting for the provider's own
      // attempts to give up first.
      onStalled: () => _stalledPageSlots.add(i),
      // v1.7.4: the true aspect anchors the scroll — when this
      // page resizes above the viewport, the reader moves the
      // offset by the same delta so the page being read stays put.
      onAspectKnown: (aspect) => _onPageAspectKnown(i, aspect),
    );
    return pageImage;
  }

  /// Reserved slot for a page the crawl has not resolved yet
  /// (v1.7.1 streaming hole): the same reserved box a loaded page
  /// uses — full viewport in paged mode, the 2:3 placeholder aspect
  /// in webtoon mode — with a shimmer and a plain "still loading"
  /// note. The slot's key is the page index, so when the URL
  /// arrives the slot is replaced by the image in place, with no
  /// layout shift for the pages around it.
  ///
  /// FAILED hole (v1.7.5): when [failed] is true the crawl has
  /// already ENDED with this page still missing — it is not loading
  /// anymore, it failed. The slot shows the same reserved box with
  /// a "couldn't load" tile and a Retry button instead of an endless
  /// shimmer: Retry re-runs the crawl for the missing pages (see
  /// [_retryMissingPages]). The tile is the same shape as the image
  /// error tile, so swapping between them never shifts layout.
  Widget _holeSlot(int pageNumber,
      {required bool paged, bool failed = false, VoidCallback? onRetry}) {
    if (failed) {
      final content = Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: GlassPanel(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.broken_image_outlined,
                    color: XcomixTheme.dimText, size: 40),
                const SizedBox(height: 12),
                Text('Page $pageNumber couldn\'t load',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                        color: XcomixTheme.titleText,
                        fontWeight: FontWeight.w600)),
                const SizedBox(height: 6),
                const Text(
                    'The chapter finished loading, but this page '
                    'never arrived.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: XcomixTheme.dimText, fontSize: 13)),
                const SizedBox(height: 16),
                NeonButton(
                  label: 'Retry page',
                  onPressed: onRetry,
                ),
              ],
            ),
          ),
        ),
      );
      if (paged) return SizedBox.expand(child: content);
      return AspectRatio(
        aspectRatio: kReaderPageAspectRatio,
        child: content,
      );
    }
    final content = Stack(
      children: [
        const ShimmerBox(
          width: double.infinity,
          height: double.infinity,
          radius: 0,
        ),
        Center(
          child: Text(
            'Page $pageNumber · Still loading',
            style: const TextStyle(
              color: XcomixTheme.dimText,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
    if (paged) return SizedBox.expand(child: content);
    return AspectRatio(
      aspectRatio: kReaderPageAspectRatio,
      child: content,
    );
  }

  Widget _webtoonEndCard(ChapterPages data) {
    final adult = context.read<AppStore>().adult;
    final accent = XcomixTheme.modePrimary(adult);
    final isLightBg = _background == 'white';
    final textColor = isLightBg ? const Color(0xFF1A1C24) : XcomixTheme.text;
    final dimColor =
        isLightBg ? const Color(0xFF565B6E) : XcomixTheme.dimText;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 28, 20, 120),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Divider(color: dimColor.withOpacity(0.35)),
          const SizedBox(height: 18),
          Text(
            'Finished ${_chapterTitle(data)}',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: dimColor,
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 14),
          if (data.nextChapterId != null)
            FilledButton.icon(
              onPressed: () => _goToChapter(data.nextChapterId),
              style: FilledButton.styleFrom(
                backgroundColor: accent,
                foregroundColor: const Color(0xFF0C0E1D),
                minimumSize: const Size(0, 52),
              ),
              icon: const Icon(Icons.arrow_forward),
              label: const Text('Next chapter',
                  style: TextStyle(fontWeight: FontWeight.w800)),
            )
          else
            Text(
              'You are at the latest chapter.',
              textAlign: TextAlign.center,
              style: TextStyle(color: dimColor, fontSize: 13.5),
            ),
          if (data.prevChapterId != null) ...[
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: () => _goToChapter(data.prevChapterId),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(0, 50),
                foregroundColor: textColor,
                side: BorderSide(color: dimColor.withOpacity(0.5)),
              ),
              icon: const Icon(Icons.arrow_back),
              label: const Text('Previous chapter'),
            ),
          ],
          const SizedBox(height: 6),
          TextButton.icon(
            onPressed: _openSeries,
            style: TextButton.styleFrom(
              minimumSize: const Size(0, 48),
              foregroundColor: textColor,
            ),
            icon: const Icon(Icons.menu_book_outlined),
            label: const Text('View series'),
          ),
        ],
      ),
    );
  }

  Widget _buildWebtoonReader(ChapterPages data) {
    return Stack(
      children: [
        // Pinch-to-zoom + pan (v1.8.3): the whole viewport
        // transforms. While zoomed the list locks so one finger
        // pans the zoomed page; at 1x scrolling is untouched.
        // Double-tap toggles 2.5x around the tap point.
        InteractiveViewer(
          key: _webtoonViewKey,
          transformationController: _webtoonZoom,
          minScale: ReaderZoom.minScale,
          maxScale: ReaderZoom.maxScale,
          panEnabled: _webtoonZoomed,
          scaleEnabled: true,
          boundaryMargin: EdgeInsets.zero,
          child: ListView.builder(
            controller: _scroll,
            physics: _webtoonZoomed
                ? const NeverScrollableScrollPhysics()
                : null,
            // Wide cache extent (v1.3.2): pages are tall, so the default
            // 250px look-ahead builds almost nothing in advance — the
            // next pages start decoding before the user reaches them.
            cacheExtent: 1200,
            padding: EdgeInsets.zero,
            itemCount: data.pages.length + 1,
            itemBuilder: (_, i) {
              if (i == data.pages.length) {
                return _webtoonEndCard(data);
              }
              // Double-tap zoom only once the page has loaded: on a
              // loading/stall tile the double-tap recognizer would
              // hold the tile's Retry tap hostage in the gesture
              // arena (v1.8.3 regression caught by reader_deadline).
              final loaded = _loadedPageIndices.contains(i);
              return GestureDetector(
                onTap: () => _setUiHidden(!_uiHidden),
                onDoubleTapDown: loaded
                    ? (details) =>
                        _doubleTapPoint = details.globalPosition
                    : null,
                onDoubleTap: !loaded
                    ? null
                    : () {
                  final point = _doubleTapPoint;
                  if (point == null) return;
                  _doubleTapZoom(
                    _webtoonZoom,
                    point,
                    MediaQuery.sizeOf(context),
                    viewKey: _webtoonViewKey,
                  );
                },
                child: Padding(
                  // Webtoon page gap (v1.8.3): spacing below every
                  // page except the last; the scroll-anchor model
                  // (_pageTopOffset) counts the same gap.
                  padding: EdgeInsets.only(
                      bottom: i == data.pages.length - 1 ? 0 : _pageGap),
                  child: _pageImage(data, i, paged: false),
                ),
              );
            },
          ),
        ),
        // Edge tap zones for prev/next chapter (opt-in so accidental
        // side taps while scrolling never jump whole chapters).
        if (_edgeTapChapterNav && !_uiHidden && !_webtoonZoomed) ...[
          Positioned(
            left: 0,
            top: 0,
            bottom: 0,
            width: 44,
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: () => _goToChapter(data.prevChapterId),
              child: Container(color: Colors.transparent),
            ),
          ),
          Positioned(
            right: 0,
            top: 0,
            bottom: 0,
            width: 44,
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: () => _goToChapter(data.nextChapterId),
              child: Container(color: Colors.transparent),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildPagedReader(ChapterPages data) {
    final controller = _pageController;
    if (controller == null) {
      return const ShimmerBox(
          width: double.infinity, height: double.infinity, radius: 0);
    }
    final isRtl = _readingDirection == 'rtl';
    final bgColor = ReaderSettings.backgroundColor(_background);
    return PageView.builder(
      controller: controller,
      reverse: isRtl,
      // While the current page is zoomed, paging locks so one
      // finger pans the page instead of swiping chapters (v1.8.3).
      physics: _pagedZoomed
          ? const NeverScrollableScrollPhysics()
          : null,
      itemCount: data.pages.length,
      onPageChanged: _onPageChanged,
      itemBuilder: (_, i) {
        final zoom = _pagedZoomFor(i);
        final loaded = _loadedPageIndices.contains(i);
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onDoubleTapDown: loaded
              ? (details) => _doubleTapPoint = details.globalPosition
              : null,
          onDoubleTap: !loaded
              ? null
              : () {
                  final point = _doubleTapPoint;
                  if (point == null) return;
                  _doubleTapZoom(zoom, point, MediaQuery.sizeOf(context));
                },
          onTapUp: (details) {
            final width = MediaQuery.of(context).size.width;
            final dx = details.localPosition.dx;
            if (_uiHidden) {
              _setUiHidden(false);
              return;
            }
            // Zoomed: edge taps pan/inspect, they never turn the
            // page. Centre tap still toggles the chrome.
            if (_pagedZoomed) {
              _setUiHidden(true);
              return;
            }
            if (dx < width * 0.25) {
              _goToPage(isRtl ? _pageIndex + 1 : _pageIndex - 1);
            } else if (dx > width * 0.75) {
              _goToPage(isRtl ? _pageIndex - 1 : _pageIndex + 1);
            } else {
              _setUiHidden(true);
            }
          },
          child: Container(
            color: bgColor,
            child: InteractiveViewer(
              transformationController: zoom,
              minScale: ReaderZoom.minScale,
              maxScale: ReaderZoom.maxScale,
              panEnabled: _pagedZoomed && i == _pageIndex,
              scaleEnabled: true,
              boundaryMargin: EdgeInsets.zero,
              child: _pageImage(data, i, paged: true),
            ),
          ),
        );
      },
    );
  }
}

class _MangaChapterPickerSheet extends StatefulWidget {
  final String mangaTitle;
  final List<Chapter> chapters;
  final String currentChapterId;
  final Color accent;
  final VoidCallback onViewSeries;
  final ValueChanged<Chapter> onSelect;

  const _MangaChapterPickerSheet({
    required this.mangaTitle,
    required this.chapters,
    required this.currentChapterId,
    required this.accent,
    required this.onViewSeries,
    required this.onSelect,
  });

  @override
  State<_MangaChapterPickerSheet> createState() =>
      _MangaChapterPickerSheetState();
}

class _MangaChapterPickerSheetState extends State<_MangaChapterPickerSheet> {
  static const _tileExtent = 52.0;
  final TextEditingController _search = TextEditingController();
  String _query = '';
  bool _newestFirst = true;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  List<Chapter> _visible() {
    final base = _newestFirst
        ? widget.chapters.reversed.toList()
        : widget.chapters;
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return base;
    return base
        .where((c) =>
            c.title.toLowerCase().contains(q) ||
            c.number.toLowerCase().contains(q))
        .toList();
  }

  void _jumpToCurrent(ScrollController sc, List<Chapter> list) {
    final idx = list.indexWhere((c) => c.id == widget.currentChapterId);
    if (idx < 0 || !sc.hasClients) return;
    final target = ((idx - 3).clamp(0, list.length) * _tileExtent)
        .clamp(0.0, sc.position.maxScrollExtent);
    sc.animateTo(target,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic);
  }

  @override
  Widget build(BuildContext context) {
    final visible = _visible();
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.72,
      builder: (_, sc) => Column(
        children: [
          const SizedBox(height: 12),
          Container(
            width: 40,
            height: 4,
            decoration: BoxDecoration(
              color: Colors.white.withOpacity(0.25),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 10, 8, 4),
            child: Row(
              children: [
                const Text('Chapters', style: XcomixTheme.titleMedium),
                const Spacer(),
                Text('${visible.length}/${widget.chapters.length}',
                    style: const TextStyle(
                        color: XcomixTheme.dimText, fontSize: 12.5)),
                IconButton(
                  tooltip: 'Jump to current chapter',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.my_location, size: 19),
                  onPressed: () => _jumpToCurrent(sc, visible),
                ),
                IconButton(
                  tooltip: _newestFirst
                      ? 'Sort oldest first'
                      : 'Sort newest first',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(
                    _newestFirst ? Icons.south : Icons.north,
                    size: 19,
                  ),
                  onPressed: () =>
                      setState(() => _newestFirst = !_newestFirst),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
            child: TextField(
              controller: _search,
              onChanged: (v) => setState(() => _query = v),
              decoration: InputDecoration(
                isDense: true,
                hintText: 'Search chapters…',
                prefixIcon: const Icon(Icons.search, size: 18),
                suffixIcon: _query.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.clear, size: 17),
                        onPressed: () {
                          _search.clear();
                          setState(() => _query = '');
                        },
                      )
                    : null,
                filled: true,
                fillColor: Colors.white.withOpacity(0.05),
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide:
                      const BorderSide(color: XcomixTheme.glassBorder),
                ),
              ),
            ),
          ),
          // Series link: the manga title + a labeled button back to
          // the series page. Same destination as the top-bar button.
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 14, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    widget.mangaTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        color: XcomixTheme.titleText,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700),
                  ),
                ),
                TextButton.icon(
                  onPressed: widget.onViewSeries,
                  icon: Icon(Icons.menu_book, size: 17, color: widget.accent),
                  label: const Text(
                    'View series',
                    style: TextStyle(
                        color: XcomixTheme.titleText,
                        fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: visible.isEmpty
                ? Center(
                    child: Text(
                      'No chapters match "$_query".',
                      style: const TextStyle(color: XcomixTheme.dimText),
                    ),
                  )
                : ListView.builder(
                    controller: sc,
                    itemExtent: _tileExtent,
                    itemCount: visible.length,
                    itemBuilder: (_, i) {
                      final c = visible[i];
                      final selected = c.id == widget.currentChapterId;
                      return ListTile(
                        selected: selected,
                        title: Text(
                            c.title.isNotEmpty
                                ? c.title
                                : 'Chapter ${c.number}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                color: selected
                                    ? widget.accent
                                    : XcomixTheme.text,
                                fontWeight: selected
                                    ? FontWeight.w700
                                    : FontWeight.w600)),
                        trailing: selected
                            ? Icon(Icons.check, color: widget.accent)
                            : null,
                        onTap: () => widget.onSelect(c),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

/// Reserved page-slot aspect ratio (webtoon mode): width / height of a
/// typical manga page (2:3). This is only the PLACEHOLDER aspect — the
/// slot reserves it before the image decodes, then resizes once to the
/// image's true aspect ([ReaderPageImage]). The catalog carries no
/// per-page dimensions ([ReaderPage] is just pageNumber + sourceUrl),
/// so the true aspect is unknowable until the image decodes.
const double kReaderPageAspectRatio = 2 / 3;

/// Height a webtoon page slot reserves at [width] before its image
/// loads: width / [kReaderPageAspectRatio] (390 -> 585 on a phone).
double readerPagePlaceholderHeight(double width) =>
    width / kReaderPageAspectRatio;

/// One reader page inside a reserved slot, shared by both reading
/// modes.
///
/// ROOT CAUSE of "images popping out of nowhere, appear in serial not
/// between jumps" (user report, 2026-11-09): the old `_pageImage`
/// rendered a bare [Image] with no reserved height in webtoon mode
/// (`height: null`, `BoxFit.fitWidth`), and its `loadingBuilder`
/// treated `progress == null` as "loaded". Per the framework docs
/// `loadingProgress` is null BOTH before any bytes arrive AND once the
/// image is fully loaded — and [ScrapedImageProvider] / [FileImage]
/// (both [MultiFrameImageStreamCompleter]-based) never emit chunk
/// events, so the progress was never non-null and the 420px shimmer
/// branch was dead code. Every page therefore started at 0px tall and
/// jumped to its natural height (width x true aspect, different per
/// page) at its own decode time; decode latency varies per page, so a
/// later page could appear while an earlier one was still 0px, and
/// every growth shoved all pages below it — and the scroll offset —
/// down. The error tile (300px) was a third, different height, so a
/// failure shifted layout too.
///
/// The v1.4.2 fix, all inside this widget (fetching is untouched —
/// the same [ScrapedImageProvider] / [FileImage] goes in):
/// - Webtoon: the slot is an [AspectRatio] sized from the first frame.
///   Paged: the slot is the full viewport ([SizedBox.expand]) — paged
///   never had a height jump, but it showed a blank page while loading
///   for the same loadingBuilder reason, so it gets the same treatment.
/// - Loading state is decided by [Image.frameBuilder] (`frame == null`
///   means no frame yet — unambiguous, unlike `loadingBuilder`'s
///   null progress), and the shimmer fills the whole reserved box.
/// - The error tile is centered inside the same box, so a failure
///   never changes the slot's size either. Pages therefore occupy
///   their serial positions (1, 2, 3, ...) from the first frame and
///   fill in place.
///
/// v1.4.3 — uniform full width (user report, 2026-11-09: "chapter
/// images are not perfect fit, some manga showing same Thumbnail"
/// — the fit half: consecutive pages rendered at different widths).
/// The v1.4.2 slot kept a FIXED 2:3 aspect and letterboxed the image
/// inside it ([BoxFit.contain]): a page taller than 2:3 rendered
/// narrower with black bars on both sides, a wider page rendered
/// full-width — the slot was uniform but the rendered images were
/// not, exactly the jagged look in the report. The slot now learns
/// the image's true aspect from its first decoded frame (an
/// [ImageStreamListener] on the same provider — the image cache
/// dedupes it, so this costs no second fetch) and resizes ONCE to
/// it. [BoxFit.contain] inside an exactly-matching box paints
/// full-bleed, so every rendered page spans the full width with no
/// letterbox bars, whatever its aspect.
///
/// Trade-off, stated plainly: uniform width wins over zero jump. A
/// page whose true aspect differs from 2:3 changes height once, when
/// its first frame decodes, which shifts the pages below it by the
/// height delta. Three things keep that shift small and almost always
/// invisible: (1) it happens exactly once per page, never again;
/// (2) the reader precaches 6 pages ahead, so by the time the user
/// scrolls to a page its size is usually already final — the resize
/// happens off-screen below the viewport, where it moves nothing the
/// user sees; (3) pages above the viewport have already decoded, so
/// they never resize late under the page being read.
///
/// v1.7.4 — the "almost always invisible" claim did not hold on a
/// ~1 KB/s connection (user report, 2026-12-03: "in middle of the
/// reading it suddenly goes up to old pages"): the precache cannot
/// outrun the scroll when each page takes minutes to decode, so
/// pages above the viewport resize LONG after the user scrolled past
/// them, and a tall page growing there shoves the page being read
/// down out of view. The resize itself stays (uniform width is the
/// look the user asked for); the reader now compensates it — when a
/// page above the viewport learns its true aspect (the onAspectKnown
/// hook), the scroll offset moves by the same height delta, so the
/// viewport keeps showing the same content. What can still be seen
/// is a page below the fold growing/shrinking once while the user
/// scrolls fast past undecoded pages — a single deterministic step
/// to the true size, never the old out-of-order pop-in.
/// v1.4.4 — visible progress on slow connections (user report,
/// 2026-11-09: "Page 11 failed to load" at 0.90 KB/s). The fetch
/// behind the provider is now streamed with a stall budget instead
/// of one 20 s timeout on the whole body, and the provider forwards
/// real chunk events — this widget listens to them ([_onChunk]) and
/// shows a progress pill (bar + percent + KB) over the shimmer
/// while the page trickles in, so "loading slowly" no longer reads
/// as "stuck". The slot, aspect resize and error tile are
/// unchanged: a failed page still holds its reserved size with
/// "Retry page", and a loaded page still resizes once to its true
/// aspect.
/// [onLoaded] fires once, when the first frame arrives (drives the
/// reader's precache-ahead); [onRetry] backs the error tile's button
/// and retries just that page — the whole-chapter reload is the top
/// bar's refresh button, not this tile.
class ReaderPageImage extends StatefulWidget {
  final ImageProvider imageProvider;
  final int pageNumber; // 1-based, shown on the error tile only.
  final bool paged;
  final BoxFit fit;
  final VoidCallback? onLoaded;
  final VoidCallback? onRetry;

  /// Fired (once per failed load) when the page's image fails to
  /// resolve (v1.6.2): the reader records the slot as failed so the
  /// background loader can remount it when the page's bytes arrive
  /// — the page then appears without a manual retry tap. The manual
  /// "Retry page" tile stays as a fallback.
  final VoidCallback? onError;

  /// Fired (once per stall) when the stall deadline trips (v1.7.0):
  /// the reader records the slot as stalled so the background
  /// loader can remount it when the page's bytes arrive, instead of
  /// waiting for the provider's own attempts to error first. The
  /// tile's manual Retry stays as a fallback.
  final VoidCallback? onStalled;

  /// Fired (once per aspect learn) when the page's first frame
  /// decodes and its true aspect is known (v1.7.4): the reader uses
  /// it to anchor the scroll (see the reader's [_onPageAspectKnown])
  /// so a page resizing above the viewport never moves the page
  /// being read. Post-frame, like [onError]/[onStalled] — a stream
  /// callback must never setState synchronously on the parent.
  final ValueChanged<double>? onAspectKnown;

  /// Per-page "still loading" deadline (v1.4.7 audit F-5): how long a
  /// page may go with no frame AND no newly received bytes before
  /// the slot offers a "taking too long — Retry page" tile instead.
  /// 30s matches the image fetcher's own connect budget: a live
  /// connection delivers its first chunk well inside it, and the
  /// fetcher's own comment says a 60s gap with no bytes means the
  /// connection is dead, not slow — so a page with no bytes at 30s
  /// is not going to recover on its own. Once the first chunk lands
  /// the live progress pill takes over, and the timer is RE-ARMED on
  /// every chunk (v1.4.8): a slow trickle keeps getting a fresh
  /// budget with every chunk and never trips the tile, while a
  /// download that stops mid-page trips it 30s after its last byte
  /// instead of showing a frozen progress pill with no Retry until
  /// the provider gives up minutes later. Without this the slot
  /// depended entirely on the provider erroring — and the provider
  /// retries 3 attempts (30s connect / 60s stall each) plus a host
  /// fallback, so a stalled host read as "loading" for minutes with
  /// no progress and no retry. Test hook: pass a short duration in
  /// tests; production always uses 30s.
  final Duration stallUiTimeout;

  const ReaderPageImage({
    super.key,
    required this.imageProvider,
    required this.pageNumber,
    required this.paged,
    this.fit = BoxFit.contain,
    this.onLoaded,
    this.onRetry,
    this.onError,
    this.onStalled,
    this.onAspectKnown,
    this.stallUiTimeout = const Duration(seconds: 30),
  });

  @override
  State<ReaderPageImage> createState() => _ReaderPageImageState();
}

class _ReaderPageImageState extends State<ReaderPageImage> {
  bool _loadNotified = false;

  /// True once the stall deadline fired with no frame and no bytes
  /// for [stallUiTimeout]: the slot shows the "taking too long" tile
  /// (with Retry) instead of the bare shimmer. Reset on a new
  /// provider (a retry remount included); cleared automatically if
  /// the frame eventually arrives (the frameBuilder's frame != null
  /// branch wins).
  bool _stalled = false;
  Timer? _stallTimer;

  /// True aspect (width / height) of the decoded image, once known.
  /// Null until the first frame arrives — the slot reserves
  /// [kReaderPageAspectRatio] until then, then resizes once to this.
  double? _trueAspect;
  ImageStream? _aspectStream;
  ImageStreamListener? _aspectListener;

  /// Live download progress (v1.4.4): bytes received / expected
  /// total for the page currently loading, from the provider's
  /// chunk events. [_downloadPercent] is -1 while no progress info
  /// has arrived (local pages and already-cached pages never emit
  /// chunk events, so they keep the plain shimmer). Reset whenever
  /// the provider changes (a retry remount included).
  int _downloadReceived = 0;
  int? _downloadTotal;
  int _downloadPercent = -1;

  @override
  void initState() {
    super.initState();
    _resolveAspect();
    _startStallTimer();
  }

  @override
  void didUpdateWidget(ReaderPageImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.imageProvider != widget.imageProvider) {
      _loadNotified = false;
      _trueAspect = null;
      _downloadReceived = 0;
      _downloadTotal = null;
      _downloadPercent = -1;
      _stalled = false;
      _resolveAspect();
      _startStallTimer();
    }
  }

  @override
  void dispose() {
    _stallTimer?.cancel();
    _removeAspectListener();
    super.dispose();
  }

  /// Arm the "still loading" deadline (see [ReaderPageImage.stallUiTimeout]).
  /// A page that is already loaded never arms it. The timer is
  /// RE-ARMED on every chunk (see [_onChunk]): it is a NO-PROGRESS
  /// deadline, not a wall-clock one — a page trickling in at
  /// 0.5 KB/s gets a fresh budget with every chunk and never trips
  /// it, while a download that stops mid-page trips it 30s after its
  /// last byte.
  void _startStallTimer() {
    _stallTimer?.cancel();
    if (_trueAspect != null) return;
    _stallTimer = Timer(widget.stallUiTimeout, () {
      if (!mounted || _trueAspect != null || _stalled) return;
      // v1.7.0: report the stall to the reader (post-frame — a
      // timer callback must never setState synchronously on the
      // parent) so the background loader can remount this slot
      // when the page's bytes arrive.
      final hook = widget.onStalled;
      if (hook != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) => hook());
      }
      setState(() => _stalled = true);
    });
  }

  void _cancelStallTimer() {
    _stallTimer?.cancel();
    _stallTimer = null;
  }

  void _removeAspectListener() {
    final stream = _aspectStream;
    final listener = _aspectListener;
    if (stream != null && listener != null) {
      stream.removeListener(listener);
    }
    _aspectStream = null;
    _aspectListener = null;
  }

  /// Learn the image's true aspect from its first decoded frame, so
  /// the slot can be sized to it (see the class doc). The [Image]
  /// widget resolves the same provider independently for painting;
  /// the image cache dedupes the two resolutions, so this costs no
  /// second fetch. The listener stays attached for the widget's life
  /// (a provider's aspect never changes); errors keep the placeholder
  /// aspect, so a failed page holds its reserved size.
  void _resolveAspect() {
    _removeAspectListener();
    final stream = widget.imageProvider.resolve(ImageConfiguration.empty);
    // onChunk is the v1.4.4 progress feed: the same provider the
    // Image widget paints also reports its download here, so the
    // slot can show live progress while the frame is still coming.
    // (The image cache dedupes the two resolutions, so this costs
    // no second fetch.)
    final listener = ImageStreamListener(
      _onFirstFrame,
      onChunk: _onChunk,
      // v1.6.2: report the failure to the reader (post-frame — a
      // stream callback must never setState synchronously). The error
      // tile itself is still the Image widget's errorBuilder below.
      onError: (_, __) {
        final hook = widget.onError;
        if (hook != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) => hook());
        }
      },
    );
    _aspectStream = stream;
    _aspectListener = listener;
    stream.addListener(listener);
  }

  void _onFirstFrame(ImageInfo info, bool synchronousCall) {
    final aspect = info.image.width / info.image.height;
    _cancelStallTimer();
    if (!mounted || aspect == _trueAspect) return;
    setState(() => _trueAspect = aspect);
    // v1.7.4: tell the reader the true aspect (post-frame — a
    // stream callback must never setState synchronously on the
    // parent) so it can anchor the scroll if this page sits above
    // the viewport.
    final hook = widget.onAspectKnown;
    if (hook != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) hook(aspect);
      });
    }
  }

  /// One download-progress event for this page: update the
  /// progress pill, throttled so chunk events (which can arrive
  /// per TCP segment) do not rebuild the slot dozens of times a
  /// second — only a new whole percent, or (total unknown) every
  /// 8 KB, moves the display.
  void _onChunk(ImageChunkEvent event) {
    if (!mounted) return;
    final total = event.expectedTotalBytes;
    final received = event.cumulativeBytesLoaded;
    // Bytes are flowing: the progress pill below takes over, and the
    // stall deadline is RE-ARMED from this chunk (v1.4.8) — a
    // download that stops mid-page must still trip the tile 30s
    // after its last byte, instead of showing a frozen pill with no
    // Retry until the fetcher gives up minutes later. A download
    // that just finished (all bytes in, decode imminent) needs no
    // deadline anymore — the frame or the error tile follows at once.
    if (total != null && total > 0 && received >= total) {
      _cancelStallTimer();
    } else {
      _startStallTimer();
    }
    final percent = total != null && total > 0 ? received * 100 ~/ total : -1;
    if (percent >= 0) {
      if (percent == _downloadPercent) return;
    } else if (_downloadReceived != 0 && received - _downloadReceived < 8192) {
      return;
    }
    setState(() {
      _downloadReceived = received;
      _downloadTotal = total;
      _downloadPercent = percent;
    });
  }

  void _notifyLoadedOnce() {
    if (_loadNotified) return;
    _loadNotified = true;
    final onLoaded = widget.onLoaded;
    if (onLoaded != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => onLoaded());
    }
  }

  /// Progress pill shown over the shimmer while a page downloads:
  /// a determinate bar + percent when the total is known, an
  /// indeterminate bar + byte count when it is not (chunked
  /// responses carry no Content-Length).
  Widget _downloadProgressPill() {
    final percent = _downloadPercent;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      decoration: BoxDecoration(
        color: Colors.black.withOpacity(0.6),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 160,
            child: LinearProgressIndicator(
              value: percent >= 0 ? percent / 100 : null,
              backgroundColor: Colors.white.withOpacity(0.2),
              valueColor: const AlwaysStoppedAnimation<Color>(Colors.white),
              minHeight: 4,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            _downloadLabel,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  String get _downloadLabel {
    final received = _formatKb(_downloadReceived);
    final total = _downloadTotal;
    if (total != null && total > 0 && _downloadPercent >= 0) {
      return 'Downloading… $_downloadPercent% · $received of ${_formatKb(total)}';
    }
    return 'Downloading… $received';
  }

  static String _formatKb(int bytes) {
    final kb = bytes / 1024;
    return kb < 10 ? '${kb.toStringAsFixed(1)} KB' : '${kb.round()} KB';
  }

  /// "Still loading" tile (F-5): the stall deadline fired with no
  /// frame and no newly received bytes for [stallUiTimeout], so the
  /// page is not visibly progressing. Same reserved box as the
  /// shimmer/error tile, so swapping it in never shifts layout.
  /// Retry remounts just this page (the reader's per-page retry);
  /// doing nothing leaves the underlying fetch running — a late
  /// frame still replaces this tile.
  Widget _stallTile() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: GlassPanel(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.hourglass_empty,
                  color: XcomixTheme.dimText, size: 40),
              const SizedBox(height: 12),
              Text('Page ${widget.pageNumber} is taking too long',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      color: XcomixTheme.titleText,
                      fontWeight: FontWeight.w600)),
              const SizedBox(height: 6),
              // The tile fires on NO PROGRESS, not only on zero bytes
              // (v1.4.8): say which one it is, so a stalled download
              // is not described as "nothing arrived".
              Text(
                  _downloadReceived > 0
                      ? 'The download has stalled.'
                      : 'No part of the page has arrived yet.',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      color: XcomixTheme.dimText, fontSize: 13)),
              const SizedBox(height: 16),
              NeonButton(
                label: 'Retry page',
                onPressed: widget.onRetry,
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final image = Image(
      image: widget.imageProvider,
      // Contain by default (webtoon always uses contain so images stay
      // inside their reserved box without layout shift); paged mode
      // can opt into fitWidth or fitHeight.
      fit: widget.paged ? widget.fit : BoxFit.contain,
      width: double.infinity,
      height: double.infinity,
      gaplessPlayback: true,
      // frameBuilder, not loadingBuilder: `frame == null` unambiguously
      // means "no frame yet". loadingBuilder's progress is null both
      // before any bytes arrive and after load, which is what made the
      // old code return an empty 0px image while loading.
      frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
        if (frame != null) {
          _notifyLoadedOnce();
          return child;
        }
        // No frame yet and the stall deadline fired with no progress
        // (zero bytes, or no new bytes for the whole budget — v1.4.8):
        // say so and offer the retry instead of the bare shimmer
        // (F-5). The Image widget stays mounted underneath, so a
        // late frame still paints and a provider error still shows
        // the error tile.
        if (_stalled) return _stallTile();
        // No frame yet: shimmer + (when a download is actually in
        // flight) live progress, so a page trickling in at ~1 KB/s
        // reads as "loading, 42%" instead of a dead shimmer — the
        // user can tell the page is coming, just slowly. Before
        // the first chunk arrives (or for local/cached pages,
        // which never emit chunk events) it is the plain shimmer.
        if (_downloadReceived <= 0) {
          return const ShimmerBox(
            width: double.infinity,
            height: double.infinity,
            radius: 0,
          );
        }
        return Stack(
          children: [
            const ShimmerBox(
              width: double.infinity,
              height: double.infinity,
              radius: 0,
            ),
            Center(child: _downloadProgressPill()),
          ],
        );
      },
      // Same reserved box as loading/loaded: a failure must not shift
      // layout either (the old error tile was 300px vs the 420px
      // shimmer vs the natural image height).
      errorBuilder: (_, __, ___) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: GlassPanel(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.broken_image_outlined,
                    color: XcomixTheme.dimText, size: 40),
                const SizedBox(height: 12),
                Text('Page ${widget.pageNumber} failed to load',
                    style: const TextStyle(
                        color: XcomixTheme.titleText,
                        fontWeight: FontWeight.w600)),
                const SizedBox(height: 16),
                NeonButton(
                  // Per-page retry (v1.4.3): this retries just this
                  // page — the whole-chapter reload lives on the top
                  // bar's refresh button.
                  label: 'Retry page',
                  onPressed: widget.onRetry,
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (widget.paged) {
      // Full-viewport reservation: the page already filled the screen,
      // the fix here is the shimmer filling it from frame one.
      // Paged keeps BoxFit.contain (one page per screen — fit the
      // whole page in the viewport, never crop it). The true-aspect
      // resize is webtoon-only: it is what makes consecutive pages
      // share one full width.
      return SizedBox.expand(child: image);
    }
    // Webtoon: reserve 2:3 until the first frame decodes, then resize
    // once to the true aspect — BoxFit.contain inside an
    // exactly-matching box paints full-bleed, so every page renders
    // at the full width with no letterbox bars.
    return AspectRatio(
      aspectRatio: _trueAspect ?? kReaderPageAspectRatio,
      child: image,
    );
  }
}

/// Estimate the current page (1-based) from webtoon scroll progress:
/// the scroll fraction through the chapter mapped onto the page count.
/// An estimate (page heights vary), but it tracks reading progress
/// honestly — it never shows a wrong chapter, only the count in the
/// progress row.
int webtoonPageFromFraction(double fraction, int total) {
  if (total <= 0) return 1;
  final page = (fraction.clamp(0.0, 1.0) * total).floor() + 1;
  return page.clamp(1, total);
}

/// The reader bottom bar's progress row (v1.4.1, shared by paged and
/// webtoon modes): a solid progress bar with a knob at the leading
/// edge, and the page count as plain solid text — "3 / 165".
///
/// No gradient, no pill, no badge anywhere: the old gradient
/// "Page 3 / 165" pill looked cheap, and the 3px gradient track's
/// 2% fill read as a broken sliver. The knob is always visible, even
/// at 2%, so low progress reads as a real indicator. The fill is one
/// solid mode-aware accent color (passed in as [fillColor]); the
/// track is white 14% and the count is solid near-white.
class ReaderProgressRow extends StatelessWidget {
  final int current; // 1-based current page
  final int total;
  final double fraction; // 0..1
  final Color fillColor;
  final ValueChanged<double>? onSeek;

  const ReaderProgressRow({
    super.key,
    required this.current,
    required this.total,
    required this.fraction,
    required this.fillColor,
    this.onSeek,
  });

  @override
  Widget build(BuildContext context) {
    final f = fraction.clamp(0.0, 1.0);
    return Row(
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (_, constraints) {
              final width = constraints.maxWidth;
              final fillWidth = (f * width).clamp(0.0, width);
              // Knob center: pinned inside the track so it is visible
              // even at 0% (start) and 100% (end).
              final knobX = fillWidth.clamp(5.0, width - 5.0);
              final track = SizedBox(
                height: 18,
                child: Stack(
                  alignment: Alignment.centerLeft,
                  children: [
                    Container(
                      height: 6,
                      decoration: BoxDecoration(
                        color: Colors.white.withOpacity(0.14),
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                    if (fillWidth > 0)
                      Container(
                        width: fillWidth,
                        height: 6,
                        decoration: BoxDecoration(
                          color: fillColor,
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                    Positioned(
                      left: knobX - 5,
                      child: Container(
                        width: 10,
                        height: 10,
                        decoration: const BoxDecoration(
                          color: Colors.white,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                  ],
                ),
              );
              final seek = onSeek;
              if (seek == null || width <= 0) return track;
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapDown: (d) =>
                    seek((d.localPosition.dx / width).clamp(0.0, 1.0)),
                onHorizontalDragUpdate: (d) =>
                    seek((d.localPosition.dx / width).clamp(0.0, 1.0)),
                child: track,
              );
            },
          ),
        ),
        const SizedBox(width: 10),
        Text(
          '$current / $total',
          style: const TextStyle(
            color: XcomixTheme.titleText,
            fontSize: 13,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}

/// Background-load state for the reader bottom bar (v1.6.2,
/// count-then-load): "Loaded 4 / 6" in the same plain style as the
/// page count — dim, small, semibold, right-aligned under the
/// progress row. Shown only while pages are still arriving: hidden
/// at 0 (the chapter just opened) and at complete (nothing left to
/// say). Streaming (v1.7.1): the total GROWS while the crawl runs,
/// so [stillLoading] keeps the label visible even when every known
/// page is loaded — more pages are still on their way — and says so.
class ReaderLoadedLabel extends StatelessWidget {
  final int loaded;
  final int total;
  final bool stillLoading;

  const ReaderLoadedLabel({
    super.key,
    required this.loaded,
    required this.total,
    this.stillLoading = false,
  });

  /// Whether the label shows at all: only mid-load.
  bool get isVisible => loaded > 0 && (stillLoading || loaded < total);

  @override
  Widget build(BuildContext context) {
    if (!isVisible) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10),
      child: Align(
        alignment: Alignment.centerRight,
        child: Text(
          stillLoading
              ? 'Loaded $loaded / $total · still loading'
              : 'Loaded $loaded / $total',
          style: const TextStyle(
            color: XcomixTheme.dimText,
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}
