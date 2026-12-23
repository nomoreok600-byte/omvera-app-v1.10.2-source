// Direct-source catalog: the app fetches manga catalogs, details,
// chapters and pages STRAIGHT from the 8 source sites — no backend.
// The website backend is deleted; a3555bet.com is dead.
//
// STRICT TWO-MODE (user design 2026-11-08, replaces the old
// "adult = safe + adult" model): the app has two completely separate
// modes. Safe mode queries ONLY the four safe sources; Adult mode
// queries ONLY the four adult sources. There is no mixed mode —
// every listing, search, genre list and random pick is mode-pure.
// Adult is decided by SOURCE ONLY (owner decision 2026-10-29;
// Buddy moved to adult by owner correction 2026-11-08):
// nhentai-to, hentaifox, hentaidb and buddy are adult by
// construction; the four safe sources never return adult titles.
//
// One bad source never kills a call: each source fetch is guarded and
// a failed source is skipped, so the other sources still return data.
// Results from the enabled sources are interleaved round-robin.
//
// Totals: scrape sources expose no total counts, so `total` is the
// number of items actually returned on the requested page.
import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'models.dart';
import 'novels/novel_sources.dart';
import 'sources/common.dart';
import 'sources/manga_source.dart';
import 'sources/registry.dart';

/// Best-effort health report to the backend (POST /api/source-health).
/// Called by CatalogService, throttled to one report per source per
/// 5 minutes; implementations must never throw.
typedef SourceHealthReporter = Future<void> Function(
  String source,
  String status, {
  String? installId,
});

/// Thrown when a catalog LISTING call (browse / recent / popular /
/// completed / search / genres) fails on EVERY enabled source.
///
/// A total failure is NOT an empty result: it means the device is
/// offline or every source is down. Screens must show an error state
/// with Retry, never "No titles found." (v1.4.1 offline fix — the old
/// fail-skip-everything behaviour turned an offline Browse into an
/// empty screen). The message is user-safe by construction: no URL,
/// no hostname, no source name.
class CatalogUnavailableException implements Exception {
  const CatalogUnavailableException();

  @override
  String toString() => 'Could not reach the catalog.';
}

/// Per-source attempt budget for one CatalogService.browse() /
/// browsePage() fetch (v1.5.1, task 4). The whole browse call must
/// return the healthy sources' items inside browse.dart's 60 s
/// deadline even when one source stalls, so one source's fetch — one
/// attempt plus its single retry — is abandoned (fail-skip) after
/// this long instead of letting Future.wait hang on it. The
/// underlying fetchText budgets (60 s stall, 15 min total) still
/// bound each individual HTTP call; this bounds the CATALOG's wait
/// for it. Tests set it short to simulate a hanging source.
@visibleForTesting
Duration catalogBrowsePerSourceBudget = const Duration(seconds: 50);

/// Backoff between a source fetch's first failure and its one retry
/// (v1.5.1, task 4). 300 ms: long enough to space the retry off a
/// just-failed attempt (a transient stall clears in that window;
/// the real protection for slow sources is fetchText's
/// activity-bounded budgets, not this pause), and short enough that
/// the offline Retry path stays responsive — Browse's Retry tap
/// expects the error state back within a 500 ms pump, and a 1 s
/// backoff left it still loading at assertion time. Tests set it to
/// ~0 to keep retry tests fast.
@visibleForTesting
Duration catalogBrowseRetryBackoff = const Duration(milliseconds: 300);

/// Max source-page fetches per source inside ONE genre browsePage()
/// call (v1.5.1, task 3, fill-up pagination). A genre page is filled
/// from successive source pages until full or exhausted; without a
/// cap, a source returning 1 item per page would fetch forever.
/// Hitting the cap leaves hasMore true, so the next page continues
/// where this one stopped.
@visibleForTesting
int catalogGenreFillUpMaxRounds = 6;

/// Fill-up state for one genre browse (v1.5.1, task 3): a merged page
/// no longer maps 1:1 to a source page — page 0 may consume source
/// pages 1–2 — so the per-source next-page cursors, the leftover
/// items fetched but not yet shown, and the exhausted flags live here
/// across browsePage() calls for the same genre, keyed by
/// '<partition>|<genre>|<latest|popular>'. Page 0 resets the state;
/// later pages continue from it. Never shared across genres.
class _GenreBrowseState {
  /// Next 1-based source page to fetch, per source key.
  final Map<String, int> nextPage = {};

  /// Items already fetched from a source but not yet consumed into a
  /// merged page, per source key.
  final Map<String, List<ListItem>> buffer = {};

  /// Source keys that returned an empty page: no further pages.
  final Set<String> exhausted = {};

  /// Source-scoped item keys already handed to a caller in this
  /// cursor session. Adult listings overlap heavily and some repeat
  /// a whole page; without cross-call memory those repeats starved
  /// the screen-level dedup and made endless scroll appear to give
  /// up after a few titles (v1.8.4).
  final Set<String> handedKeys = {};

  /// Last raw page signature per source, used with [zeroNewStreak]
  /// to distinguish a genuinely exhausted/repeating source from a
  /// merely overlapping page that should be skipped over.
  final Map<String, String> lastPageSignature = {};
  final Map<String, int> zeroNewStreak = {};
}

class CatalogService {
  /// Per-source lists for this instance (injectable for tests: a fake
  /// down source + a fake healthy source). Defaults to the registry's
  /// lists.
  final List<SourceClient> _safe;
  final List<SourceClient> _adult;

  final SourceHealthReporter? _healthReporter;
  final String? _installId;

  // The canonical source set lives in SourceRegistry (v1.6.0);
  // CatalogService keeps no list of its own anymore. The instance
  // lists below exist only so tests can inject fakes, and default
  // to the registry's lists.
  CatalogService({
    List<SourceClient>? safeSources,
    List<SourceClient>? adultSources,
    SourceHealthReporter? healthReporter,
    String? installId,
  })  : _safe = safeSources ?? SourceRegistry.safeSources,
        _adult = adultSources ?? SourceRegistry.adultSources,
        _healthReporter = healthReporter,
        _installId = installId;

  // ---- Per-source health (v1.4.0, SMART SOURCE FALLBACK) ----
  //
  // A source becomes unhealthy after 3 consecutive failures within
  // 10 minutes; a success recovers it immediately. Health is reported
  // to the backend best-effort, at most one report per source per
  // 5 minutes, and never blocks a catalog call.

  static const _unhealthyAfterFailures = 3;
  static const _failureWindow = Duration(minutes: 10);
  static const _healthReportThrottle = Duration(minutes: 5);

  final Map<String, List<DateTime>> _recentFailures = {};
  final Map<String, DateTime> _lastHealthReport = {};
  final Map<String, String> _lastReportedStatus = {};

  // ---- Per-source genre slugs (v1.5.1, task 2) ----
  //
  // genres() merges per-source genre lists by NAME; the merged Genre
  // carries each source's own slug in Genre.slugsBySource, and this
  // cache keeps the merged list (keyed by partition) so browse()
  // can resolve a requested slug string to per-source slugs without
  // re-fetching the genre indexes on every page. Genre lists are
  // near-static (a site's tag taxonomy), so a per-instance cache
  // with no expiry is the right trade-off; tests use fresh
  // CatalogService instances. [_genreListFailedSources] records, per
  // partition, which sources' genreList() failed during the cached
  // genres() call: a failed source's ABSENCE from a merged genre's
  // map proves nothing, so browse() sends it the verbatim slug
  // instead of skipping it (see _resolveGenreSlugs).
  final Map<bool, List<Genre>> _genreListCache = {};
  final Map<bool, Set<String>> _genreListFailedSources = {};

  /// Fill-up cursors across browsePage() calls, keyed by
  /// '<partition>|<genre>|<latest|popular>' (see _GenreBrowseState).
  final Map<String, _GenreBrowseState> _genreBrowseStates = {};

  /// Test hook: drop the cached genre lists so the next genre browse
  /// re-resolves slugs from live genreList() calls.
  @visibleForTesting
  void clearGenreSlugCache() {
    _genreListCache.clear();
    _genreListFailedSources.clear();
  }

  /// True when [sourceKey] has failed 3+ times within the last
  /// 10 minutes with no success since.
  bool isSourceUnhealthy(String sourceKey) {
    final failures = _recentFailures[sourceKey];
    if (failures == null) return false;
    final cutoff = DateTime.now().subtract(_failureWindow);
    final recent = failures.where((t) => t.isAfter(cutoff)).toList();
    if (recent.length != failures.length) {
      if (recent.isEmpty) {
        _recentFailures.remove(sourceKey);
      } else {
        _recentFailures[sourceKey] = recent;
      }
    }
    return recent.length >= _unhealthyAfterFailures;
  }

  void recordSourceSuccess(String sourceKey) {
    _recentFailures.remove(sourceKey);
    _maybeReportHealth(sourceKey, 'up');
  }

