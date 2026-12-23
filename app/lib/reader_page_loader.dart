// Reader background page loader (v1.7.0, advanced loading system).
//
// The problem (user 2026-12-02): on his ~1 KB/s pipe a chapter's
// pages still arrived too slowly and some never arrived — the v1.6.2
// loader walked the chapter SEQUENTIALLY, one page at a time, from
// page 1, so one stalled fetch blocked the whole queue and the
// loader was far behind his scrolling by the time he reached the
// later pages. The visible page still went through its own widget +
// a 30 s no-progress stall tile with a manual Retry.
//
// The v1.7.0 loader fixes the scheduling half (the count half is the
// gallery crawl fix in lib/sources/common.dart, and the v1.7.0 crawl
// fix for unknown counts):
//
// 1. CONCURRENT: up to [maxConcurrent] fetches at once (default 3).
//    One stalled fetch never blocks the others — the scheduler fills
//    a freed slot from the queue at once. The fetcher's in-flight
//    dedup (v1.6.2) still guarantees one network fetch per URL, so
//    the loader never competes with the visible page's own download
//    for the same bytes; it shares the download.
// 2. POSITION-AWARE priority: the loader always works on the
//    highest-priority unfinished pages first — the current page,
//    then the pages ahead of the reading position by distance, then
//    the pages behind it (nearest first, for scroll-back). The
//    reader calls [setPosition] on every page change (paged
//    [_onPageChanged], webtoon scroll), and the next fetch picked
//    comes from the new order. A fetch already in flight is never
//    cancelled — its bytes are still useful, and cancelling would
//    waste the trickle already received.
// 3. NO LOST PAGES: every page in the resolved list is tracked
//    (pending / loading / loaded / failed-retriable / unloadable /
//    given-up). A failed page retries automatically with growing
//    backoff until it loads or the loader is stopped — the retry
//    budget is per page, not a global round, so one dead page can
//    never stall the rest. First attempts always outrank retries:
//    unseen pages come before re-attempts.
// 4. PRECACHE INTEGRATION: the reader's 6-ahead precache is
//    untouched; loader and precache share the fetcher's dedup, so no
//    URL is downloaded twice on the network. Pages already cached
//    (widget / precache / disk) complete the loader's fetch at once
//    from the scraper cache.
// 5. NEXT-CHAPTER WARM-UP: the reader starts a second loader for
//    the next chapter once the current chapter is fully loaded (see
//    [_ReaderScreenState._maybeStartNextChapterLoader]); it never
//    competes with unread pages of the current chapter.
//
// Honest limit: no client system makes a ~1 KB/s pipe faster. The
// win here is using the pipe properly — three useful fetches at
// once instead of one, the pages ahead of the reader first, and no
// wasted serialised time on a stalled fetch. Total load time for a
// chapter is still bounded by the connection.
//
// Only one page list is ever loaded: [stop] ends the run (no new
// fetch is started, a backoff wait in progress ends at once), and
// in-flight fetches finishing after a stop fire no callbacks — the
// reader has already moved on, and a stale onPageReady must never
// remount a slot of the new chapter.
import 'dart:async';
import 'dart:typed_data';

import 'package:xcomix/image_scraper.dart';

/// Fetches one page's image bytes. Defaults to the scraper (memory /
/// disk cache + network with retry + resume); tests inject a fake.
typedef PageLoaderFetch = Future<Uint8List> Function(String url);

class ReaderPageLoader {
  ReaderPageLoader({
    required this.urls,
    required this.isLocal,
    PageLoaderFetch? fetch,
    List<Duration>? backoffs,
    this.maxRounds,
    this.maxConcurrent = 3,
    this.urlsComplete = true,
    this.onProgress,
    this.onPageReady,
    this.onDone,
  })  : _fetch = fetch ?? _defaultFetch,
        _backoffs = backoffs ?? _defaultBackoffs;

  /// Page image URLs in reading order (index 0 = page 1).
  final List<String> urls;

  /// Whether the URL list is final. True for a fully resolved list
  /// (the default — every pre-v1.7.1 caller). The streaming reader
  /// (v1.7.1) passes false: the list grows as the crawl resolves
  /// pages, and calls [markUrlsComplete] when the crawl ends. Until
  /// then the loader never reports done — a growing list is never
  /// complete — so the next-chapter warm-up cannot fire early on a
  /// partial chapter.
  bool urlsComplete;