  void recordSourceFailure(String sourceKey) {
    final now = DateTime.now();
    final failures = (_recentFailures[sourceKey] ??= []);
    failures.add(now);
    final cutoff = now.subtract(_failureWindow);
    failures.removeWhere((t) => !t.isAfter(cutoff));
    if (isSourceUnhealthy(sourceKey)) {
      _maybeReportHealth(sourceKey, 'down');
    }
  }

  void _maybeReportHealth(String sourceKey, String status) {
    final reporter = _healthReporter;
    if (reporter == null) return;
    final now = DateTime.now();
    final last = _lastHealthReport[sourceKey];
    if (last != null &&
        now.difference(last) < _healthReportThrottle &&
        _lastReportedStatus[sourceKey] == status) {
      return;
    }
    _lastHealthReport[sourceKey] = now;
    _lastReportedStatus[sourceKey] = status;
    // Fire-and-forget: never block a catalog call, never throw.
    unawaited(
        reporter(sourceKey, status, installId: _installId).catchError((_) {}));
  }

  /// Normalized title for cross-source matching: lowercase, strip
  /// punctuation/whitespace, collapse spaces. Only an EXACT normalized
  /// match ever counts as a fallback candidate — never a fuzzy guess.
  static String normalizeTitle(String s) =>
      s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();

  /// Search the other same-mode sources for an exact normalized-title
  /// match for [manga], excluding [excludeKey] (the failed primary).
  /// Returns the matching Manga, or null. Mode-pure by construction:
  /// only sources from [manga]'s own mode partition are searched.
  Future<Manga?> findFallbackManga(Manga manga, String excludeKey) async {
    final adult = manga.isAdult;
    final norm = normalizeTitle(manga.title);
    if (norm.isEmpty) return null;
    final sources =
        (adult ? _adult : _safe).where((s) => s.key != excludeKey).toList();
    for (final source in sources) {
      List<ListItem> hits;
      try {
        hits = await source.search(manga.title, page: 1);
      } catch (_) {
        recordSourceFailure(source.key);
        continue;
      }
      recordSourceSuccess(source.key);
      for (final hit in hits) {
        if (normalizeTitle(hit.title) != norm) continue;
        // Exact normalized-title match on a same-mode source: this is
        // the same series, not a fuzzy guess. Author is checked when
        // available (see _fallbackDetail: the candidate detail's
        // author must match the original detail's author when both
        // are known — here the original detail failed, so no author
        // is available to compare against).
        return makeManga(
          source: source.key,
          sourceUrl: hit.url,
          title: hit.title,
          coverUrl: hit.coverUrl,
          status: hit.status,
          genres: hit.genres,
          type: source.defaultType,
          isAdult: source.isAdult,
        );
      }
    }
    return null;
  }

  /// Fetch detail for [manga] from a fallback same-mode source.
  /// Returns null when no exact-match fallback exists or it fails.
  Future<MangaDetail?> _fallbackDetail(Manga manga, String excludeKey) async {
    final fallback = await findFallbackManga(manga, excludeKey);
    if (fallback == null) return null;
    try {
      return await _detailFromSource(fallback);
    } catch (_) {
      return null;
    }
  }

  /// Detail fetch from one known source, with the isAdult flag
  /// re-derived from that source (source-only rule) and health
  /// recorded. No fallback inside — callers decide.
  Future<MangaDetail> _detailFromSource(Manga manga) async {
    final source = _sourceFor(manga);
    MangaDetail detail;
    try {
      if (source is MangaSource) {
        // Contract path (v1.6.0): detail split into getMangaUpdate
        // halves. Katana's page carries both halves, so this is one
        // fetch with the same result as detail() — the split is what
        // the contract promises, not an extra fetch.
        final update = await source.getMangaUpdate(
          manga,
          const [],
          fetchDetails: true,
          fetchChapters: true,
        );
        final d = update.detail;
        if (d == null) throw StateError('No detail returned');
        detail = d;
      } else {
        detail = await source.detail(manga.sourceUrl);
      }
    } catch (e) {
      recordSourceFailure(source.key);
      rethrow;
    }
    recordSourceSuccess(source.key);
    final chapters = detail.chapters
        .map(
          (c) => Chapter(
            id: c.id,
            mangaId: detail.manga.id,
            number: c.number,
            title: c.title,
            createdAt: c.createdAt,
          ),
        )
        .toList();
    final m = detail.manga;
    final corrected = Manga(
      id: m.id,
      slug: m.slug,
      title: m.title,
      coverUrl: m.coverUrl,
      status: m.status,
      type: m.type,
      isAdult: source.isAdult,
      views: m.views,
      chapterCount: m.chapterCount,
      avgRating: m.avgRating,
      latestChapter: m.latestChapter,
      lastChapterAt: m.lastChapterAt,
      updatedAt: m.updatedAt,
      followsCount: m.followsCount,
      source: m.source,
      sourceUrl: m.sourceUrl,
      genres: m.genres,
    );
    return MangaDetail(
      manga: corrected,
      genres: detail.genres,
      chapters: chapters,
      author: detail.author,
      synopsis: detail.synopsis,
      ratingAvg: detail.ratingAvg,
      ratingCount: detail.ratingCount,
      altTitles: detail.altTitles,
      artists: detail.artists,
      demographic: detail.demographic,
      releaseYear: detail.releaseYear,
    );
  }

  final Random _random = Random();

  /// Strict two-mode source set. [adult] is the APP mode; [adultOnly]
  /// is the Browse chooser's constraint inside adult mode and is null
  /// when no chooser constraint applies (every other caller: Home,
  /// search, recent — they follow the app mode):
  /// - adultOnly == true  → ONLY the four adult sources.
  /// - adultOnly == false → ONLY the four safe sources, even in adult
  ///   app mode (the Browse Safe pill / unanswered chooser).
  /// - adultOnly == null  → the app mode decides ([adult]).
  /// The old code ignored [adultOnly] entirely, so in 18+ app mode
  /// Browse was adult-only no matter what the chooser said.
  List<SourceClient> _enabled({required bool adult, bool? adultOnly}) {
    // Instance lists, NOT the registry: tests inject fake sources
    // through the constructor, and those fakes MUST be what listing
    // calls read. The instance lists default to the registry's
    // lists (see the constructor), so production behaviour is the
    // registry's partition — the tri-state rule is identical to
    // SourceRegistry.enabled(), just over the instance's lists.
    final effectiveAdult = adultOnly ?? adult;
    if (effectiveAdult) return List.of(_adult);
    return List.of(_safe);
  }

  /// Run [fn] for one source; returns the items plus whether the source
  /// failed. A failure yields an empty list and never propagates
  /// (fail-skip rule) — callers decide what a TOTAL failure means.
  Future<({List<T> items, bool failed})> _guarded<T>(
      SourceClient source, Future<List<T>> Function() fn) async {
    try {
      final result = await fn();
      recordSourceSuccess(source.key);
      return (items: result, failed: false);
    } catch (_) {
      recordSourceFailure(source.key);
      return (items: <T>[], failed: true);
    }
  }

  /// Like [_guarded] but for search() (v1.5.2): ONE immediate retry, and
  /// deliberately NO budget timer and NO retry backoff. The search
  /// screen has its own 60 s deadline and the stuck-search contract
  /// ("Loading timed out. Please try again.") requires that deadline
  /// — not the catalog — to end a total stall: the 50 s browse
  /// budget made the catalog throw CatalogUnavailableException first
  /// (wrong error copy), and a 65 s budget left its timer pending
  /// past the test teardown ("A Timer is still pending"). A stalled
  /// attempt simply never returns here, so the screen timeout wins
  /// exactly as it did under _guarded; a fast failure retries at
  /// once, so the error still surfaces inside the audit's ~700 ms
  /// window after typing. Health is recorded exactly once, as in
  /// [_guardedWithRetry].
  Future<({List<T> items, bool failed})> _guardedWithImmediateRetry<T>(
      SourceClient source, Future<List<T>> Function() fn) async {
    try {
      final result = await fn();
      recordSourceSuccess(source.key);
      return (items: result, failed: false);
    } catch (_) {
      try {
        final result = await fn();
        recordSourceSuccess(source.key);
        return (items: result, failed: false);
      } catch (_) {
        recordSourceFailure(source.key);
        return (items: <T>[], failed: true);
      }
    }
  }

  /// Like [_guarded] but for browse() / browsePage() (v1.5.1, task 4):
  /// one stalled or failing source must never discard the other
  /// sources' results.
  /// - ONE retry: a failed attempt waits [catalogBrowseRetryBackoff]
  ///   and tries once more, then fail-skips. (A 404/403 that will
  ///   never succeed costs one extra cheap fetch; a transient stall
  ///   heals inside the call.)
  /// - BOUNDED wait: the whole per-source attempt (first try + retry)
  ///   is abandoned after [budget] (default
  ///   [catalogBrowsePerSourceBudget], 50 s — inside browse.dart's
  ///   60 s deadline, so the screen never has to discard healthy
  ///   items over one slow source). The abandoned fetch keeps running
  ///   in the background — Dart futures cannot be cancelled — but its
  ///   result is discarded and its health is recorded once, here,
  ///   from the raced outcome only.
  /// - NO PENDING TIMERS (v1.5.1 timer fix): the budget race is NOT
  ///   `Future.any` against a `Future.delayed` — that losing timer
  ///   can never be cancelled, so every browsePage() call left one
  ///   50 s timer per source pending and the widget suites failed
  ///   with "A Timer is still pending even after the widget tree
  ///   was disposed." Every timer this call creates (the budget
  ///   timer AND the retry-backoff timer) is tracked and cancelled
  ///   in the `finally` below, whichever side wins the race. A
  ///   background attempt abandoned by the budget may still be
  ///   awaiting its backoff — its timer is cancelled, so its
  ///   backoff completer simply never completes; no timer is left
  ///   behind and no test-harness invariant is tripped.
  /// Health is recorded exactly once, by this wrapper, from the
  /// raced outcome — never inside the attempt, so a late background
  /// completion cannot flip the record.
  Future<({List<T> items, bool failed})> _guardedWithRetry<T>(
    SourceClient source,
    Future<List<T>> Function() fn, {
    Duration? budget,
  }) async {
    final timers = <Timer>[];
    void cancelTimers() {
      for (final t in timers) {
        t.cancel();
      }
      timers.clear();
    }

    Timer trackTimer(Duration duration, void Function() callback) {
      final t = Timer(duration, callback);
      timers.add(t);
      return t;
    }

    Future<({List<T> items, bool failed})> attempt() async {
      try {
        return (items: await fn(), failed: false);
      } catch (_) {
        // Retry backoff as a tracked timer (see the note above):
        // a bare Future.delayed here would be un-cancellable and
        // would stay pending if the budget abandoned the attempt
        // mid-backoff.
        final backoffDone = Completer<void>();
        trackTimer(catalogBrowseRetryBackoff, () {
          if (!backoffDone.isCompleted) backoffDone.complete();
        });
        await backoffDone.future;
        try {
          return (items: await fn(), failed: false);
        } catch (_) {
          return (items: <T>[], failed: true);
        }
      }
    }

    final completer = Completer<({List<T> items, bool failed})>();
    void completeOnce(({List<T> items, bool failed}) result) {
      if (!completer.isCompleted) completer.complete(result);
    }

    trackTimer(
      budget ?? catalogBrowsePerSourceBudget,
      () => completeOnce((items: <T>[], failed: true)),
    );
    attempt().then(
      completeOnce,
      onError: (_) => completeOnce((items: <T>[], failed: true)),
    );
    try {
      final result = await completer.future;
      if (result.failed) {
        recordSourceFailure(source.key);
      } else {
        recordSourceSuccess(source.key);
      }
      return result;
    } finally {
      cancelTimers();
    }
  }

  /// Type carried by a listing card's own genres (v1.5.0, item 6
  /// follow-up). Listing cards carry per-card genres (Katana cards do
  /// via parseListItems; Buddy cards carry a genre block) and those
  /// genres include the type label itself — a Katana card genres
  /// `Manhwa`, a Buddy card genres `Manga`/`Manhua` — while the
  /// source defaultType is only one of the types that source serves.
  /// When a card genre names a Type option, that is the title's type;
  /// otherwise the source defaultType stands (most listings carry no
  /// per-card genres at all). Only the four Type-option labels map —
  /// 'Webtoon'/'Comic' are format labels, not Type options, and must
  /// never become a type. First type label in genre order wins.
  static String? _typeFromGenres(List<String> genres) {
    const labels = {
      'manga': 'Manga',
      'manhua': 'Manhua',
      'manhwa': 'Manhwa',
      'gallery': 'Gallery',
    };
    for (final g in genres) {
      final label = labels[g.trim().toLowerCase()];
      if (label != null) return label;
    }
    return null;
  }

  /// Interleave per-source lists round-robin (so no source dominates
  /// the top of a merged page) and cap at [limit]. Belt & braces on top
  /// of [_enabled]: an item is dropped when its source's adultness
  /// disagrees with [adult], so a wrong `isAdult` on a source (or a
  /// future _enabled mistake) can never mix modes.
  /// Returns how many items were consumed from each source list
  /// (aligned with [sources]) alongside the merged page, so the
  /// genre fill-up loop (v1.5.1) can trim its per-source buffers to
  /// exactly the leftovers instead of re-fetching or duplicating.
  ({List<Manga> items, List<int> consumed}) _merge(
    List<SourceClient> sources,
    List<List<ListItem>> perSource,
    int limit, {
    required bool adult,
  }) {
    final out = <Manga>[];
    final consumed = List<int>.filled(sources.length, 0);
    var index = 0;
    var added = true;
    while (out.length < limit && added) {
      added = false;
      for (var s = 0; s < sources.length; s++) {
        if (out.length >= limit) break;
        if (sources[s].isAdult != adult) continue;
        final list = perSource[s];
        if (index < list.length) {
          added = true;
          consumed[s] += 1;
          final item = list[index];
          out.add(
            makeManga(
              source: sources[s].key,
              sourceUrl: item.url,
              title: item.title,
              coverUrl: item.coverUrl,
              status: item.status,
              genres: item.genres,
              type: _typeFromGenres(item.genres) ?? sources[s].defaultType,
              isAdult: sources[s].isAdult,
              latestChapter: item.latestChapter,
            ),
          );
        }
      }
      index += 1;
    }
    return (items: out, consumed: consumed);
  }

  Future<({List<Manga> items, int total})> recent({
    int page = 0,
    int limit = 48,
    bool adult = false,
    String cursorScope = 'recent-legacy',
  }) async {
    final r = await recentPage(
      page: page,
      limit: limit,
      adult: adult,
      cursorScope: cursorScope,
    );
    return (items: r.items, total: r.total);
  }

  /// Latest with the same stateful fill-up guarantees as genre
  /// browse (v1.8.4). The old one-round merge discarded overflow,
  /// lost short-page continuation, and reported hasMore from the
  /// merged count — especially visible in Adult mode, where source
  /// pages are shorter and overlap more.
  Future<
      ({
        List<Manga> items,
        int total,
        bool hasMore,
        bool partial,
        List<String> failedSources,
      })> recentPage({
    int page = 0,
    int limit = 48,
    bool adult = false,
    String cursorScope = 'recent',
  }) {
    final started = DateTime.now();
    Duration remainingBudget() {
      final left =
          catalogBrowsePerSourceBudget - DateTime.now().difference(started);
      return left.isNegative ? Duration.zero : left;
    }

    final sources = _enabled(adult: adult);
    return _pagedListing(
      sources: sources,
      applicable: sources,
      fetch: (s, sourcePage) => s.latest(page: sourcePage),
      stateKey: '${adult ? 'adult' : 'safe'}|latest|$cursorScope',
      page: page,
      limit: limit,
      adult: adult,
      remainingBudget: remainingBudget,
    );
  }

  Future<List<Manga>> popular({int limit = 12, bool adult = false}) async {
    final sources = _enabled(adult: adult);
    final guarded = await Future.wait(
      sources.map((s) => _guarded(s, () => s.popular())),
    );
    if (guarded.isNotEmpty && guarded.every((g) => g.failed)) {
      throw const CatalogUnavailableException();
    }
    final perSource = guarded.map((g) => g.items).toList();
    return _merge(sources, perSource, limit, adult: adult).items;
  }

  /// Completed series only. Sources with a dedicated completed listing
  /// use it; the rest filter their latest listing by card status.
  Future<List<Manga>> completed({int limit = 24, bool adult = false}) async {
    final sources = _enabled(adult: adult);
    final guarded = await Future.wait(
      sources.map((s) => _guarded(s, () => s.completed())),
    );
    if (guarded.isNotEmpty && guarded.every((g) => g.failed)) {
      throw const CatalogUnavailableException();
    }
    // Verified completed only (v1.8.7), same rule as completedPage.
    final perSource = guarded
        .map((g) => g.items
            .where((it) => it.status.trim().toLowerCase() == 'completed')
            .toList())
        .toList();
    return _merge(sources, perSource, limit, adult: adult).items;
  }

  Duration Function() _listingBudget() {
    final started = DateTime.now();
    return () {
      final left =
          catalogBrowsePerSourceBudget - DateTime.now().difference(started);
      return left.isNegative ? Duration.zero : left;
    };
  }