  /// True for pages already on disk (a downloaded chapter): they
  /// count as loaded without any fetch.
  final bool Function(String url) isLocal;

  /// Maximum retry rounds per page (retries after the first
  /// attempt). Null (production) means a failed page keeps retrying
  /// until it loads or [stop] is called; tests set a number so a
  /// run with a permanently dead page terminates.
  final int? maxRounds;

  /// Maximum fetches in flight at once. Default 3: enough that one
  /// stalled fetch cannot block the queue, small enough that three
  /// trickles on a ~1 KB/s pipe still each make progress instead of
  /// starving each other.
  final int maxConcurrent;

  /// Fired whenever the loaded count changes: (loaded, total).
  final void Function(int loaded, int total)? onProgress;

  /// Fired when a page's bytes become available (first pass or a
  /// retry), with its 0-based index. The reader uses it to remount
  /// a slot that previously showed an error / stall tile.
  final void Function(int index)? onPageReady;

  /// Fired once when the run ends naturally — every page loaded,
  /// unloadable, or given up (retries exhausted). NOT fired on
  /// [stop]. The reader uses it to start the next chapter's
  /// warm-up loader.
  final void Function()? onDone;

  static Future<Uint8List> _defaultFetch(String url) =>
      ImageScraper.instance.fetchImage(url);

  final PageLoaderFetch _fetch;

  /// Growing backoff between a page's retries: a stalled host gets
  /// time to recover, and the loader never hammers it. Tests inject
  /// all zeros so retries run instantly.
  static const _defaultBackoffs = <Duration>[
    Duration(seconds: 2),
    Duration(seconds: 5),
    Duration(seconds: 10),
    Duration(seconds: 20),
    Duration(seconds: 30),
    Duration(seconds: 60),
  ];
  final List<Duration> _backoffs;

  final Set<int> _loaded = {};
  final Set<int> _failed = {};
  final Set<int> _unloadable = {};
  final Set<int> _givenUp = {};
  final Set<int> _loading = {};

  /// Attempts made per page (first attempt = 1).
  final Map<int, int> _attempts = {};

  /// When a failed page may next be retried.
  final Map<int, DateTime> _retryAt = {};

  /// Current reading position (0-based). The reader updates it on
  /// every page change via [setPosition]; the scheduler picks the
  /// next fetch from the new order.
  int _position = 0;

  bool _stopped = false;
  bool _running = false;

  /// Run token (v1.8.2): bumped by [reset] so fetches started for a
  /// previous page list (silent source fallback) cannot mark pages
  /// of the new list loaded/failed when they complete late.
  int _runToken = 0;

  /// The backoff wait in progress, if any — a real Timer so [stop]
  /// can cancel it (see [_armWait]). A zero wait arms no Timer.
  Timer? _waitTimer;
  Completer<void>? _waitCompleter;

  /// Completes when the run ends (naturally or by [stop]).
  Completer<void>? _doneCompleter;

  /// Total pages in the chapter (the resolved list — stable).
  int get total => urls.length;

  /// Pages whose bytes are available (fetched or local).
  int get loadedCount => _loaded.length;

  /// True once every page is loaded or known-unloadable (an empty
  /// URL can never load and is never retried). A given-up page
  /// keeps this false — the chapter is not complete while a page
  /// is missing. False while [urlsComplete] is false: a list that
  /// is still growing is never done.
  bool get isDone =>
      urlsComplete && _loaded.length + _unloadable.length >= urls.length;

  bool get isRunning => _running;

  /// The crawl finished resolving pages: the URL list will not grow
  /// any more. Until this is called the loader never reports done
  /// and [onDone] never fires. Re-runs the scheduler — a list that
  /// just became complete may now be finishable.
  void markUrlsComplete() {
    if (urlsComplete) return;
    urlsComplete = true;
    _pump();
  }