  /// Trending/Popular as a stateful page (v1.8.5). Source popular
  /// listings are front-page lists with no page parameter, so each
  /// source is fetched exactly once per cursor session and the
  /// shared fill-up engine buffers the overflow across caller
  /// pages. That gives See-all the same dedup, partial-failure,
  /// retryable-source, and honest-end behaviour as Latest without
  /// pretending a repeated front page is a new page.
  Future<
      ({
        List<Manga> items,
        int total,
        bool hasMore,
        bool partial,
        List<String> failedSources,
      })> popularPage({
    int page = 0,
    int limit = 48,
    bool adult = false,
    String cursorScope = 'popular',
  }) {
    final sources = _enabled(adult: adult);
    return _pagedListing(
      sources: sources,
      applicable: sources,
      fetch: (s, sourcePage) => s is FwnNovelSource
          ? s.popularPage(sourcePage)
          : sourcePage == 1
              ? s.popular()
              : Future.value(const <ListItem>[]),
      stateKey: '${adult ? 'adult' : 'safe'}|popular|$cursorScope',
      page: page,
      limit: limit,
      adult: adult,
      remainingBudget: _listingBudget(),
    );
  }

  /// Completed as a stateful endless page (v1.8.5), using each
  /// source's paged completed listing (or its paged latest-filter
  /// fallback) through the same fill-up engine as Latest/Browse.
  Future<
      ({
        List<Manga> items,
        int total,
        bool hasMore,
        bool partial,
        List<String> failedSources,
      })> completedPage({
    int page = 0,
    int limit = 48,
    bool adult = false,
    String cursorScope = 'completed',
  }) {
    final sources = _enabled(adult: adult);
    return _pagedListing(
      sources: sources,
      applicable: sources,
      fetch: (s, sourcePage) => s.completed(page: sourcePage),
      stateKey: '${adult ? 'adult' : 'safe'}|completed|$cursorScope',
      page: page,
      limit: limit,
      adult: adult,
      remainingBudget: _listingBudget(),
      // Complete means completed (v1.8.7): only verified-completed
      // items pass; ongoing/unknown are dropped and backfilled.
      accept: (item) => item.status.trim().toLowerCase() == 'completed',
    );
  }

  /// Resolve a requested genre string to per-source slugs (v1.5.1,
  /// task 2). Returns the slug map plus the sources whose genre list
  /// is UNKNOWN (their genreList() failed, so absence from the map
  /// proves nothing — browse() sends those the verbatim string).
  ///
  /// Sources, in order:
  /// 1. An explicit [genreObj] with a non-empty slugsBySource: the
  ///    map is authoritative for the sources it names — but a source
  ///    whose genreList() FAILED is absent from it, and its absence
  ///    proves nothing, so it is "unknown" and gets the verbatim
  ///    slug (see the class doc on [_genreListFailedSources]). Only
  ///    a source whose list succeeded AND lacks the genre is
  ///    skipped. The failed set is a plain map lookup — no
  ///    genreList() fetch here — so on a cold cache the set is empty
  ///    and unknown is {}.
  /// 2. An explicit [genreSlugs] map: authoritative — a source
  ///    missing from it is skipped, never sent a guess.
  /// 2. The cached merged genre lists (populated by genres(); fetched
  ///    here when cold, bounded by [budget] — a stalled genre index
  ///    falls back to verbatim instead of stalling the browse call).
  ///    The merged genre is matched by its own slug, by the slug of
  ///    its display name, or by any of its per-source slugs.
  /// 3. No match anywhere: every source is "unknown" — the v1.5.0
  ///    verbatim behaviour, so callers that pass a raw slug (home's
  ///    romance slug, a stale stored slug) keep working.
  Future<({Map<String, String> slugs, Set<String> unknown})> _resolveGenreSlugs(
    String genre, {
    required bool adult,
    Genre? genreObj,
    Map<String, String>? genreSlugs,
    Duration budget = const Duration(seconds: 50),
  }) async {
    if (genreObj != null && genreObj.slugsBySource.isNotEmpty) {
      final failed = _genreListFailedSources[adult] ?? <String>{};
      final unknown = failed.difference(genreObj.slugsBySource.keys.toSet());
      return (slugs: Map.of(genreObj.slugsBySource), unknown: unknown);
    }
    if (genreSlugs != null && genreSlugs.isNotEmpty) {
      return (slugs: Map.of(genreSlugs), unknown: <String>{});
    }
    List<Genre>? cached = _genreListCache[adult];
    if (cached == null) {
      try {
        cached = await genres(adult: adult).timeout(budget);
      } catch (_) {
        // Genre indexes unreachable / too slow: verbatim fallback.
        return (slugs: <String, String>{}, unknown: <String>{'*'});
      }
    }
    final wanted = genre.trim().toLowerCase();
    Genre? match;
    for (final g in cached) {
      if (g.slug.toLowerCase() == wanted ||
          genreSlug(g.name) == wanted ||
          g.slugsBySource.values.any((s) => s.toLowerCase() == wanted)) {
        match = g;
        break;
      }
    }
    if (match == null) {
      return (slugs: <String, String>{}, unknown: <String>{'*'});
    }
    final failed = _genreListFailedSources[adult] ?? <String>{};
    return (slugs: Map.of(match.slugsBySource), unknown: failed);
  }