  /// The URL list grew or a hole was filled: pages whose URL was
  /// empty (recorded unloadable at the time) may now be fetchable,
  /// and new indices may be due. Re-runs the scheduler. Safe to
  /// call any time; no-op when the loader is not running.
  void notifyUrlsChanged() {
    for (final i in _unloadable.toList()) {
      if (i < urls.length && urls[i].isNotEmpty) _unloadable.remove(i);
    }
    _pump();
  }

  /// Tell the loader where the user is reading (0-based page
  /// index). The next fetch picked comes from the new order:
  /// current page, then ahead by distance, then behind. In-flight
  /// fetches are not cancelled. Safe to call before [start] and
  /// after [stop] (no-op then).
  void setPosition(int index) {
    if (urls.isEmpty) return;
    final next = index.clamp(0, urls.length - 1);
    if (next == _position) return;
    _position = next;
    _pump();
  }

  /// Run the loader until every page loads, is unloadable, or is
  /// given up — or [stop] is called. Safe to call once; a second
  /// call while running returns the same future. Never throws: a
  /// failed page is recorded for retry, never an exception.
  Future<void> start() {
    if (_running) return _doneCompleter!.future;
    if (_stopped) return Future<void>.value();
    _running = true;
    _doneCompleter = Completer<void>();
    _pump();
    return _doneCompleter!.future;
  }

  /// Stop the loader. No further page is started, and a backoff
  /// wait in progress ends at once instead of leaving its Timer
  /// pending. In-flight fetches finish on their own, but their
  /// results fire no callbacks. Safe to call when not running.
  /// Forget all per-index state (v1.8.2): the silent source fallback
  /// cleared the URL list but the loader kept loaded/attempted index
  /// sets from the primary list, so fallback pages at those indices
  /// were never background-loaded and progress lied. In-flight
  /// fetches are disowned via the run token; the scheduler re-runs
  /// for the new list. urlsComplete resets to false — the caller
  /// marks it complete when the new crawl ends.
  void reset() {
    _runToken += 1;
    _loaded.clear();
    _failed.clear();
    _unloadable.clear();
    _givenUp.clear();
    _loading.clear();
    _attempts.clear();
    _retryAt.clear();
    urlsComplete = false;
    _waitTimer?.cancel();
    _waitTimer = null;
    // A loader that already finished (primary list complete before
    // the fallback engaged) must run again for the new list.
    if (!_running && !_stopped) {
      _running = true;
      _doneCompleter = Completer<void>();
    }
    _pump();
  }

  void stop() {
    _stopped = true;
    _running = false;
    _waitTimer?.cancel();
    _waitTimer = null;
    final completer = _waitCompleter;
    if (completer != null && !completer.isCompleted) completer.complete();
    final done = _doneCompleter;
    if (done != null && !done.isCompleted) done.complete();
  }

  /// Priority order: the current page first, then the pages ahead
  /// of it by distance, then the pages behind it (nearest first).
  /// Ahead always outranks behind — the user reads forward, and a
  /// page behind is only needed on scroll-back.
  int _comparePriority(int a, int b) {
    final aAhead = a >= _position;
    final bAhead = b >= _position;
    if (aAhead != bAhead) return aAhead ? -1 : 1;
    final aDist = (a - _position).abs();
    final bDist = (b - _position).abs();
    return aDist.compareTo(bDist);
  }

  /// The scheduler. Fills free slots from the queue, in priority
  /// order: never-attempted pages first, then failed pages whose
  /// backoff has elapsed. When nothing is due but failed pages
  /// remain, arms a Timer for the earliest retry. When nothing is
  /// left at all, finishes the run. No-op when stopped or not
  /// running.
  void _pump() {
    if (!_running || _stopped) return;
    // A pending wait is stale the moment the queue changes (a slot
    // freed, the position moved): cancel it and re-decide below.
    _waitTimer?.cancel();
    _waitTimer = null;
    // Local / empty pages resolve synchronously without a slot.
    for (var i = 0; i < urls.length; i++) {
      if (_loaded.contains(i) ||
          _unloadable.contains(i) ||
          _givenUp.contains(i) ||
          _loading.contains(i) ||
          _failed.contains(i) ||
          _attempts.containsKey(i)) {
        continue;
      }
      if (urls[i].isEmpty) {
        _unloadable.add(i);
        continue;
      }
      if (isLocal(urls[i])) {
        _markLoaded(i);
      }
    }
    // Fill free slots.
    while (_loading.length < maxConcurrent) {
      final next = _pickNext();
      if (next == null) break;
      _startFetch(next);
    }
    if (_isFinished()) {
      _finish();
      return;
    }
    // Nothing due right now, but failed pages remain: wait for the
    // earliest retry instead of busy-looping.
    if (_loading.isEmpty && _failed.isNotEmpty) {
      var earliest = _retryAt[_failed.first]!;
      for (final i in _failed) {
        final at = _retryAt[i]!;
        if (at.isBefore(earliest)) earliest = at;
      }
      final wait = earliest.difference(DateTime.now());
      if (wait <= Duration.zero) {
        // Due already (zero backoff in tests, or a late timer):
        // run one more scheduling pass instead of waiting.
        _pump();
      } else {
        _armWait(wait);
      }
    }
  }

  /// Next page to fetch, or null when nothing is due: the
  /// highest-priority never-attempted page, else the
  /// highest-priority failed page whose backoff has elapsed.
  int? _pickNext() {
    final now = DateTime.now();
    int? bestPending;
    int? bestRetry;
    for (var i = 0; i < urls.length; i++) {
      if (_loaded.contains(i) ||
          _unloadable.contains(i) ||
          _givenUp.contains(i) ||
          _loading.contains(i)) {
        continue;
      }
      if (!_attempts.containsKey(i)) {
        if (bestPending == null ||
            _comparePriority(i, bestPending) < 0) {
          bestPending = i;
        }
      } else if (_failed.contains(i)) {
        final at = _retryAt[i];
        if (at != null && !at.isAfter(now)) {
          if (bestRetry == null || _comparePriority(i, bestRetry) < 0) {
            bestRetry = i;
          }
        }
      }
    }
    return bestPending ?? bestRetry;
  }

  bool _isFinished() =>
      urlsComplete &&
      _loading.isEmpty &&
      _failed.isEmpty &&
      _loaded.length + _unloadable.length + _givenUp.length >=
          urls.length;

  void _startFetch(int index) {
    _loading.add(index);
    _attempts[index] = (_attempts[index] ?? 0) + 1;
    _failed.remove(index);
    final token = _runToken;
    _fetch(urls[index]).then(
      (_) => _onFetchDone(index, true, token),
      onError: (_) => _onFetchDone(index, false, token),
    );
  }

  void _onFetchDone(int index, bool ok, int token) {
    if (token != _runToken) return; // stale list (fallback reset)
    _loading.remove(index);
    if (_stopped) return;
    if (ok) {
      _markLoaded(index);
    } else {
      // Retries left? (attempts - 1) counts retries used so far.
      final used = (_attempts[index] ?? 1) - 1;
      if (maxRounds == null || used < maxRounds!) {
        final backoff = _backoffs[
            used < _backoffs.length ? used : _backoffs.length - 1];
        _failed.add(index);
        _retryAt[index] = DateTime.now().add(backoff);
      } else {
        _givenUp.add(index);
      }
    }
    _pump();
  }

  void _finish() {
    _running = false;
    final done = _doneCompleter;
    if (done != null && !done.isCompleted) done.complete();
    onDone?.call();
  }

  /// Wait [duration] for the next retry to become due. The wait is
  /// a real Timer (not a Future.delayed): [stop] cancels it, so a
  /// loader stopped mid-backoff leaves no pending Timer behind.
  /// That matters in widget tests — a pending Timer fails teardown
  /// ("A Timer is still pending even after the widget tree was
  /// disposed") — and on the phone it means a closed chapter's
  /// loader is truly gone. A zero duration completes at once with
  /// no Timer at all (unit tests inject all-zero backoffs so
  /// retries run instantly).
  void _armWait(Duration duration) {
    final completer = Completer<void>();
    _waitCompleter = completer;
    if (duration <= Duration.zero) {
      completer.complete();
      return;
    }
    _waitTimer = Timer(duration, () {
      _waitTimer = null;
      if (!completer.isCompleted) completer.complete();
      _pump();
    });
  }

  void _markLoaded(int index) {
    _loaded.add(index);
    onProgress?.call(_loaded.length, urls.length);
    onPageReady?.call(index);
  }
}