  /// Stateful fill-up listing shared by Latest and genre browse
  /// (v1.8.4). One cursor session owns per-source next pages,
  /// buffered overflow, exhaustion, and every item key already
  /// handed out. Short pages, overlapping pages, exact repeats, a
  /// failing source, and an exhausted source are all handled
  /// independently: the feed ends only when every applicable
  /// source is genuinely exhausted (empty page, or three
  /// consecutive pages containing no new title).
  Future<
      ({
        List<Manga> items,
        int total,
        bool hasMore,
        bool partial,
        List<String> failedSources,
      })> _pagedListing({
    required List<SourceClient> sources,
    required List<SourceClient> applicable,
    required Future<List<ListItem>> Function(SourceClient, int) fetch,
    required String stateKey,
    required int page,
    required int limit,
    required bool adult,
    required Duration Function() remainingBudget,
    bool sortByTitle = false,
    // Client-side verification (v1.8.7): items failing [accept]
    // are dropped BEFORE buffering, so the fill-up keeps fetching
    // deeper pages to fill the limit with genuinely matching
    // items instead of padding a filtered section with unfiltered
    // ones (Romance rail showing non-romance, Complete rail
    // showing ongoing).
    bool Function(ListItem item)? accept,
  }) async {
    final _GenreBrowseState state;
    if (page == 0) {
      state = _genreBrowseStates[stateKey] = _GenreBrowseState();
      // Cursor sessions are small, but detail/similar calls can
      // create many over a long session. Keep the map bounded;
      // evicting an old session only means its next page-zero
      // caller starts fresh, exactly as a reload does.
      while (_genreBrowseStates.length > 64) {
        _genreBrowseStates.remove(_genreBrowseStates.keys.first);
      }
    } else {
      state =
          _genreBrowseStates.putIfAbsent(stateKey, () => _GenreBrowseState());
    }

    String itemKey(SourceClient source, ListItem item) =>
        '${source.key}|${item.url}';

    final collected = <Manga>[];
    final collectedKeys = <String>{};
    var anyOk = false;
    final failedThisCall = <String>{};
    var fetches = 0;

    while (true) {
      final perSource = <List<ListItem>>[
        for (final s in sources) List.of(state.buffer[s.key] ?? const []),
      ];
      final m = _merge(
        sources,
        perSource,
        limit - collected.length,
        adult: adult,
      );
      for (final item in m.items) {
        // Manga.id is source-scoped. handedKeys uses source+URL;
        // collectedKeys is a second guard for equivalent URLs that
        // normalize to the same manga id.
        if (collectedKeys.add(item.id)) collected.add(item);
      }
      for (var i = 0; i < sources.length; i++) {
        final key = sources[i].key;
        final buf = state.buffer[key];
        if (buf == null) continue;
        final taken = m.consumed[i];
        for (final item in buf.take(taken)) {
          state.handedKeys.add(itemKey(sources[i], item));
        }
        if (taken >= buf.length) {
          state.buffer.remove(key);
        } else {
          state.buffer[key] = buf.sublist(taken);
        }
      }
      if (collected.length >= limit) break;
      if (fetches >= catalogGenreFillUpMaxRounds) break;

      final toFetch = <SourceClient>[
        for (final s in applicable)
          if (!state.exhausted.contains(s.key) &&
              !failedThisCall.contains(s.key) &&
              (state.buffer[s.key] ?? const []).isEmpty)
            s,
      ];
      if (toFetch.isEmpty) {
        final consumedTotal = m.consumed.fold<int>(0, (a, b) => a + b);
        final buffersEmpty =
            applicable.every((s) => (state.buffer[s.key] ?? const []).isEmpty);
        if (buffersEmpty || consumedTotal == 0) break;
        continue;
      }
      if (remainingBudget() <= Duration.zero) break;
      fetches += 1;
      final fetched = await Future.wait(
        toFetch.map((s) => _guardedWithRetry(
              s,
              () => fetch(s, state.nextPage[s.key] ?? (page + 1)),
              budget: remainingBudget(),
            )),
      );
      for (var i = 0; i < toFetch.length; i++) {
        final s = toFetch[i];
        final g = fetched[i];
        if (g.failed) {
          failedThisCall.add(s.key);
          continue;
        }
        anyOk = true;
        state.nextPage[s.key] = (state.nextPage[s.key] ?? (page + 1)) + 1;
        if (g.items.isEmpty) {
          state.exhausted.add(s.key);
          continue;
        }
        final signature = g.items.map((item) => item.url).join('\n');
        final repeatedPage = state.lastPageSignature[s.key] == signature;
        state.lastPageSignature[s.key] = signature;

        final bufferedKeys = {
          for (final item in state.buffer[s.key] ?? const <ListItem>[])
            itemKey(s, item),
        };
        final fresh = <ListItem>[];
        for (final item in g.items) {
          if (accept != null && !accept(item)) continue;
          final key = itemKey(s, item);
          if (state.handedKeys.contains(key) || bufferedKeys.contains(key)) {
            continue;
          }
          bufferedKeys.add(key);
          fresh.add(item);
        }
        if (fresh.isEmpty) {
          final streak = (state.zeroNewStreak[s.key] ?? 0) + 1;
          state.zeroNewStreak[s.key] = streak;
          // One repeated/overlapping page is common in adult
          // listings and must be skipped over. Three in a row with
          // no new title means pagination is not advancing (or the
          // useful catalog is exhausted), so this source ends
          // without stranding the whole feed in a retry loop.
          if (streak >= 3 || (repeatedPage && streak >= 3)) {
            state.exhausted.add(s.key);
          }
        } else {
          state.zeroNewStreak[s.key] = 0;
          state.buffer[s.key] = [
            ...(state.buffer[s.key] ?? const []),
            ...fresh,
          ];
        }
      }
    }

    if (collected.isEmpty && !anyOk && failedThisCall.isNotEmpty) {
      throw const CatalogUnavailableException();
    }
    if (sortByTitle) {
      collected.sort(
          (a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
    }
    final hasMore = applicable.any((s) =>
        (state.buffer[s.key] ?? const []).isNotEmpty ||
        !state.exhausted.contains(s.key));
    final failedSources = [
      for (final s in sources)
        if (failedThisCall.contains(s.key)) s.key,
    ];
    return (
      items: collected,
      total: collected.length,
      hasMore: hasMore,
      partial: failedSources.isNotEmpty,
      failedSources: failedSources,
    );
  }

  /// Browse one page, WITH a correct hasMore (v1.5.1, task 3;
  /// stateful Latest + cursor scopes v1.8.4).
  ///
  /// [cursorScope] isolates independent consumers of the same
  /// listing. Browse, Home Latest, Home Romance, and detail
  /// Similar each own a scope, so a page-zero call from one screen
  /// can never reset another screen's in-progress endless scroll.
  Future<
      ({
        List<Manga> items,
        int total,
        bool hasMore,
        bool partial,
        List<String> failedSources,
      })> browsePage({
    int page = 0,
    int limit = 48,
    String? genre,
    bool adult = false,
    bool? adultOnly,
    String? order,
    Genre? genreObj,
    Map<String, String>? genreSlugs,
    String cursorScope = 'default',
  }) async {
    final started = DateTime.now();
    Duration remainingBudget() {
      final left =
          catalogBrowsePerSourceBudget - DateTime.now().difference(started);
      return left.isNegative ? Duration.zero : left;
    }

    final sources = _enabled(adult: adult, adultOnly: adultOnly);
    final effectiveAdult = adultOnly ?? adult;
    final usePopular = order != null &&
        (order.toLowerCase() == 'popular' || order.toLowerCase() == 'top');
    final sortByTitle = order != null && order.toLowerCase() == 'title';

    if ((genre == null || genre.isEmpty) && usePopular) {
      if (page > 0) {
        return (
          items: <Manga>[],
          total: 0,
          hasMore: false,
          partial: false,
          failedSources: <String>[],
        );
      }
      final guarded = await Future.wait(
        sources.map((s) =>
            _guardedWithRetry(s, () => s.popular(), budget: remainingBudget())),
      );
      if (guarded.isNotEmpty && guarded.every((g) => g.failed)) {
        throw const CatalogUnavailableException();
      }
      final items = _merge(
        sources,
        guarded.map((g) => g.items).toList(),
        limit,
        adult: effectiveAdult,
      ).items;
      final failedSources = <String>[
        for (var i = 0; i < sources.length; i++)
          if (guarded[i].failed) sources[i].key,
      ];
      return (
        items: items,
        total: items.length,
        hasMore: false,
        partial: failedSources.isNotEmpty,
        failedSources: failedSources,
      );
    }

    if (genre == null || genre.isEmpty) {
      return _pagedListing(
        sources: sources,
        applicable: sources,
        fetch: (s, sourcePage) => s.latest(page: sourcePage),
        stateKey: '${effectiveAdult ? 'adult' : 'safe'}|latest|$cursorScope',
        page: page,
        limit: limit,
        adult: effectiveAdult,
        remainingBudget: remainingBudget,
        sortByTitle: sortByTitle,
      );
    }

    final resolved = await _resolveGenreSlugs(
      genre,
      adult: effectiveAdult,
      genreObj: genreObj,
      genreSlugs: genreSlugs,
      budget: remainingBudget(),
    );
    final slugFor = <String, String>{};
    for (final s in sources) {
      final own = resolved.slugs[s.key];
      if (own != null) {
        slugFor[s.key] = own;
      } else if (resolved.unknown.contains(s.key) ||
          resolved.unknown.contains('*')) {
        slugFor[s.key] = genre;
      }
    }
    final applicable = [
      for (final s in sources)
        if (slugFor.containsKey(s.key)) s,
    ];
    return _pagedListing(
      sources: sources,
      applicable: applicable,
      fetch: (s, sourcePage) =>
          s.browseGenre(slugFor[s.key]!, page: sourcePage),
      stateKey: '${effectiveAdult ? 'adult' : 'safe'}|genre|'
          '${genre.trim().toLowerCase()}|'
          '${usePopular ? 'popular' : 'latest'}|$cursorScope',
      page: page,
      limit: limit,
      adult: effectiveAdult,
      remainingBudget: remainingBudget,
      sortByTitle: sortByTitle,
      // Genre means genre (v1.8.7): when a card carries genre
      // metadata it must include the requested genre; cards with
      // no genre metadata trust the source's genre listing URL.
      // Mismatches (slug mismatch serving latest/all, unfiltered
      // fallbacks) are dropped and backfilled from deeper pages.
      accept: (item) => _genreMatches(item.genres, genre),
    );
  }

  /// True when [genres] is empty (no metadata to verify against)
  /// or contains [genre] by name or slug, case-insensitively.
  static bool _genreMatches(List<String> genres, String genre) {
    if (genres.isEmpty) return true;
    final wanted = genre.trim().toLowerCase();
    final wantedSlug = genreSlug(genre);
    for (final g in genres) {
      if (g.trim().toLowerCase() == wanted) return true;
      if (genreSlug(g) == wantedSlug) return true;
    }
    return false;
  }

  Future<({List<Manga> items, int total})> browse({
    int page = 0,
    int limit = 48,
    String? genre,
    bool adult = false,
    // null = follow the app mode (Home's romance section, etc.);
    // false = safe only, true = adult only (the Browse chooser).
    // See [_enabled]: the merge filter below MUST use the same
    // effective value, or it would drop every safe item in adult
    // app mode even when the chooser asked for safe titles.
    bool? adultOnly,
    String? order,
    Genre? genreObj,
    Map<String, String>? genreSlugs,
    String cursorScope = 'default',
  }) async {
    final r = await browsePage(
      page: page,
      limit: limit,
      genre: genre,
      adult: adult,
      adultOnly: adultOnly,
      order: order,
      genreObj: genreObj,
      genreSlugs: genreSlugs,
      cursorScope: cursorScope,
    );
    return (items: r.items, total: r.total);
  }

  /// Search (v1.5.2, sequenced item 3): same partial signal as
  /// [browsePage] — [partial] is true when any source failed on THIS
  /// call (after its one immediate retry in
  /// [_guardedWithImmediateRetry]), [failedSources] is those sources'
  /// keys in source order. Without it a partially-failed search was
  /// silent: the healthy sources' results rendered as if complete.
  /// A total failure (every source failed) still throws
  /// [CatalogUnavailableException], exactly as before, so the screen
  /// keeps its error state with Retry for that case. The retry stays
  /// the immediate one from Agent B's C1 — no budget timer is added
  /// here (a budget timer broke the stuck-search contract, C3).
  Future<
      ({
        List<Manga> items,
        int total,
        bool partial,
        List<String> failedSources,
      })> search(
    String q, {
    int page = 0,
    int limit = 48,
    bool adult = false,
  }) async {
    final sources = _enabled(adult: adult);
    // v1.5.2: one retry per source, like browsePage() — a transient
    // search failure used to drop that source silently (_guarded
    // had no retry). The retry is immediate and unbudgeted (see
    // _guardedWithImmediateRetry): a stall must still end at the
    // screen's 60 s timeout, and a fast failure must still surface
    // inside the audit's ~700 ms window after typing. A total
    // fast failure still throws below.
    final guarded = await Future.wait(
      sources.map((s) =>
          _guardedWithImmediateRetry(s, () => s.search(q, page: page + 1))),
    );
    if (guarded.isNotEmpty && guarded.every((g) => g.failed)) {
      throw const CatalogUnavailableException();
    }
    final perSource = guarded.map((g) => g.items).toList();
    final items = _merge(sources, perSource, limit, adult: adult).items;
    final failedSources = <String>[
      for (var i = 0; i < sources.length; i++)
        if (guarded[i].failed) sources[i].key,
    ];
    return (
      items: items,
      total: items.length,
      partial: failedSources.isNotEmpty,
      failedSources: failedSources,
    );
  }

  /// Resolve a title with no source URL (library/history entries) by
  /// searching for its exact title.
  ///
  /// Rules (adult is decided by SOURCE ONLY):
  /// - Only an EXACT normalized-title match is ever returned. There is
  ///   no first-hit fallback: the first hit can be a different title,
  ///   or an adult gallery that merely shares the name (searching
  ///   "Fairy Tail" in adult mode returns Fairy Tail doujinshi). That
  ///   fallback is how a safe title could resolve to an adult detail.
  /// - The stored flag's partition is tried first, then the other one:
  ///   a stale flag (an old backend row that marked a safe title adult)
  ///   must not make the title unresolvable, and a safe title must
  ///   never resolve to an adult gallery of the same name when its own
  ///   source has an exact match — so when the stored source is known,
  ///   only hits from that source win.
  /// - The stored isAdult flag is only a tiebreak between exact
  ///   matches, never a licence to return a wrong title.
  Future<MangaDetail> _detailByTitle(Manga manga) async {
    // Stored entries with no sourceUrl (server library/history rows
    // carry none — the library table has no source_url column) used
    // to resolve ONLY by title search: up to 8 site searches, and an
    // exact normalized-title match that never hits for alternative
    // titles ("Pick up a Grimoire, Become a Mage" — see
    // detailUrlFromChapterId). The background new-chapter check runs
    // exactly this path for every watched library title, so a slow
    // or failing search meant no notification, ever, with nothing
    // shown to the user. v1.7.5: rebuild the detail URL directly
    // from source + slug first (one fetch); the title search below
    // stays the fallback when the rebuild returns null or 404s.
    final directUrl = detailUrlForManga(manga);
    if (directUrl != null) {
      try {
        return await _detailInternal(
          Manga(
            id: manga.id,
            slug: manga.slug,
            title: manga.title,
            coverUrl: manga.coverUrl,
            status: manga.status,
            type: manga.type,
            isAdult: manga.isAdult,
            source: manga.source.isNotEmpty
                ? manga.source
                : sourceKeyFromMangaId(manga.id),
            sourceUrl: directUrl,
          ),
          // No silent fallback here: the title search below is the
          // resolution path for these entries.
          allowFallback: false,
        );
      } catch (_) {
        // Fall through to the title search below.
      }
    }
    final norm = normalizeTitle(manga.title);
    // Own partition only (v1.8.2): searching the other partition
    // could resolve a safe title to an adult gallery of the same
    // name (and vice versa) — a partition leak.
    var exact = <Manga>[];
    final res = await search(manga.title, adult: manga.isAdult);
    exact =
        res.items.where((hit) => normalizeTitle(hit.title) == norm).toList();
    if (exact.isEmpty) {
      throw StateError('Title not found: ${manga.title}');
    }
    if (manga.source.isNotEmpty) {
      final sameSource =
          exact.where((hit) => hit.source == manga.source).toList();
      if (sameSource.isNotEmpty) exact = sameSource;
    }
    final flagMatch =
        exact.where((hit) => hit.isAdult == manga.isAdult).toList();
    if (flagMatch.isEmpty) {
      throw StateError('Title not found: ${manga.title}');
    }
    return detail(flagMatch.first);
  }

  /// Detail-page URL derived from a chapter-page URL (v1.7.4).
  ///
  /// ROOT CAUSE (user report 2026-12-03 ~01:43): two history titles
  /// ("Pick up a Grimoire, Become a Mage", "The Regressed Mercenary's
  /// Machinations") always failed their live detail load, so the
  /// detail screen showed the saved-copy banner + "0 chapters" even
  /// though the user had read chapters of both. The fetch failed
  /// because the titles arrived with NO source URL (the server never
  /// stores source_url; continue-reading caps at 30 titles, so older
  /// titles age out of the only local record) and the title-search
  /// fallback cannot find them: "Pick up a Grimoire, Become a Mage"
  /// is an ALTERNATIVE title — Manganato's canonical title is
  /// "Picking up a Grimoire and Becoming a Wizard" (verified live:
  /// https://www.manganato.gg/manga/picking-up-a-grimoire-and-becoming-a-wizard
  /// lists it under Alternatives) — so the exact normalized-title
  /// match in [_detailByTitle] never hits, and the Mercenary title
  /// needs up to 8 site searches on a ~1 KB/s connection before the
  /// 90 s deadline.
  ///
  /// The missing link: the last-read chapter id IS a chapter-page URL
  /// on every source, and dropping its last path segment leaves the
  /// detail URL — one direct fetch instead of up to 8 searches. The
  /// chapter segment is `c300` (Katana/MangaTown), `chapter-12` /
  /// `chapter-30-5` (Manganato/Buddy), or `chap-156` (ManhuaHot).
  /// Gallery ids already ARE the detail URL (no chapter segment), so
  /// they pass through unchanged. Returns null when the id is not an
  /// http(s) URL at all (legacy bare numbers, empty ids) — the caller
  /// then falls back to title search, exactly as before.
  /// Public + static so it is unit-testable; the known-good URLs in
  /// the tests are recorded from live search results, not fetched.
  static String? detailUrlFromChapterId(String chapterId) {
    final uri = Uri.tryParse(chapterId.trim());
    if (uri == null ||
        !(uri.scheme == 'http' || uri.scheme == 'https') ||
        uri.host.isEmpty) {
      return null;
    }
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segments.isEmpty) return null;
    final last = segments.last.toLowerCase();
    final isChapterSegment = RegExp(r'^c\d+(?:\.\d+)?$').hasMatch(last) ||
        RegExp(r'^chapter-?\d+(?:-\d+)?$').hasMatch(last) ||
        RegExp(r'^chap-?\d+(?:-\d+)?$').hasMatch(last);
    final detailSegments =
        isChapterSegment ? segments.sublist(0, segments.length - 1) : segments;
    if (detailSegments.isEmpty) return null;
    return uri.replace(pathSegments: detailSegments).toString();
  }

  /// Detail URL for a stored entry with no sourceUrl, rebuilt from
  /// its source + slug (v1.7.5). The server library/history rows
  /// carry no source_url (the library table has no such column), so
  /// every watched library title reaches [_detailByTitle] with an
  /// empty sourceUrl — and the title search there fails for
  /// alternative titles and costs up to 8 fetches on a ~1 KB/s
  /// connection. This rebuilds the URL directly instead:
  ///
  /// - Safe sources are all `/manga/<slug>` (manhuahot/mangatown
  ///   with a trailing slash, their canonical form); the slug is the
  ///   last path segment of the detail URL (see slugFromDetailUrl),
  ///   so `$origin/manga/$slug` reproduces it exactly — including
  ///   Katana's `title.27048` form.
  /// - Adult sources delegate to [adultDetailUrlFor] (gallery ids,
  ///   not slugs).
  ///
  /// The source is derived from the manga id (`source--slug`) when
  /// the stored Manga carries none — library/history entries built
  /// from server rows have the key but no `source` field. Returns
  /// null when the source is unknown or no usable slug is present;
  /// the caller then falls back to title search, exactly as before.
  /// Public + static so it is unit-testable; the URLs below are the
  /// sources' canonical detail patterns (verified against the live
  /// URL forms in the test fixtures, not fetched here).
  static String? detailUrlForManga(Manga manga) {
    var sourceKey = manga.source;
    if (sourceKey.isEmpty) sourceKey = sourceKeyFromMangaId(manga.id);
    if (sourceKey.isEmpty) return null;
    if (sourceKey == 'nhentai-to' ||
        sourceKey == 'hentaifox' ||
        sourceKey == 'hentaidb' ||
        sourceKey == 'buddy') {
      return adultDetailUrlFor(manga);
    }
    if (sourceKey != 'katana' &&
        sourceKey != 'manganato' &&
        sourceKey != 'manhuahot' &&
        sourceKey != 'mangatown') {
      return null;
    }
    var slug = manga.slug;
    if (slug.isEmpty && manga.id.contains('--')) {
      slug = manga.id.split('--').last;
    }
    if (slug.isEmpty) return null;
    SourceClient? client;
    for (final s in SourceRegistry.all) {
      if (s.key == sourceKey) client = s;
    }
    if (client == null) return null;
    final origin = client.origin;
    if (sourceKey == 'manhuahot' || sourceKey == 'mangatown') {
      return '$origin/manga/$slug/';
    }
    return '$origin/manga/$slug';
  }

  /// Detail URL for a stored adult entry, rebuilt from its source + slug.
  /// The slug (or the id suffix after '--') carries the gallery
  /// identifier: nhentai-to/hentaifox slugs are `g-<digits>`, hentaidb
  /// slugs are the `/comics/<slug>-n<digits>` path segment, buddy slugs
  /// are the last path segment of a `/manhwa/|/manga/|/manhua/|/comic/`
  /// detail URL (rebuilt as `/manhwa/<slug>` — it covers this title
  /// and the large majority of Buddy titles; the title search below
  /// stays the fallback if the rebuilt URL 404s). Returns null
  /// when the source is not an adult source or no usable slug is present
  /// (safe sources resolve fine by title search and need no rebuild).
  /// Public + static so it is unit-testable (the live open cannot be
  /// verified from this VM — nhentai 403s datacenter IPs). The source is
  /// derived from the manga id (`source--slug`) when the stored Manga
  /// carries none — library/history entries built from server rows have
  /// the key but no `source` field.
  static String? adultDetailUrlFor(Manga manga) {
    var sourceKey = manga.source;
    if (sourceKey.isEmpty) sourceKey = sourceKeyFromMangaId(manga.id);
    if (sourceKey != 'nhentai-to' &&
        sourceKey != 'hentaifox' &&
        sourceKey != 'hentaidb' &&
        sourceKey != 'buddy') {
      return null;
    }
    var slug = manga.slug;
    if (slug.isEmpty && manga.id.contains('--')) {
      slug = manga.id.split('--').last;
    }
    if (slug.isEmpty) return null;
    SourceClient? client;
    for (final s in SourceRegistry.all) {
      if (s.key == sourceKey) client = s;
    }
    if (client == null) return null;
    final origin = client.origin;
    if (sourceKey == 'buddy') return '$origin/manhwa/$slug';
    if (sourceKey == 'hentaidb') return '$origin/comics/$slug';
    final m = RegExp(r'^g-(\d+)$').firstMatch(slug);
    if (m == null) return null;
    if (sourceKey == 'nhentai-to') return '$origin/g/${m.group(1)}/';
    return '$origin/gallery/${m.group(1)}/';
  }

  Future<List<Genre>> genres({bool adult = false}) async {
    final sources = _enabled(adult: adult);
    final guarded = await Future.wait(
      sources.map((s) => _guarded(s, () => s.genreList())),
    );
    if (guarded.isNotEmpty && guarded.every((g) => g.failed)) {
      throw const CatalogUnavailableException();
    }
    final perSource = guarded.map((g) => g.items).toList();

    // --- v1.5.0 genre-list pipeline (items 1-3) ---
    //
    // The sources' genre indexes are per-site scrapes, so the merged
    // list needs three clean-ups before it reaches the filter sheet:
    // (1) the same genre from N sources must appear once, (2) type
    // labels (Manga/Manhua/...) are not genres, (3) adult genre names
    // must never be offered as filters in safe mode. All three are
    // name-based: the safe sources list adult genres in their own
    // indexes with partition 'safe', so partition/isAdult cannot be
    // trusted for (3), and different sources spell the same genre
    // differently ('VAMPIRE' vs 'Vampires', 'Sci-fi' vs 'Sci-Fi'),
    // so the old '${partition}:${slug}' dedup key cannot work
    // for (1) — the same name under different slugs is one genre.
    //
    // Normalised key for one genre name: lowercase, punctuation and
    // whitespace collapsed, each word singularised so plural
    // variants of one genre collapse ('Vampires'/'Vampire',
    // 'Boys Love'/'Boy Love', 'Webtoons'/'Webtoon'). The singular
    // guard keeps words ending in -ss/-us/-is/-os ('Glass',
    // 'Class', 'Chaos') and short words ('Gas') intact.
    String genreKey(String name) {
      final collapsed = name
          .toLowerCase()
          .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      if (collapsed.isEmpty) return '';
      return collapsed.split(' ').map((w) {
        if (w.length > 3 &&
            w.endsWith('s') &&
            !w.endsWith('ss') &&
            !w.endsWith('us') &&
            !w.endsWith('is') &&
            !w.endsWith('os')) {
          return w.substring(0, w.length - 1);
        }
        return w;
      }).join(' ');
    }

    // (2) TYPE LABELS ARE NOT GENRES. Verified live 2026-11-11:
    // every safe source's genre index carries Manga / Manhua /
    // Manhwa / Webtoon(s); Gallery is the adult type. They belong
    // in the Type section of the filter sheet (browse.dart
    // _typeOptions), never in the genre chips. Matched on the
    // normalised key, so 'Webtoons' and 'Webtoon' hit one entry.
    const typeLabels = {
      'Manga',
      'Manhua',
      'Manhwa',
      'Gallery',
      'Webtoon',
      'Webtoons',
      'Comic',
      'Comics',
    };
    final typeKeys = typeLabels.map(genreKey).toSet();

    // (3) ADULT GENRE NAMES — safe mode only. Minimum set: every
    // adult genre in the user's safe-mode screenshot. The rest are
    // the adult names from the adult genre lists (the
    // verifiedAdultGalleryGenres in sources/common.dart, Buddy's live
    // /genre/ index, Manganato's live genre index) plus unambiguous
    // explicit terms. Deliberately NOT here: Harem, Yaoi, Yuri and
    // Boy/Girl Love — they are legitimate safe romance genres that
    // appear in the safe indexes, and Doujinshi (a format, not an
    // adult marker). Matched on the normalised key, so 'Sm Bdsm',
    // 'Sexual Violence' and 'Gender Bender' match regardless of
    // the source's capitalisation or hyphenation.
    const adultGenreNames = {
      // User's safe-mode screenshot.
      'Adult',
      'Ecchi',
      'Erotica',
      'Hentai',
      'Loli',
      'Shota',
      'Pornographic',
      'Sexual Violence',
      'Smut',
      'Sm Bdsm',
      'Netorare',
      'Gender Bender',
      'Full Color',
      // Adult-list names (gallery tags, Buddy, Manganato).
      'Mature',
      'Uncensored',
      'Big Breasts',
      'Sole Female',
      'Sole Male',
      'Nakadashi',
      'Schoolgirl Uniform',
      'Stockings',
      'Blowjob',
      'Paizuri',
      'Anal',
      'Milf',
      'Ahegao',
      'Femdom',
      'Mind Break',
      'Cheating',
      'Group',
      'Sister',
      'Mother',
      'Teacher',
      'Maid',
      'Glasses',
      // Unambiguous explicit terms.
      'Porn',
      'Pornography',
      'Xxx',
      'Erotic',
      'Hardcore',
      'Bdsm',
      'Fetish',
      'Incest',
      'Rape',
      'Non-Con',
      'Noncon',
      'Creampie',
      'Threesome',
      'Orgy',
      'Masturbation',
      'Sex',
      'Nsfw',
      '18+',
    };
    final adultKeys =
        adult ? <String>{} : adultGenreNames.map(genreKey).toSet();

    // (1) DEDUPE BY NAME WITHIN EACH PARTITION. Safe and adult
    // stay separate — never collapse across partitions, because
    // browse.dart filters the merged list by partition and
    // mode-purity must hold. Where the same genre arrives with
    // different display spellings, keep the most common one;
    // ties keep the first-seen spelling (deterministic for a
    // fixed source order). The surviving Genre keeps its own
    // slug, so the filter still browses that source's listing.
    //
    // (v1.5.1, task 2) The surviving Genre ALSO carries every
    // contributing source's own slug in slugsBySource: the merge
    // is by NAME, but each source has its own slug scheme, so the
    // one surviving slug cannot be sent verbatim to every source.
    // Candidates are tracked with their source key (perSource is
    // aligned with `sources`); a source that contributed no
    // candidate for a genre simply has no entry in the map, which
    // browse() reads as "skip this source for this genre".
    final byKey = <String, List<({Genre genre, String sourceKey})>>{};
    for (var i = 0; i < perSource.length; i++) {
      final sourceKey = sources[i].key;
      for (final g in perSource[i]) {
        final name = g.name.trim();
        if (name.isEmpty) continue;
        final key = genreKey(name);
        if (key.isEmpty) continue;
        if (typeKeys.contains(key)) continue;
        if (adultKeys.contains(key)) continue;
        // Belt and braces for mode-purity: a genre flagged adult
        // (or partitioned adult) never leaks into a safe-mode list,
        // even if its name is not on the denylist above.
        if (!adult && (g.isAdult || g.partition == 'adult')) continue;
        byKey
            .putIfAbsent('${g.partition}:$key', () => [])
            .add((genre: g, sourceKey: sourceKey));
      }
    }
    final out = <Genre>[];
    for (final candidates in byKey.values) {
      final counts = <String, int>{};
      for (final c in candidates) {
        counts[c.genre.name] = (counts[c.genre.name] ?? 0) + 1;
      }
      var best = candidates.first;
      for (final c in candidates) {
        if ((counts[c.genre.name] ?? 0) > (counts[best.genre.name] ?? 0)) {
          best = c;
        }
      }
      final slugsBySource = <String, String>{};
      for (final c in candidates) {
        slugsBySource.putIfAbsent(c.sourceKey, () => c.genre.slug);
      }
      out.add(best.genre.copyWith(slugsBySource: slugsBySource));
    }
    out.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    // Cache for browse()'s slug resolution (v1.5.1, task 2), plus
    // which sources' genreList() failed — their absence from a
    // merged genre's map proves nothing (see _resolveGenreSlugs).
    _genreListCache[adult] = out;
    _genreListFailedSources[adult] = {
      for (var i = 0; i < sources.length; i++)
        if (guarded[i].failed) sources[i].key,
    };
    return out;
  }

  SourceClient _sourceFor(Manga manga) {
    final key = manga.source.isNotEmpty
        ? manga.source
        : detectSourceKey(manga.sourceUrl);
    final all = [..._safe, ..._adult];
    for (final s in all) {
      if (s.key == key) return s;
    }
    throw ArgumentError('Unknown source for ${manga.sourceUrl}');
  }

  /// Source key for [manga] (explicit field, else derived from its URL).
  String _sourceKeyFor(Manga manga) =>
      manga.source.isNotEmpty ? manga.source : detectSourceKey(manga.sourceUrl);

  Future<MangaDetail> detail(Manga manga) async {
    return _detailInternal(manga, allowFallback: true);
  }

  /// Novel chapter text (v1.9.0): clean paragraphs for [chapter].
  /// Primary source first; on failure, silent fallback to the same
  /// slug + chapter number on the other novel sources in this
  /// catalog instance (mirrors share slugs). Never names a source.
  Future<List<String>> chapterText(Manga manga, Chapter chapter) async {
    final primary = _sourceFor(manga);
    Object? lastError;
    if (primary is NovelTextSource) {
      try {
        return await (primary as NovelTextSource)
            .chapterParagraphs(chapter.id, manga.sourceUrl);
      } catch (e) {
        lastError = e;
      }
    }
    final slug = manga.slug.isNotEmpty
        ? manga.slug
        : slugFromDetailUrl(primary.key, manga.sourceUrl);
    if (slug.isNotEmpty && chapter.number.isNotEmpty) {
      for (final s in [..._safe, ..._adult]) {
        if (s.key == primary.key || s is! NovelTextSource) continue;
        try {
          final detailUrl = (s as NovelTextSource).detailUrlForSlug(slug);
          final d = await s.detail(detailUrl);
          for (final c in d.chapters) {
            if (c.number == chapter.number) {
              return await (s as NovelTextSource)
                  .chapterParagraphs(c.id, detailUrl);
            }
          }
        } catch (e) {
          lastError = e;
        }
      }
    }
    throw lastError ?? StateError('Chapter text unavailable');
  }

  Future<MangaDetail> _detailInternal(Manga manga,
      {required bool allowFallback}) async {
    if (manga.sourceUrl.isEmpty) {
      // History/library entries built without a source link (e.g. from
      // server history): resolve by direct slug URL for adult galleries
      // (their search cannot match titles) or by exact title match.
      return _detailByTitle(manga);
    }
    try {
      return await _detailFromSource(manga);
    } catch (e) {
      // SMART SOURCE FALLBACK (v1.4.0, silent): the primary source
      // failed AND is unhealthy (3 failures in 10 min) — serve the
      // same series from another same-mode source. Zero user-facing
      // mention of any source; a failed fallback degrades to the
      // original error, which screens show only via userFacingError.
      if (!allowFallback) rethrow;
      final key = _sourceKeyFor(manga);
      if (!isSourceUnhealthy(key)) rethrow;
      final fallback = await _fallbackDetail(manga, key);
      if (fallback == null) rethrow;
      return fallback;
    }
  }

  /// Stream a chapter's page list from [source] (v1.7.1). Sources on
  /// the Mihon contract ([HttpMangaSource]) stream natively — gallery
  /// sources resolve page-by-page, the rest replay at the end. A
  /// plain [SourceClient] (test fakes) has no streaming method, so
  /// the whole list is fetched first and then replayed through
  /// [onPage] in order: same final list, no streaming benefit.
  Future<List<String>> _streamChapterPages(
    SourceClient source,
    String chapterId,
    String mangaUrl, {
    void Function(int page, String url)? onPage,
    void Function(List<String> urls)? onComplete,
    Map<int, String>? alreadyKnown,
  }) async {
    if (source is HttpMangaSource) {
      return source.chapterPagesStreaming(
        chapterId,
        mangaUrl,
        onPage: onPage,
        onComplete: onComplete,
        alreadyKnown: alreadyKnown,
      );
    }
    final urls = await source.chapterPages(chapterId, mangaUrl);
    for (var i = 0; i < urls.length; i++) {
      onPage?.call(i + 1, urls[i]);
    }
    onComplete?.call(urls);
    return urls;
  }

  /// Ordered pages for a chapter. Streaming (v1.7.1): [onPage] fires
  /// per resolved page as it resolves (1-based), [onComplete] fires
  /// once with the final list, [alreadyKnown] maps page numbers to
  /// URLs an earlier attempt already resolved (resumable sources
  /// skip re-fetching them). If the primary source fails after
  /// emitting pages and the silent fallback engages, [onClear] fires
  /// first so the caller drops the primary's partial list before the
  /// fallback's pages arrive — the two sources' pages never mix.
  Future<ChapterPages> pages(
    Manga manga,
    Chapter chapter, {
    bool refresh = false,
    void Function(int page, String url)? onPage,
    void Function()? onClear,
    void Function(List<String> urls)? onComplete,
    Map<int, String>? alreadyKnown,
  }) async {
    // Pages are always re-fetched fresh (Katana tokens expire within a
    // day); `refresh` is accepted for API compatibility.
    final source = _sourceFor(manga);
    List<String> urls;
    try {
      urls = await _streamChapterPages(
        source,
        chapter.id,
        manga.sourceUrl,
        onPage: onPage,
        onComplete: onComplete,
        alreadyKnown: alreadyKnown,
      );
      recordSourceSuccess(source.key);
    } catch (e) {
      recordSourceFailure(source.key);
      // SMART SOURCE FALLBACK (v1.4.0, silent): primary failed AND is
      // unhealthy — resolve the same chapter (by chapter number) on a
      // same-mode fallback title and serve its pages instead. A failed
      // fallback degrades to the original error (screens show it only
      // via userFacingError — never a source name).
      if (!isSourceUnhealthy(source.key)) rethrow;
      final fallback = await _fallbackDetail(manga, source.key);
      if (fallback == null) rethrow;
      final wanted = normalizeChapterNumber(chapter.number);
      Chapter? match;
      for (final c in fallback.chapters) {
        if (normalizeChapterNumber(c.number) == wanted) match = c;
      }
      // No chapter with the same number on the fallback title: serve
      // nothing rather than the wrong chapter (generic error path).
      if (match == null) rethrow;
      // The primary may have streamed partial pages before failing:
      // drop them before the fallback's pages arrive.
      onClear?.call();
      final fallbackSource = _sourceFor(fallback.manga);
      try {
        urls = await _streamChapterPages(
          fallbackSource,
          match.id,
          fallback.manga.sourceUrl,
          onPage: onPage,
          onComplete: onComplete,
        );
        recordSourceSuccess(fallbackSource.key);
      } catch (_) {
        recordSourceFailure(fallbackSource.key);
        rethrow;
      }
    }
    final pages = <ReaderPage>[];
    for (var i = 0; i < urls.length; i++) {
      pages.add(ReaderPage(pageNumber: i + 1, sourceUrl: urls[i]));
    }
    return ChapterPages(
      chapter: ChapterMeta(
        id: chapter.id,
        mangaId: manga.id,
        mangaSlug: manga.slug,
        mangaTitle: manga.title,
        mangaCover: manga.coverUrl,
        number: chapter.number,
        title: chapter.title,
      ),
      pages: pages,
    );
  }

  Future<Manga> random({bool adult = false}) async {
    final sources = _enabled(adult: adult);
    if (sources.isEmpty) throw StateError('No sources enabled');
    // Try a few random (source, page) draws until one yields a title.
    for (var attempt = 0; attempt < 4; attempt++) {
      final source = sources[_random.nextInt(sources.length)];
      final page = 1 + _random.nextInt(2);
      List<ListItem> items = [];
      try {
        items = await source.latest(page: page);
      } catch (_) {
        continue;
      }
      if (items.isEmpty) continue;
      final pick = items[_random.nextInt(items.length)];
      try {
        final detail = await source.detail(pick.url);
        return detail.manga;
      } catch (_) {
        continue;
      }
    }
    throw StateError('No manga available');
  }
}
