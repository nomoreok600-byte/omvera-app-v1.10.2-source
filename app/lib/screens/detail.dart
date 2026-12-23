import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../adult_confirm_dialog.dart';
import '../api.dart';
import '../comments.dart';
import '../download_settings.dart';
import '../downloads.dart';
import '../fx.dart';
import '../image_scraper.dart';
import '../models.dart';
import '../novels/novel_downloads.dart';
import '../novels/novel_reader.dart';
import '../offline_banner.dart';
import '../read_state.dart';
import '../similar_series.dart';
import '../sources/common.dart';
import '../store.dart';
import '../theme.dart';
import '../widgets.dart';
import 'reader.dart';

/// Format an absolute display date — "Nov 8, 2026".
///
/// Accepts ISO dates / datetimes (what the source parsers normalise to),
/// epoch seconds / milliseconds, month-name forms ("Mar-06-2020",
/// "12 Mar 2024", "April 6, 2026"), slash dates and relative forms
/// ("Today", "19 years ago"). Returns '' when the input is absent or
/// unparseable, so callers can hide the date instead of showing junk.
String formatDisplayDate(String? input) {
  if (input == null) return '';
  final t = input.trim();
  if (t.isEmpty) return '';
  final parsed = DateTime.tryParse(t) ?? _parseDisplayDateFallback(t);
  if (parsed == null) return '';
  const months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  return '${months[parsed.month - 1]} ${parsed.day}, ${parsed.year}';
}

DateTime? _parseDisplayDateFallback(String t) {
  final now = DateTime.now();
  final low = t.toLowerCase();
  if (low == 'today') return now;
  if (low == 'yesterday') return now.subtract(const Duration(days: 1));
  if (RegExp(r'^\d{10}$').hasMatch(t)) {
    return DateTime.fromMillisecondsSinceEpoch(int.parse(t) * 1000);
  }
  if (RegExp(r'^\d{13}$').hasMatch(t)) {
    return DateTime.fromMillisecondsSinceEpoch(int.parse(t));
  }
  final rel = RegExp(r'(\d+)\s+(year|month|week|day)s?\s+ago').firstMatch(low);
  if (rel != null) {
    final n = int.tryParse(rel.group(1)!) ?? 0;
    return switch (rel.group(2)!) {
      'year' => DateTime(now.year - n, now.month, now.day),
      'month' => DateTime(now.year, now.month - n, now.day),
      'week' => now.subtract(Duration(days: n * 7)),
      _ => now.subtract(Duration(days: n)),
    };
  }
  const months = {
    'jan': 1,
    'january': 1,
    'feb': 2,
    'february': 2,
    'mar': 3,
    'march': 3,
    'apr': 4,
    'april': 4,
    'may': 5,
    'jun': 6,
    'june': 6,
    'jul': 7,
    'july': 7,
    'aug': 8,
    'august': 8,
    'sep': 9,
    'sept': 9,
    'september': 9,
    'oct': 10,
    'october': 10,
    'nov': 11,
    'november': 11,
    'dec': 12,
    'december': 12,
  };
  const mon =
      r'(Jan(?:uary)?|Feb(?:ruary)?|Mar(?:ch)?|Apr(?:il)?|May|Jun(?:e)?|'
      r'Jul(?:y)?|Aug(?:ust)?|Sep(?:t(?:ember)?)?|Oct(?:ober)?|'
      r'Nov(?:ember)?|Dec(?:ember)?)';
  DateTime? checked(int y, int m, int d) {
    if (y < 1900 || y > 2100 || m < 1 || m > 12 || d < 1 || d > 31) {
      return null;
    }
    return DateTime(y, m, d);
  }

  var m = RegExp('$mon[\\s\\-]+(\\d{1,2})(?:st|nd|rd|th)?,?\\s+(\\d{4})',
          caseSensitive: false)
      .firstMatch(t);
  if (m != null) {
    return checked(int.parse(m.group(3)!), months[m.group(1)!.toLowerCase()]!,
        int.parse(m.group(2)!));
  }
  m = RegExp('(\\d{1,2})(?:st|nd|rd|th)?\\s+$mon\\s+(\\d{4})',
          caseSensitive: false)
      .firstMatch(t);
  if (m != null) {
    return checked(int.parse(m.group(3)!), months[m.group(2)!.toLowerCase()]!,
        int.parse(m.group(1)!));
  }
  m = RegExp(r'(\d{1,2})/(\d{1,2})/(\d{4})').firstMatch(t);
  if (m != null) {
    final a = int.parse(m.group(1)!);
    final b = int.parse(m.group(2)!);
    final y = int.parse(m.group(3)!);
    // First > 12 must be the day (DD/MM); otherwise assume MM/DD.
    return a > 12 ? checked(y, b, a) : checked(y, a, b);
  }
  return null;
}

/// Compact count — 999, 1.5K, 302K, 3.4M.
String formatCount(int value) {
  String trimNum(double v) {
    final s = v.toStringAsFixed(1);
    return s.endsWith('.0') ? s.substring(0, s.length - 2) : s;
  }

  if (value >= 1000000) return '${trimNum(value / 1000000)}M';
  if (value >= 1000) return '${trimNum(value / 1000)}K';
  return '$value';
}

/// Title detail: takes the Manga itself (the catalog resolves the source
/// page from it) — no slug-based lookup.
class DetailScreen extends StatefulWidget {
  final Manga manga;

  /// Hero tag override (v1.7.3): must match the tag of the card that was
  /// tapped, so the cover still flies to detail. Callers that render a
  /// title more than once (Home sections) pass the section-scoped tag;
  /// everyone else omits it and the default 'cover-<id>' applies.
  final String? heroTag;

  /// Persisted series info (v1.7.7): when set, the page renders this
  /// immediately with NO network — the Downloads list opens series
  /// this way so the info page works fully offline. The banner's
  /// Retry still loads live.
  final MangaDetail? initialDetail;

  const DetailScreen(
      {super.key, required this.manga, this.heroTag, this.initialDetail});

  @override
  State<DetailScreen> createState() => _DetailScreenState();
}

class _DetailScreenState extends State<DetailScreen> {
  bool get _isNovel => isNovelManga(widget.manga);
  bool _isDownloaded(String chapterId) => _isNovel
      ? NovelDownloads.instance.isDownloaded(chapterId)
      : DownloadManager.instance.isDownloaded(chapterId);
  bool _isActiveDownload(String chapterId) => _isNovel
      ? NovelDownloads.instance.isActive(chapterId)
      : DownloadManager.instance.isActive(chapterId);

  /// Hard deadline for ONE detail load (v1.4.7, Issue 1; raised 60s →
  /// 90s in v1.7.1): the detail fetch has no deadline of its own. Each
  /// individual source fetch is 40s-bounded, but the catalog stacks
  /// them — primary 40s + (when the source is unhealthy) up to 3
  /// fallback searches at 40s each + fallback detail, or the
  /// title-resolution path (direct URL + two sequential searches +
  /// recursive detail), or Manganato's paginated chapter API (up to 5
  /// pages at 40s each) — so a stalled title could sit on the skeleton
  /// for several minutes with no progress and no retry. The chapter
  /// list lives on this screen, so "chapters not loading" is
  /// experienced here. At the deadline the screen gives up and shows
  /// the saved copy (or the error state with Retry); retrying re-runs
  /// the fetch, which is how a slow-but-alive source eventually wins.
  /// The screen can never sit on shimmer past the deadline.
  ///
  /// Why 90s (v1.7.1): a failed load is no longer catastrophic — the
  /// saved chapter list (see [saveChapterList]) means the screen still
  /// shows real chapters on failure — but a successful live load is
  /// still strictly better (fresh list + synopsis + genres). 90s
  /// catches the band 60s misses: the reported Katana page is 67 KB,
  /// which needs 67s at 1 KB/s and 90s at ~0.75 KB/s, both speeds the
  /// user actually sees. Slower than that, no reasonable deadline
  /// helps (67 KB at 0.30 KB/s needs ~3.5 min) — the saved list
  /// covers those cases instead. The extra 30s of shimmer only
  /// applies to loads that would have failed anyway.
  static const _kDetailLoadTimeout = Duration(seconds: 90);

  MangaDetail? _detail;
  bool _loading = true;
  bool _error = false;
  bool _adultBlocked = false;
  int _loadGeneration = 0;
  String? _errorDetail;
  bool _bookmarked = false;
  bool _bookmarkBusy = false;
  bool _synopsisExpanded = false;

  /// "More like this" (v1.8.3): loaded after the main detail,
  /// hidden entirely when empty/failed/offline.
  List<Manga> _similar = const [];

  /// Chapter selection mode (v1.7.7): tap rows to select chapters
  /// for download. [_rangeAnchorId] is the first tap in range mode.
  bool _selecting = false;
  ChapterSelection _selection = const ChapterSelection();
  String? _rangeAnchorId;
  bool _rangeMode = false;
  bool _autoDownload = false;

  /// Reading status for this title (v1.5.2): shown as a pill under
  /// the action row once the title is bookmarked, and changeable
  /// from this screen (previously only the Library tab could change
  /// it). Null until the detail has loaded.
  String? _readingStatus;

  /// Chapter-list sort (v1.5.2): newest-first by default; the
  /// Chapters header toggles to oldest-first. The underlying data
  /// stays oldest→newest — only the display order flips, so Start
  /// Reading (oldest chapter) and Resume are unaffected.
  bool _chaptersNewestFirst = true;

  /// Snapshot fallback (v1.5.0, item 5): true when [_detail] is the
  /// locally saved copy because the live fetch failed — the screen
  /// then shows the saved-copy banner + Retry instead of the error
  /// state. [_snapshotChapterId] is the last-read chapter from the
  /// snapshot (null when unknown), powering the Resume button.
  bool _showingSnapshot = false;
  String? _snapshotChapterId;

  /// Saved chapter list (v1.7.1): true when the snapshot detail's
  /// chapters came from the persisted list of a previous successful
  /// live load (see [AppStore.savedChapterList]) rather than the live
  /// fetch — the screen then says so under the Chapters header, since
  /// the list may be out of date.
  bool _savedChaptersUsed = false;

  /// Plain friendly text for a failed detail load. Raw exception text
  /// must never reach the user (userFacingError returns null for it);
  /// this is the fallback shown instead.
  static const _kFriendlyLoadError = "This title couldn't be loaded right now.";

  /// Chapter pagination (v1.8.7, user: 20/25 per page, not 50):
  /// long series paginate 25 chapters per page with range chips
  /// (1-25, 26-50, ... by actual chapter numbers in display order),
  /// prev/next, and jump-to-chapter. [_chapterPage] null = auto:
  /// the page containing the last-read/next chapter when resuming,
  /// else the first page in the current sort order. Short series
  /// (<= 25) show no pagination UI at all. Selection/read/download
  /// state is keyed by chapter id, so it works across pages.
  static const _kChapterPageSize = 25;
  int? _chapterPage;
  final TextEditingController _jumpController = TextEditingController();

  @override
  void initState() {
    super.initState();
    unawaited(DownloadManager.instance.init());
    unawaited(DownloadSettings.autoForSeries(widget.manga.id).then((v) {
      if (mounted) setState(() => _autoDownload = v);
    }));
    final initial = widget.initialDetail;
    // Adult gate (v1.8.2): an adult title must not render from a
    // cached/offline copy while the app is in Safe mode.
    if ((initial?.manga.isAdult ?? widget.manga.isAdult) &&
        !context.read<AppStore>().adult) {
      _loading = false;
      _adultBlocked = true;
      return;
    }
    if (initial != null) {
      // Offline series page: render persisted info, zero network.
      _detail = initial;
      _loading = false;
      _showingSnapshot = true;
      _savedChaptersUsed = initial.chapters.isNotEmpty;
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        final store = context.read<AppStore>();
        _bookmarked = await store.inLibrary(initial.manga.id);
        if (mounted) {
          setState(() {
            _readingStatus = store.libraryStatusFor(initial.manga.id);
          });
        }
      });
    } else {
      _load();
    }
  }

  Future<void> _load() async {
    final store = context.read<AppStore>();
    final generation = ++_loadGeneration;
    if (widget.manga.isAdult && !store.adult) {
      setState(() {
        _loading = false;
        _adultBlocked = true;
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = false;
      _adultBlocked = false;
      _errorDetail = null;
      _showingSnapshot = false;
      _snapshotChapterId = null;
      _savedChaptersUsed = false;
      // Fresh load = auto chapter page (resume page, v1.8.7).
      _chapterPage = null;
      _similar = const [];
    });
    // History/library entries arrive without a sourceUrl, which forces
    // the catalog's title-search fallback — a lookup that cannot work
    // for titles whose stored title differs from the source's own
    // title (v1.5.0, item 5). Enrich from the local snapshot first
    // (continue-reading / bookmarks carry the full source URL), so the
    // fetch goes direct whenever the app has ever opened this title.
    final manga = store.mangaWithLocalSource(widget.manga);
    try {
      final d = await store.catalog.detail(manga).timeout(_kDetailLoadTimeout);
      if (!mounted || generation != _loadGeneration) return;
      // A fallback copy can be an adult title even when the request
      // was not flagged — never render it in Safe mode (v1.8.2).
      if (d.manga.isAdult && !store.adult) {
        setState(() {
          _loading = false;
          _adultBlocked = true;
        });
        return;
      }
      setState(() {
        _detail = d;
        _loading = false;
        _showingSnapshot = false;
        _snapshotChapterId = null;
        _savedChaptersUsed = false;
      });
      // Save the chapter list (v1.7.1): a later failed load shows
      // this list instead of "0 chapters". Saved under the live id,
      // and under the requested id too when the catalog silently fell
      // back to another source's copy of the same series (the ids
      // differ then, but the list belongs to the title the user asked
      // about). Awaited: a prefs write is milliseconds, and it makes
      // the save deterministic for tests. Fresh always wins — the
      // next successful load replaces this list. The title rides
      // along (v1.7.4) so a later lookup can find the list by
      // normalized title when the manga key differs.
      await store.saveChapterList(d.manga.id, d.chapters, title: d.manga.title);
      if (widget.manga.id.isNotEmpty && widget.manga.id != d.manga.id) {
        await store.saveChapterList(widget.manga.id, d.chapters,
            title: widget.manga.title);
      }
      // View event (v1.4.0): one detail event per manga per session,
      // fire-and-forget — never blocks, never shows errors.
      store.viewEvents.recordDetail(d.manga.id, title: d.manga.title);
      unawaited(_loadSimilar(d, generation));
      // Keep the offline series copy fresh (v1.7.7) for series with
      // downloads, so new chapters appear in the offline list too.
      final dm = DownloadManager.instance;
      if (dm.isReady &&
          (dm.downloadedChapters.any((c) => c.mangaId == d.manga.id) ||
              dm.seriesInfoFor(d.manga.id) != null)) {
        unawaited(dm.saveSeriesInfo(d));
      }
      _bookmarked = await store.inLibrary(d.manga.id);
      if (mounted) {
        setState(() {
          _readingStatus = store.libraryStatusFor(d.manga.id);
        });
      }
    } on TimeoutException {
      if (generation != _loadGeneration) return;
      // The detail load hit its deadline (a stalled source fetch, or
      // the catalog's stacked fallback chain — see
      // _kDetailLoadTimeout). Never sit on shimmer: fall back to the
      // saved copy when one exists, else show the error state with
      // Retry. The user-facing text is fixed here, not passed through
      // userFacingError: the raw TimeoutException text
      // ("TimeoutException after 0:01:30...") is techy noise.
      if (!mounted) return;
      await _showLoadFailure(store, 'Loading timed out. Please try again.');
    } on ApiException catch (e) {
      if (!mounted || generation != _loadGeneration) return;
      if (e.code == 'ADULT_REQUIRED') {
        setState(() {
          _loading = false;
          _adultBlocked = true;
        });
        return;
      }
      await _showLoadFailure(
          store, userFacingError(e.message) ?? _kFriendlyLoadError);
    } catch (e) {
      if (!mounted || generation != _loadGeneration) return;
      await _showLoadFailure(store, userFacingError(e) ?? _kFriendlyLoadError);
    }
  }

  /// A live detail load just failed: show the locally saved copy when
  /// the device holds one (title/cover as last known, plus Resume when
  /// the last-read chapter is known), instead of failing entirely —
  /// the user JUST read this title, so its data is local. Only when
  /// there is nothing saved at all does the screen show the friendly
  /// error state with Retry. [message] is already user-safe (a fixed
  /// string, or userFacingError output with the friendly fallback).
  Future<void> _showLoadFailure(AppStore store, String message) async {
    if (!mounted) return;
    // Downloaded series info (v1.7.7) is the richest offline copy:
    // full metadata + chapter list. Prefer it over the snapshot.
    await DownloadManager.instance
        .init()
        .timeout(const Duration(seconds: 3), onTimeout: () {});
    final offline = _isNovel
        ? NovelDownloads.instance.offlineDetailFor(widget.manga.id)
        : DownloadManager.instance.offlineDetailFor(widget.manga.id);
    if (offline != null && offline.manga.isAdult && !store.adult) {
      if (mounted) {
        setState(() {
          _loading = false;
          _adultBlocked = true;
        });
      }
      return;
    }
    if (offline != null && mounted) {
      setState(() {
        _loading = false;
        _error = false;
        _detail = offline;
        _showingSnapshot = true;
        _savedChaptersUsed = offline.chapters.isNotEmpty;
      });
      _bookmarked = await store.inLibrary(offline.manga.id);
      if (mounted) {
        setState(() {
          _readingStatus = store.libraryStatusFor(offline.manga.id);
        });
      }
      store.noteLoadFailed();
      return;
    }
    final snap = store.localDetailSnapshot(widget.manga);
    if (snap != null && snap.manga.isAdult && !store.adult) {
      setState(() {
        _loading = false;
        _adultBlocked = true;
      });
      return;
    }
    if (snap != null) {
      // Saved chapter list (v1.7.1): when this title loaded live
      // before, its chapters are persisted — show them, honestly
      // marked as the saved copy (see the note under the Chapters
      // header). When there is no saved list, the list stays empty
      // and the screen says so, exactly as before. The lookup
      // (v1.7.4) falls back to the normalized title when the manga
      // key differs — the same series saved under another source's
      // key still shows its chapters.
      final savedChapters = store.savedChapterListFor(snap.manga);
      setState(() {
        _loading = false;
        _error = false;
        _detail = MangaDetail(
          manga: snap.manga,
          genres: const [],
          chapters: savedChapters ?? const [],
          author: '',
          synopsis: '',
          ratingCount: 0,
        );
        _showingSnapshot = true;
        _savedChaptersUsed = savedChapters != null && savedChapters.isNotEmpty;
        _snapshotChapterId = snap.chapterId.isNotEmpty ? snap.chapterId : null;
      });
      _bookmarked = await store.inLibrary(snap.manga.id);
      if (mounted) {
        setState(() {
          _readingStatus = store.libraryStatusFor(snap.manga.id);
        });
      }
      store.noteLoadFailed();
      return;
    }
    setState(() {
      _loading = false;
      _error = true;
      _errorDetail = message;
    });
    // Re-probe connectivity so the offline banner appears promptly
    // when the device is offline (v1.4.1 offline fix).
    store.noteLoadFailed();
  }

  /// Resume the last-read chapter from the saved copy. The chapter list
  /// is unknown (the snapshot has no chapters), so the reader opens
  /// with just this chapter: page loading needs only the chapter id +
  /// the manga's source URL, both of which the snapshot carries.
  void _openSnapshotChapter() {
    final d = _detail;
    final chapterId = _snapshotChapterId;
    if (d == null || chapterId == null || chapterId.isEmpty) return;
    final number = chapterNumberFromId(chapterId);
    final ch = Chapter(
      id: chapterId,
      mangaId: d.manga.id,
      number: number,
      title: number.isNotEmpty ? 'Chapter $number' : 'Last read chapter',
    );
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => _isNovel
          ? NovelReaderScreen(
              manga: d.manga,
              chapter: ch,
              allChapters: [ch],
              openedFromDetail: true,
            )
          : ReaderScreen(
              manga: d.manga,
              chapter: ch,
              allChapters: [ch],
              openedFromDetail: true,
            ),
    ));
  }

  /// Saved-copy banner (v1.5.0, item 5): shown at the top of the detail
  /// when the live page could not be reached — honest, non-alarming,
  /// with a Retry to refresh live.
  Widget _snapshotBanner() {
    return GlassPanel(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      glowColor: const Color(0xFFE3B341),
      child: Row(
        children: [
          const Icon(Icons.cloud_off_outlined,
              size: 20, color: Color(0xFFE3B341)),
          const SizedBox(width: 12),
          const Expanded(
            child: Text(
              'Showing your saved copy — the live page couldn\'t be '
              'reached.',
              style:
                  TextStyle(color: XcomixTheme.text, fontSize: 14, height: 1.4),
            ),
          ),
          TextButton(
            onPressed: _load,
            child: const Text('Retry'),
          ),
        ],
      ),
    );
  }

  Future<void> _toggleBookmark() async {
    final store = context.read<AppStore>();
    final d = _detail;
    if (d == null || _bookmarkBusy) return;
    setState(() => _bookmarkBusy = true);
    try {
      final now = await store.toggleBookmark(d.manga);
      if (mounted) {
        setState(() {
          _bookmarked = now;
          _readingStatus = now ? store.libraryStatusFor(d.manga.id) : null;
        });
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text('Could not update bookmark. Try again.')),
        );
      }
    } finally {
      if (mounted) setState(() => _bookmarkBusy = false);
    }
  }

  /// Copy the title's link to the clipboard (v1.5.2): the detail
  /// screen previously had NO share affordance at all. No share
  /// plugin is in the dependency set, so copy-link is the share —
  /// the URL is the title's own page, never a source name in prose.
  Future<void> _shareTitle() async {
    final d = _detail;
    if (d == null) return;
    final url = d.manga.sourceUrl;
    if (url.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No link to share for this title.')),
      );
      return;
    }
    try {
      await Clipboard.setData(ClipboardData(text: url));
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not copy the link.')),
      );
      return;
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Link copied')),
    );
  }

  /// Reading-status picker (v1.5.2): the same four statuses as the
  /// Library tab's picker, opened from the status pill under the
  /// action row. Saved by the store (local first, server best-effort
  /// when logged in); the pill updates immediately.
  Future<void> _showStatusSheet() async {
    final d = _detail;
    final current = _readingStatus;
    if (d == null || current == null) return;
    final picked = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: XcomixTheme.background2,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => SafeArea(
        key: const Key('detail-status-sheet'),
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
                cleanText(d.manga.title),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: XcomixTheme.titleMedium,
              ),
              const SizedBox(height: 4),
              const Text(
                'Reading status',
                style: TextStyle(fontSize: 12, color: XcomixTheme.dimText),
              ),
              const SizedBox(height: 8),
              for (final s in kReadingStatuses)
                ListTile(
                  leading: Icon(
                    _statusIcon(s),
                    color: s == current
                        ? XcomixTheme.crimson
                        : XcomixTheme.dimText,
                  ),
                  title: Text(
                    readingStatusLabel(s),
                    style: const TextStyle(
                        color: XcomixTheme.text, fontWeight: FontWeight.w600),
                  ),
                  trailing: s == current
                      ? const Icon(Icons.check, color: XcomixTheme.crimson)
                      : null,
                  onTap: () => Navigator.pop(ctx, s),
                ),
            ],
          ),
        ),
      ),
    );
    if (picked == null || picked == current || !mounted) return;
    final store = context.read<AppStore>();
    await store.setLibraryStatus(d.manga, picked);
    if (mounted) setState(() => _readingStatus = picked);
  }

  IconData _statusIcon(String status) {
    switch (normalizeReadingStatus(status)) {
      case 'plan':
        return Icons.schedule_outlined;
      case 'complete':
        return Icons.check_circle_outline;
      case 'dropped':
        return Icons.cancel_outlined;
      case 'reading':
      default:
        return Icons.auto_stories_outlined;
    }
  }

  void _openChapter(Chapter ch) {
    final d = _detail!;
    final store = context.read<AppStore>();
    // Offline saved copy: a chapter that is not downloaded needs a
    // connection — say so cleanly instead of opening the reader
    // into a network stall (v1.7.7).
    if (_showingSnapshot && store.offline && !_isDownloaded(ch.id)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content:
              Text('This chapter is not downloaded — it needs a connection.'),
        ),
      );
      return;
    }
    // Newest-first list is shown; reader handles prev/next via chapter ids.
    Navigator.of(context)
        .push(MaterialPageRoute(
      builder: (_) => _isNovel
          ? NovelReaderScreen(
              manga: d.manga,
              chapter: ch,
              allChapters: d.chapters,
              openedFromDetail: true,
            )
          : ReaderScreen(
              manga: d.manga,
              chapter: ch,
              allChapters: d.chapters,
        // The reader's "Series" button pops back to this page instead
        // of pushing a duplicate detail page (and works offline).
        openedFromDetail: true,
      ),
    ))
        .then((_) async {
      // Refresh bookmark + read dimming: the reader marks the
      // chapter read on open, so the list dims it immediately.
      final b = await store.inLibrary(d.manga.id);
      if (mounted) setState(() => _bookmarked = b);
    });
  }

  /// Genre names for the chips: the detail's own list first, falling back
  /// to the genre names carried on the Manga itself.
  List<String> _genreNames(MangaDetail d) {
    if (d.genres.isNotEmpty) return d.genres.map((g) => g.name).toList();
    return d.manga.genres;
  }

  /// 'Unknown' is a parser placeholder, not a real author — hide it
  /// everywhere, like any other absent field.
  bool _hasAuthor(String author) =>
      author.isNotEmpty && author.toLowerCase() != 'unknown';

  /// Best "last updated" date for the title: the source's own updated
  /// label first, then the newest chapter's release date.
  String _updatedDisplay(MangaDetail d) {
    final fromManga = d.manga.updatedAt ?? d.manga.lastChapterAt;
    if (fromManga != null && fromManga.isNotEmpty) {
      final f = formatDisplayDate(fromManga);
      if (f.isNotEmpty) return f;
    }
    if (d.chapters.isNotEmpty) {
      return formatDisplayDate(d.chapters.last.createdAt);
    }
    return '';
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AppStore>();
    return Scaffold(
      // v1.8.9 audit: mode-aware page background (was always the
      // Safe navy, seaming against the Adult theme).
      backgroundColor:
          store.adult ? XcomixTheme.adultBackground : XcomixTheme.background,
      // Selection mode (v1.7.8): the Download action lives in a
      // sticky bottom bar, always reachable while scrolling the
      // chapter list — not a giant button inside the panel that
      // pushed every chapter off screen.
      bottomNavigationBar: _selecting && _detail != null
          ? _selectionBottomBar(_detail!, store.adult)
          : null,
      // Offline banner (v1.3.2) sits above the detail content on every
      // state — loading, error, or loaded — with Retry reloading it.
      body: Column(
        children: [
          OfflineBanner(onRetry: _load),
          Expanded(
            child: _loading
                ? _loadingSkeleton()
                : _adultBlocked
                    ? _adultGate(context)
                    : _error || _detail == null
                        ? EmptyState(
                            message: 'Could not load this title.',
                            detail: _errorDetail,
                            onRetry: _load)
                        : _buildDetail(context),
          ),
        ],
      ),
    );
  }

  Widget _adultGate(BuildContext context) {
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
              const Text('This title is marked 18+.',
                  textAlign: TextAlign.center, style: XcomixTheme.titleMedium),
              const SizedBox(height: 8),
              const Text('Turn on 18+ mode to view it.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: XcomixTheme.dimText, fontSize: 14)),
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
                  _load();
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Collapsing hero: full-bleed cover in the same Hero as the grid card,
  /// gradient scrims fading into the background, title + source badge
  /// overlaid at the bottom. The cover/title come from widget.manga so the
  /// hero is already in place while the detail is still loading.
  ///
  /// Hero title size steps down with length (same thresholds as
  /// Home's hero, v1.5.2): the old displayLarge (28dp) truncated
  /// long titles after a couple of words.
  static double _heroTitleFontSize(String title) {
    if (title.length > 48) return 16;
    if (title.length > 32) return 17;
    return 19;
  }

  Widget? _localCover(Manga m) {
    final path = DownloadManager.instance.localCoverPath(m.id);
    if (path == null) return null;
    return Image.file(
      File(path),
      width: double.infinity,
      height: double.infinity,
      fit: BoxFit.cover,
      errorBuilder: (_, __, ___) => _heroFallback(m),
    );
  }

  Widget _heroSliver() {
    final m = _detail?.manga ?? widget.manga;
    final author = _detail?.author ?? '';
    // Full-size cover (v1.5.2): the listing coverUrl is a thumbnail
    // on some sources (HentaiFox thumb.jpg, ManhuaHot -175x238) —
    // heroCoverUrl recovers the full cover, exactly as Home's hero
    // does. The old code fed the raw thumbnail to the 400px hero.
    final cover = heroCoverUrl(m.coverUrl);
    final pageBg = context.read<AppStore>().adult
        ? XcomixTheme.adultBackground
        : XcomixTheme.background;
    return SliverAppBar(
      expandedHeight: 400,
      pinned: true,
      backgroundColor: pageBg,
      leading: Padding(
        padding: const EdgeInsets.only(left: 12),
        child: _glassCircleButton(
          icon: Icons.arrow_back,
          tooltip: 'Back',
          onPressed: () => Navigator.of(context).maybePop(),
        ),
      ),
      title: Text(
        cleanText(widget.manga.title),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(
            color: XcomixTheme.text, fontSize: 16, fontWeight: FontWeight.w700),
      ),
      actions: [
        if (_detail != null)
          Padding(
            key: const Key('detail-share-button'),
            padding: const EdgeInsets.only(right: 12),
            child: _glassCircleButton(
              icon: Icons.share_outlined,
              tooltip: 'Share',
              onPressed:
                  _detail!.manga.sourceUrl.isNotEmpty ? _shareTitle : null,
            ),
          ),
      ],
      flexibleSpace: FlexibleSpaceBar(
        background: Stack(
          fit: StackFit.expand,
          children: [
            Hero(
              tag: widget.heroTag ?? 'cover-${widget.manga.id}',
              // Downloaded cover file first (v1.7.7): the offline
              // series page shows its cover with zero network.
              child: _localCover(m) ??
                  ScrapedImage(
                    url: cover,
                    width: double.infinity,
                    height: double.infinity,
                    fit: BoxFit.cover,
                    cacheWidth: 720,
                    placeholderBuilder: (_) => const ShimmerBox(
                      width: double.infinity,
                      height: double.infinity,
                      radius: 0,
                    ),
                    // No-cover fallback (v1.4.1): a deliberate branded
                    // panel filling the whole hero — never a black void
                    // with a tiny logo tile.
                    errorBuilder: (_) => _heroFallback(m),
                  ),
            ),
            // Top scrim so the toolbar stays legible over the art.
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: 150,
              child: Container(
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Color(0xCC070812),
                      Color(0x66070812),
                      Colors.transparent
                    ],
                    stops: [0, 0.55, 1],
                  ),
                ),
              ),
            ),
            // Bottom scrim fading the cover into the page background.
            Positioned(
              bottom: 0,
              left: 0,
              right: 0,
              height: 280,
              child: Container(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      pageBg.withOpacity(0),
                      pageBg.withOpacity(0.55),
                      pageBg,
                    ],
                    stops: const [0, 0.55, 1],
                  ),
                ),
              ),
            ),
            Positioned(
              left: 20,
              right: 20,
              bottom: 20,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      // No source/site name is shown (v1.3.2): source
                      // tracking stays internal (adult gating). The 18+
                      // chip is the only badge here.
                      if (m.isAdult) ...[
                        _adultChip(),
                      ],
                    ],
                  ),
                  const SizedBox(height: 10),
                  // Solid near-white title (was GradientText): the
                  // gradient ends washed out over the cover art.
                  // Length step-down (v1.5.2, same as Home's hero):
                  // 19dp ≤32 chars, 17dp ≤48, 16dp above.
                  Text(
                    cleanText(m.title),
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    textScaler: MediaQuery.textScalerOf(context)
                        .clamp(maxScaleFactor: 1.15),
                    style: TextStyle(
                      fontSize: _heroTitleFontSize(cleanText(m.title)),
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.5,
                      color: XcomixTheme.titleText,
                      shadows: const [
                        Shadow(
                            color: Color(0xCC000000),
                            blurRadius: 12,
                            offset: Offset(0, 2)),
                      ],
                    ),
                  ),
                  if (_hasAuthor(author)) ...[
                    const SizedBox(height: 6),
                    Text('by $author',
                        style: const TextStyle(
                            color: XcomixTheme.dimText, fontSize: 14)),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Branded hero fallback (v1.4.1): when the cover genuinely cannot
  /// load, the 400px hero must NOT be a black void with a tiny logo
  /// tile in the middle (the user's Berserk of Gluttony screenshot).
  /// This fills the whole hero deliberately — a dark branded panel
  /// with a giant watermark initial and a large logo mark — so the
  /// screen looks designed with or without a cover. The title/author
  /// overlay still sits on top of it (a sibling in the hero Stack).
  Widget _heroFallback(Manga m) {
    final title = cleanText(m.title).trim();
    final initial = coverFallbackInitial(title) ?? 'X';
    return Container(
      color: const Color(0xFF0D1120),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Center(
            child: Text(
              initial,
              style: TextStyle(
                fontSize: 220,
                fontWeight: FontWeight.w900,
                color: Colors.white.withOpacity(0.04),
              ),
            ),
          ),
          Center(
            child: Opacity(
              opacity: 0.9,
              child: AnimatedLogo(
                adult: m.isAdult,
                logoSize: 64,
                fontSize: 20,
                letterSpacing: 4.0,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDetail(BuildContext context) {
    final d = _detail!;
    final m = d.manga;
    final chaptersNewestFirst = _chaptersNewestFirst
        ? d.chapters.reversed.toList()
        : d.chapters.toList();
    final genreNames = _genreNames(d);
    final store = context.watch<AppStore>();
    // Title-aware lookup (v1.8.2): exact-id-only matching made the
    // number fallback below dead code when the live detail id
    // differed from the continue-reading id — Resume became
    // "Start Reading" (chapter 1).
    final lastReadRaw = store.lastReadChapterIdForTitle(m);
    final String? lastReadChapterId = lastReadRaw.isEmpty ? null : lastReadRaw;
    // The chapter object for the last-read chapter (null when the user
    // has not started this title, or the chapter is no longer listed).
    // Id first; number second (v1.7.4): when the shown list came from
    // another source's copy of the same series (the title fallback),
    // the ids differ but the chapter NUMBER is the same — matching
    // by number keeps Resume pointing at the chapter the user was
    // actually reading instead of falling back to "Start Reading"
    // (which would open chapter 1).
    final resumeChapter = lastReadChapterId == null
        ? null
        : chaptersNewestFirst
                .where((c) => c.id == lastReadChapterId)
                .firstOrNull ??
            () {
              final number = chapterNumberFromId(lastReadChapterId);
              if (number.isEmpty) return null;
              return chaptersNewestFirst
                  .where((c) =>
                      c.number.isNotEmpty &&
                      normalizeChapterNumber(c.number) == number)
                  .firstOrNull;
            }();
    final updatedDisplay = _updatedDisplay(d);
    // Read-state dimming (v1.7.7): explicit marks + history +
    // last-read, resolved once per build.
    final readIds = store.readChapterIdsFor(m, d.chapters);
    final accent = XcomixTheme.modePrimary(store.adult);
    final synopsis = cleanText(d.synopsis);
    const synopsisCutoff = 320;
    final synopsisLong = synopsis.length > synopsisCutoff;
    // Chapter pagination (v1.8.7): 25 per page; auto page holds the
    // resume chapter, else first page in the current sort order.
    final totalChapters = chaptersNewestFirst.length;
    final chapterPageCount =
        (totalChapters + _kChapterPageSize - 1) ~/ _kChapterPageSize;
    final resumeIndex = resumeChapter == null
        ? -1
        : chaptersNewestFirst.indexWhere((c) => c.id == resumeChapter.id);
    final autoPage = resumeIndex >= 0 ? resumeIndex ~/ _kChapterPageSize : 0;
    final chapterPage = chapterPageCount == 0
        ? 0
        : (_chapterPage ?? autoPage).clamp(0, chapterPageCount - 1);
    final pageStart = chapterPage * _kChapterPageSize;
    final pageChapters = chaptersNewestFirst.sublist(
      pageStart,
      (pageStart + _kChapterPageSize).clamp(0, totalChapters),
    );

    return CustomScrollView(
      slivers: [
        _heroSliver(),
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Saved copy (v1.5.0, item 5): the live page could not be
                // reached, so this detail is the locally saved copy —
                // say so up front, with a Retry to refresh live.
                if (_showingSnapshot) ...[
                  _snapshotBanner(),
                  const SizedBox(height: 16),
                ],
                // Action row (v1.8.3, user layout): Start/Resume
                // FIRST as the wide primary, then a bookmark icon
                // button, then a small download icon button — one
                // row, same height, perfectly aligned. This replaces
                // the old Add-to-library/Download-series pair here
                // AND the full-width Resume button that used to sit
                // far below the synopsis.
                _actionRow(d, resumeChapter, accent),
                // Reading status (v1.5.2): once the title is in the
                // library, its status is visible and changeable here
                // — previously only the Library tab could change it.
                if (_bookmarked && _readingStatus != null) ...[
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      const Text(
                        'READING STATUS',
                        style: XcomixTheme.microLabel,
                      ),
                      const Spacer(),
                      InkWell(
                        key: const Key('detail-reading-status'),
                        onTap: _showStatusSheet,
                        borderRadius: BorderRadius.circular(999),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 5),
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
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                readingStatusLabel(_readingStatus!)
                                    .toUpperCase(),
                                style: const TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 0.5,
                                  color: Colors.white,
                                ),
                              ),
                              const SizedBox(width: 4),
                              const Icon(
                                Icons.keyboard_arrow_down,
                                size: 14,
                                color: Colors.white,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
                if (d.altTitles.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  Text(
                    'Also known as: ${d.altTitles.join(' · ')}',
                    style: const TextStyle(
                        color: XcomixTheme.dimText,
                        fontSize: 13,
                        fontStyle: FontStyle.italic,
                        height: 1.5),
                  ),
                ],
                if (updatedDisplay.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  _updatedRow(d, updatedDisplay),
                ],
                const SizedBox(height: 16),
                _infoGrid(d),
                if (_hasAuthor(d.author) || d.artists.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  GlassPanel(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 18, vertical: 6),
                    child: Column(
                      children: [
                        if (_hasAuthor(d.author))
                          _detailRow('Author', d.author),
                        if (_hasAuthor(d.author) && d.artists.isNotEmpty)
                          const Divider(
                              height: 1, color: XcomixTheme.glassBorder),
                        if (d.artists.isNotEmpty)
                          _detailRow(
                            d.artists.length > 1 ? 'Artists' : 'Artist',
                            d.artists.join(', '),
                          ),
                      ],
                    ),
                  ),
                ],
                if (genreNames.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: genreNames
                        .map((name) => NeonPill(label: name, selected: false))
                        .toList(),
                  ),
                ],
                if (synopsis.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  GlassPanel(
                    padding: const EdgeInsets.all(18),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('SYNOPSIS', style: XcomixTheme.microLabel),
                        const SizedBox(height: 8),
                        Text(
                          _synopsisExpanded || !synopsisLong
                              ? synopsis
                              : '${synopsis.substring(0, synopsisCutoff)}…',
                          style: const TextStyle(
                              color: XcomixTheme.text,
                              fontSize: 14,
                              height: 1.6),
                        ),
                        if (synopsisLong)
                          Align(
                            alignment: Alignment.centerRight,
                            child: TextButton.icon(
                              onPressed: () => setState(
                                  () => _synopsisExpanded = !_synopsisExpanded),
                              style: TextButton.styleFrom(
                                foregroundColor: accent,
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 4),
                                minimumSize: const Size(0, 36),
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                              icon: Icon(
                                _synopsisExpanded
                                    ? Icons.keyboard_arrow_up
                                    : Icons.keyboard_arrow_down,
                                size: 18,
                              ),
                              label: Text(
                                _synopsisExpanded ? 'Read less' : 'Read more',
                                style: const TextStyle(
                                    fontWeight: FontWeight.w700),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 24),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    const Text('Chapters', style: XcomixTheme.titleMedium),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        '${d.chapters.length} chapters',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            color: XcomixTheme.dimText, fontSize: 13),
                      ),
                    ),
                    const Spacer(),
                    const SizedBox(width: 8),
                    if (!_selecting && d.chapters.isNotEmpty) ...[
                      InkWell(
                        key: const Key('detail-select-chapters'),
                        onTap: () => _enterSelection(d),
                        borderRadius: BorderRadius.circular(999),
                        child: Container(
                          height: 34,
                          alignment: Alignment.center,
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          decoration: BoxDecoration(
                            color: accent.withOpacity(0.14),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(color: accent.withOpacity(0.45)),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.checklist, size: 13, color: accent),
                              const SizedBox(width: 4),
                              const Text(
                                'Select',
                                style: TextStyle(
                                  color: XcomixTheme.text,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      PopupMenuButton<String>(
                        key: const Key('detail-chapters-menu'),
                        padding: EdgeInsets.zero,
                        constraints:
                            const BoxConstraints(minWidth: 34, minHeight: 34),
                        icon: const Icon(Icons.more_vert,
                            size: 18, color: XcomixTheme.dimText),
                        color: XcomixTheme.background2,
                        onSelected: (v) => _chaptersMenuAction(v, d),
                        itemBuilder: (_) => [
                          const PopupMenuItem(
                            value: 'mark-all-read',
                            child: Text('Mark all as read'),
                          ),
                          const PopupMenuItem(
                            value: 'mark-all-unread',
                            child: Text('Mark all as unread'),
                          ),
                          if (!_isNovel)
                            PopupMenuItem(
                            value: 'auto-download',
                            child: Text(_autoDownload
                                ? 'Auto-download new chapters: On'
                                : 'Auto-download new chapters: Off'),
                          ),
                        ],
                      ),
                      const SizedBox(width: 8),
                    ],
                    // Sort toggle (v1.5.2): newest-first is the
                    // default; oldest-first puts chapter 1 on top
                    // for readers starting from the beginning.
                    InkWell(
                      key: const Key('detail-chapter-sort'),
                      onTap: () => setState(() {
                        _chaptersNewestFirst = !_chaptersNewestFirst;
                        // Auto page in the new order (v1.8.7).
                        _chapterPage = null;
                      }),
                      borderRadius: BorderRadius.circular(999),
                      child: Container(
                        height: 34,
                        alignment: Alignment.center,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        decoration: BoxDecoration(
                          color: Colors.white.withOpacity(0.06),
                          borderRadius: BorderRadius.circular(999),
                          border:
                              Border.all(color: Colors.white.withOpacity(0.12)),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              _chaptersNewestFirst
                                  ? Icons.arrow_downward
                                  : Icons.arrow_upward,
                              size: 13,
                              color: XcomixTheme.violet,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              _chaptersNewestFirst ? 'Newest' : 'Oldest',
                              style: const TextStyle(
                                color: XcomixTheme.text,
                                fontWeight: FontWeight.w700,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                if (_selecting) ...[
                  _selectionBar(d, readIds, accent),
                  const SizedBox(height: 12),
                ],
                if (chapterPageCount > 1) ...[
                  _chapterPaginationBar(chaptersNewestFirst, chapterPage,
                      chapterPageCount, accent),
                  const SizedBox(height: 12),
                ],
                // Saved chapter list (v1.7.1): the live page couldn't be
                // reached, so these chapters are from the last
                // successful load — say so where the "isn't saved"
                // message used to be, since the list may be out of
                // date. Tap Retry (in the banner above) to refresh it.
                if (_showingSnapshot && _savedChaptersUsed) ...[
                  const Text(
                    'Saved chapter list — it may be out of date. Tap Retry to refresh it live.',
                    style: TextStyle(color: XcomixTheme.dimText, fontSize: 12),
                  ),
                  const SizedBox(height: 12),
                ],
                if (d.chapters.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 24),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _showingSnapshot
                              ? 'The chapter list isn\'t saved on this device — tap Retry to load it live.'
                              : 'No chapters available yet for this title.',
                          style: const TextStyle(color: XcomixTheme.dimText),
                        ),
                        const SizedBox(height: 10),
                        // No chapters is not a dead end (v1.8.3):
                        // a direct re-check, not just banner text.
                        TextButton.icon(
                          key: const Key('detail-no-chapters-retry'),
                          onPressed: _load,
                          icon: Icon(Icons.refresh, size: 16, color: accent),
                          label: Text('Check again',
                              style: TextStyle(
                                  color: accent, fontWeight: FontWeight.w700)),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
        // Chapter list (v1.4.9, Issue 3): rows render FULLY OPAQUE
        // on first build — the old Entrance fade (opacity 0 + up to
        // 360ms delay + 450ms fade, replayed for every lazily-built
        // row) is what blanked the screen to black mid-scroll: during
        // a fast fling every visible row was a fresh row at opacity
        // ~0 (video seq012–016 black, seq014/017/018 dimmed), and the
        // lone grey dot in those frames is the recording's touch
        // indicator, not an app spinner — this screen has no spinner
        // in the list. Rows are keyed by chapter id so an append
        // below never rebuilds or re-fades the rows above it.
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
          sliver: SliverList(
            delegate: SliverChildBuilderDelegate(
              (ctx, i) {
                final c = pageChapters[i];
                final isLastRead = lastReadChapterId == c.id;
                final isRead = readIds.contains(c.id);
                final dm = DownloadManager.instance;
                final downloaded = _isDownloaded(c.id);
                final active = dm.activeFor(c.id);
                final selectable =
                    !downloaded && active == null && !_isActiveDownload(c.id);
                final selected = _selection.contains(c.id);
                final chapterDate = formatDisplayDate(c.createdAt);
                final needsConnection =
                    _showingSnapshot && !downloaded && store.offline;
                final dim = isRead && !selected;
                // Rows render FULLY OPAQUE immediately (v1.4.9
                // Issue 3 rule — entrance fades blanked the list
                // mid-scroll; pagination page change animates via
                // the bar's chip fill, rows swap instantly).
                return Padding(
                  key: ValueKey('chapter-$chapterPage-${c.id}'),
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Opacity(
                    opacity: dim ? 0.55 : 1.0,
                    child: GlassPanel(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 14),
                      // Selected = neutral lift + filled accent check,
                      // no color wash over every row (v1.7.8).
                      fillColor:
                          selected ? Colors.white.withOpacity(0.09) : null,
                      onTap: () {
                        if (_selecting) {
                          _tapSelect(d, c, selectable);
                        } else {
                          _openChapter(c);
                        }
                      },
                      onLongPress:
                          _selecting ? null : () => _chapterSheet(d, c, isRead),
                      child: Row(
                        children: [
                          if (_selecting) ...[
                            Icon(
                              downloaded
                                  ? Icons.download_done
                                  : active != null
                                      ? Icons.downloading_outlined
                                      : selected
                                          ? Icons.check_circle
                                          : Icons.circle_outlined,
                              size: 24,
                              color: selected || downloaded
                                  ? accent
                                  : XcomixTheme.dimText,
                            ),
                            const SizedBox(width: 12),
                          ],
                          SizedBox(
                            width: 48,
                            child: Text(
                              c.number.isNotEmpty ? c.number : '-',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: XcomixTheme.titleMedium.copyWith(
                                  color: dim ? XcomixTheme.dimText : accent),
                            ),
                          ),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  c.title.isNotEmpty
                                      ? c.title
                                      : 'Chapter ${c.number}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      color: dim
                                          ? XcomixTheme.dimText
                                          : XcomixTheme.text,
                                      fontSize: 15,
                                      fontWeight: FontWeight.w600),
                                ),
                                const SizedBox(height: 2),
                                Wrap(
                                  spacing: 8,
                                  children: [
                                    if (chapterDate.isNotEmpty)
                                      Text(
                                        chapterDate,
                                        style: const TextStyle(
                                            color: XcomixTheme.dimText,
                                            fontSize: 12),
                                      ),
                                    if (isRead)
                                      Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(Icons.done_all,
                                              size: 13, color: accent),
                                          const SizedBox(width: 3),
                                          Text(
                                            isLastRead ? 'Last read' : 'Read',
                                            style: TextStyle(
                                                color: accent,
                                                fontSize: 12,
                                                fontWeight: FontWeight.w700),
                                          ),
                                        ],
                                      ),
                                    if (downloaded)
                                      const Text(
                                        'Downloaded',
                                        style: TextStyle(
                                            color: XcomixTheme.dimText,
                                            fontSize: 12),
                                      ),
                                    if (active != null)
                                      Text(
                                        switch (active.state) {
                                          DownloadState.queued => 'Queued',
                                          DownloadState.downloading =>
                                            'Downloading ${(active.progress * 100).round()}%',
                                          DownloadState.paused => 'Paused',
                                          DownloadState.failed =>
                                            'Download failed',
                                        },
                                        style: TextStyle(
                                            color: accent,
                                            fontSize: 12,
                                            fontWeight: FontWeight.w700),
                                      ),
                                    if (needsConnection)
                                      const Text(
                                        'Needs connection',
                                        style: TextStyle(
                                            color: Color(0xFFE3B341),
                                            fontSize: 12),
                                      ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 4),
                          if (!_selecting) ...[
                            _chapterDownloadButton(m, c, d),
                            const SizedBox(width: 4),
                            Icon(
                              isLastRead
                                  ? Icons.check_circle
                                  : Icons.chevron_right,
                              size: 20,
                              color: isLastRead ? accent : XcomixTheme.dimText,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                );
              },
              childCount: pageChapters.length,
            ),
          ),
        ),
        if (chapterPageCount > 1)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
              child: _chapterPaginationBar(
                  chaptersNewestFirst, chapterPage, chapterPageCount, accent),
            ),
          ),
        if (_similar.isNotEmpty)
          SliverToBoxAdapter(child: _similarSection(accent)),
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // The section header lives inside CommentsWidget (it is
                // also used by the reader bottom sheet, which has no
                // header of its own) — a second header here used to
                // render "COMMENTS / Comments" twice.
                if (_showingSnapshot && store.offline)
                  const Text(
                    'Comments need a connection.',
                    style: TextStyle(color: XcomixTheme.dimText, fontSize: 13),
                  )
                else
                  CommentsWidget(mangaId: m.id),
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// "More like this" (v1.8.3): after the main detail lands, browse
  /// the series' first two genres in its OWN mode partition and rank
  /// by shared genres/type. Never blocks the detail load; any
  /// failure, timeout, offline state or empty result simply leaves
  /// the section hidden — no error UI, no dead end. Generation +
  /// manga-id guarded so stale results cannot land on another title.
  Future<void> _loadSimilar(MangaDetail d, int generation) async {
    try {
      final store = context.read<AppStore>();
      if (store.offline) return;
      final m = d.manga;
      final genreNames = <String>[
        for (final g in d.genres)
          if (g.name.trim().isNotEmpty) g.name.trim(),
        if (d.genres.isEmpty)
          for (final g in m.genres)
            if (g.trim().isNotEmpty) g.trim(),
      ].take(2).toList();
      if (genreNames.isEmpty) return;
      // Resolve merged genre objects so each source gets its own
      // slug; fall back to a slugified name when unresolved.
      var merged = const <Genre>[];
      try {
        merged = await store.catalog
            .genres(adult: m.isAdult)
            .timeout(const Duration(seconds: 20));
      } catch (e) { debugPrint('ignored error: $e'); }
      Genre? genreFor(String name) {
        for (final g in merged) {
          if (g.name.toLowerCase() == name.toLowerCase() &&
              g.isAdult == m.isAdult) {
            return g;
          }
        }
        return null;
      }

      final candidates = <Manga>[];
      await Future.wait([
        for (final name in genreNames)
          () async {
            try {
              final g = genreFor(name);
              final r = await store.catalog
                  .browse(
                    page: 0,
                    limit: 24,
                    genre: g?.slug ??
                        name
                            .toLowerCase()
                            .replaceAll(RegExp(r'[^a-z0-9]+'), '-'),
                    order: 'popular',
                    adult: m.isAdult,
                    adultOnly: m.isAdult,
                    genreObj: g,
                    cursorScope: 'similar-${m.id}-$generation',
                  )
                  .timeout(const Duration(seconds: 30));
              for (final c in r.items) {
                // Stamp the browsed genre: listing items do not
                // always carry their genre names, but appearing in
                // this genre's listing means it has the genre.
                candidates.add(_withGenre(c, name));
              }
            } catch (_) {
              // One genre failing must not hide the other's results.
            }
          }(),
      ]);
      if (!mounted || generation != _loadGeneration) return;
      if (_detail?.manga.id != m.id) return;
      final ranked = rankSimilarSeries(
        current: m,
        currentGenres: [
          for (final g in d.genres) g.name,
          ...m.genres,
        ],
        candidates: candidates,
      );
      if (ranked.isEmpty) return;
      setState(() => _similar = ranked);
    } catch (_) {
      // Similar series is decoration, never an error state.
    }
  }

  Manga _withGenre(Manga c, String genre) {
    if (c.genres.any((g) => g.toLowerCase() == genre.toLowerCase())) {
      return c;
    }
    return Manga(
      id: c.id,
      slug: c.slug,
      title: c.title,
      coverUrl: c.coverUrl,
      status: c.status,
      type: c.type,
      isAdult: c.isAdult,
      views: c.views,
      chapterCount: c.chapterCount,
      avgRating: c.avgRating,
      latestChapter: c.latestChapter,
      lastChapterAt: c.lastChapterAt,
      updatedAt: c.updatedAt,
      followsCount: c.followsCount,
      source: c.source,
      sourceUrl: c.sourceUrl,
      genres: [...c.genres, genre],
    );
  }

  /// Horizontal "More like this" row between the chapter list and
  /// comments: discoverable without pushing chapters down.
  /// Chapter pagination bar (v1.8.7): prev/next + horizontal
  /// range-chip slider (labels are the page's actual first-last
  /// chapter numbers in display order, e.g. 1-25 oldest-first or
  /// 292-268 newest-first) + jump-to-chapter input. Current page
  /// highlighted with the mode accent via NeonPill.
  Widget _chapterPaginationBar(
    List<Chapter> ordered,
    int page,
    int pageCount,
    Color accent,
  ) {
    String rangeLabel(int p) {
      final start = p * _kChapterPageSize;
      final end = (start + _kChapterPageSize).clamp(0, ordered.length) - 1;
      final first = ordered[start].number;
      final last = ordered[end].number;
      return first == last ? 'Ch. $first' : '$first-$last';
    }

    void goTo(int p) =>
        setState(() => _chapterPage = p.clamp(0, pageCount - 1));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            IconButton(
              key: const Key('detail-chapter-page-prev'),
              onPressed: page > 0 ? () => goTo(page - 1) : null,
              icon: const Icon(Icons.chevron_left, size: 20),
              color: accent,
              disabledColor: XcomixTheme.dimText.withOpacity(0.35),
              visualDensity: VisualDensity.compact,
            ),
            Expanded(
              child: SizedBox(
                height: 38,
                child: ListView.separated(
                  key: const Key('detail-chapter-page-slider'),
                  scrollDirection: Axis.horizontal,
                  itemCount: pageCount,
                  separatorBuilder: (_, __) => const SizedBox(width: 8),
                  itemBuilder: (ctx, p) => NeonPill(
                    key: ValueKey('detail-chapter-page-$p'),
                    label: rangeLabel(p),
                    selected: p == page,
                    selectedColor: accent,
                    onTap: () => goTo(p),
                  ),
                ),
              ),
            ),
            IconButton(
              key: const Key('detail-chapter-page-next'),
              onPressed: page < pageCount - 1 ? () => goTo(page + 1) : null,
              icon: const Icon(Icons.chevron_right, size: 20),
              color: accent,
              disabledColor: XcomixTheme.dimText.withOpacity(0.35),
              visualDensity: VisualDensity.compact,
            ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Text(
              'Page ${page + 1} of $pageCount',
              style: const TextStyle(color: XcomixTheme.dimText, fontSize: 12),
            ),
            const Spacer(),
            SizedBox(
              width: 150,
              height: 36,
              child: TextField(
                key: const Key('detail-chapter-jump'),
                controller: _jumpController,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                style: const TextStyle(color: XcomixTheme.text, fontSize: 13),
                decoration: InputDecoration(
                  hintText: 'Jump to chapter',
                  hintStyle:
                      const TextStyle(color: XcomixTheme.dimText, fontSize: 12),
                  isDense: true,
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  filled: true,
                  fillColor: Colors.white.withOpacity(0.06),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(999),
                    borderSide:
                        BorderSide(color: Colors.white.withOpacity(0.12)),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(999),
                    borderSide:
                        BorderSide(color: Colors.white.withOpacity(0.12)),
                  ),
                ),
                onSubmitted: (v) {
                  final wanted = normalizeChapterNumber(v.trim());
                  final idx = ordered.indexWhere((c) =>
                      c.number.isNotEmpty &&
                      normalizeChapterNumber(c.number) == wanted);
                  if (idx >= 0) {
                    goTo(idx ~/ _kChapterPageSize);
                  } else {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text('Chapter $v not found')),
                    );
                  }
                },
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _similarSection(Color accent) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 20, 0, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: accent.withOpacity(0.16),
                  borderRadius: BorderRadius.circular(11),
                  border: Border.all(color: accent.withOpacity(0.45)),
                ),
                child: Icon(Icons.auto_awesome, size: 17, color: accent),
              ),
              const SizedBox(width: 10),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('More like this', style: XcomixTheme.titleMedium),
                    SizedBox(height: 1),
                    Text(
                      'Similar series you may enjoy',
                      style:
                          TextStyle(color: XcomixTheme.dimText, fontSize: 12),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          SizedBox(
            height: 210,
            child: ListView.separated(
              key: const Key('similar-series-row'),
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.only(right: 20),
              itemCount: _similar.length,
              separatorBuilder: (_, __) => const SizedBox(width: 12),
              itemBuilder: (_, i) {
                final item = _similar[i];
                final sub = item.chapterCount != null
                    ? '${item.chapterCount} chapters'
                    : (item.latestChapter != null &&
                            item.latestChapter!.isNotEmpty
                        ? 'Ch. ${item.latestChapter}'
                        : item.type);
                return InkWell(
                  key: Key('similar-${item.id}'),
                  borderRadius: BorderRadius.circular(16),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => DetailScreen(manga: item),
                    ),
                  ),
                  child: SizedBox(
                    width: 112,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(16),
                          child: Container(
                            width: 112,
                            height: 150,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                  color: Colors.white.withOpacity(0.10)),
                            ),
                            child: ScrapedImage(
                              url: item.coverUrl,
                              width: 112,
                              height: 150,
                              cacheWidth: 336,
                              fallbackLabel: item.title,
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          item.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 12.5,
                            height: 1.25,
                            fontWeight: FontWeight.w700,
                            color: XcomixTheme.text,
                          ),
                        ),
                        if (sub.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            sub,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                fontSize: 11, color: XcomixTheme.dimText),
                          ),
                        ],
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  /// Shimmer skeleton shown while the detail loads: the real hero on top,
  /// shimmer blocks standing in for the actions, updated row, info grid,
  /// genres, synopsis and chapter rows. No spinner anywhere.
  Widget _loadingSkeleton() {
    return CustomScrollView(
      slivers: [
        _heroSliver(),
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    Expanded(
                        child: ShimmerBox(
                            width: double.infinity, height: 56, radius: 16)),
                    SizedBox(width: 10),
                    ShimmerBox(width: 56, height: 56, radius: 16),
                    SizedBox(width: 10),
                    ShimmerBox(width: 56, height: 56, radius: 16),
                  ],
                ),
                const SizedBox(height: 16),
                const ShimmerBox(
                    width: double.infinity, height: 52, radius: 20),
                const SizedBox(height: 16),
                const ShimmerBox(
                    width: double.infinity, height: 64, radius: 20),
                const SizedBox(height: 16),
                const Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    ShimmerBox(width: 72, height: 32, radius: 16),
                    ShimmerBox(width: 96, height: 32, radius: 16),
                    ShimmerBox(width: 64, height: 32, radius: 16),
                    ShimmerBox(width: 88, height: 32, radius: 16),
                  ],
                ),
                const SizedBox(height: 16),
                const ShimmerBox(
                    width: double.infinity, height: 110, radius: 20),
                const SizedBox(height: 24),
                const ShimmerBox(width: 120, height: 22, radius: 8),
                const SizedBox(height: 12),
                ...List.generate(
                  5,
                  (_) => const Padding(
                    padding: EdgeInsets.only(bottom: 12),
                    child: ShimmerBox(
                        width: double.infinity, height: 64, radius: 20),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  // ---------- Selection + read marks (v1.7.7) ----------

  void _enterSelection(MangaDetail d, {bool preselectNotDownloaded = false}) {
    setState(() {
      _selecting = true;
      _rangeMode = false;
      _rangeAnchorId = null;
      _selection = const ChapterSelection();
      if (preselectNotDownloaded) {
        _selection = _selection.selectAll(d.chapters
            .where((c) => !_isDownloaded(c.id) && !_isActiveDownload(c.id)));
      }
    });
  }

  void _exitSelection() {
    setState(() {
      _selecting = false;
      _rangeMode = false;
      _rangeAnchorId = null;
      _selection = const ChapterSelection();
    });
  }

  void _tapSelect(MangaDetail d, Chapter c, bool selectable) {
    if (!selectable) return;
    setState(() {
      if (_rangeMode) {
        final anchor = _rangeAnchorId;
        if (anchor == null) {
          _rangeAnchorId = c.id;
          _selection = _selection.toggle(c.id);
          return;
        }
        final ids = d.chapters.map((x) => x.id).toList();
        final a = ids.indexOf(anchor);
        final b = ids.indexOf(c.id);
        if (a >= 0 && b >= 0) {
          final lo = a < b ? a : b;
          final hi = a < b ? b : a;
          _selection = ChapterSelection({
            ..._selection.selected,
            ...d.chapters
                .sublist(lo, hi + 1)
                .where((x) => !_isDownloaded(x.id) && !_isActiveDownload(x.id))
                .map((x) => x.id),
          });
        }
        _rangeAnchorId = null;
        return;
      }
      _selection = _selection.toggle(c.id);
    });
  }

  /// Estimated size from this series' real downloaded chapters
  /// (average bytes/chapter). Null when nothing is downloaded yet —
  /// never a made-up number.
  String? _estimatedSize(MangaDetail d) {
    final dm = DownloadManager.instance;
    final mine =
        dm.downloadedChapters.where((c) => c.mangaId == d.manga.id).toList();
    if (mine.isEmpty || _selection.isEmpty) return null;
    final avg = mine.fold<int>(0, (sum, c) => sum + c.bytes) / mine.length;
    final est = (avg * _selection.count).round();
    return '≈ ${_formatBytes(est)} estimated';
  }

  static String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }

  /// Queue exactly the selected chapters, leave selection mode, and
  /// tell the user where to watch progress. Shared by the sticky
  /// bottom bar (the panel itself no longer carries the button).
  Future<void> _downloadSelected(MangaDetail d) async {
    if (_selection.isEmpty) return;
    final dm = DownloadManager.instance;
    // Prune chapters that finished/started while selecting (v1.8.2).
    final selectable = d.chapters
        .where((c) => !_isDownloaded(c.id) && !_isActiveDownload(c.id))
        .map((c) => c.id)
        .toSet();
    final chapters =
        _selection.retainSelectable(selectable).inOrder(d.chapters);
    _exitSelection();
    if (chapters.isEmpty) return;
    if (_isNovel) {
      final store = context.read<AppStore>();
      unawaited(NovelDownloads.instance
          .downloadChapters(d.manga, chapters,
              fetch: (c) => store.catalog.chapterText(d.manga, c))
          .then((r) {
        if (!mounted) return;
        setState(() {});
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(r.failed == 0
                ? 'Downloaded ${r.done} ${r.done == 1 ? 'chapter' : 'chapters'} — see Library, Downloads.'
                : 'Downloaded ${r.done}, ${r.failed} failed — try again when online.')));
      }));
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(
              'Downloading ${chapters.length} ${chapters.length == 1 ? 'chapter' : 'chapters'} — see Library, Downloads.')));
      return;
    }
    try {
      // Await only the enqueue/gate phase via a race: downloadChapters
      // completes when all finish, but a gate failure throws at once.
      // Surface that instead of a false "Downloading" (v1.8.2).
      final future = dm.downloadChapters(d.manga, chapters, detail: d);
      await future.timeout(const Duration(milliseconds: 800), onTimeout: () {});
      unawaited(future.catchError((_) {}));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content:
              Text(userFacingError(e) ?? 'Downloads could not be started.')));
      return;
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
            'Downloading ${chapters.length} ${chapters.length == 1 ? 'chapter' : 'chapters'} — see Library, Downloads.'),
      ),
    );
  }

  /// Sticky selection action bar (v1.7.8): count + estimate on the
  /// left, one clear Download button on the right. Always visible
  /// while selecting, however far the chapter list is scrolled.
  Widget _selectionBottomBar(MangaDetail d, bool adult) {
    final estimate = _estimatedSize(d);
    return Container(
      decoration: BoxDecoration(
        color: adult ? XcomixTheme.adultPanel : XcomixTheme.background2,
        border: const Border(top: BorderSide(color: XcomixTheme.glassBorder)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _selection.isEmpty
                          ? 'No chapters selected'
                          : '${_selection.count} selected',
                      style: const TextStyle(
                          color: XcomixTheme.text,
                          fontSize: 14,
                          fontWeight: FontWeight.w800),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      estimate ?? 'Tap chapters to select',
                      style: const TextStyle(
                          color: XcomixTheme.dimText, fontSize: 12),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              SizedBox(
                width: 168,
                child: NeonButton(
                  label: _selection.isEmpty
                      ? 'Download'
                      : 'Download (${_selection.count})',
                  icon: Icons.download_outlined,
                  onPressed:
                      _selection.isEmpty ? null : () => _downloadSelected(d),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Compact selection panel (v1.7.8 organization): dark panel,
  /// accent as text/border only, filter chips in an equal-width
  /// grid (3 + 2, every chip the same height and aligned), and no
  /// download button inside — that moved to the sticky bottom bar,
  /// so chapters are visible immediately under the panel.
  Widget _selectionBar(MangaDetail d, Set<String> readIds, Color accent) {
    final selectable = d.chapters
        .where((c) => !_isDownloaded(c.id) && !_isActiveDownload(c.id))
        .toList();
    final adult = context.read<AppStore>().adult;
    Widget chip(String label, VoidCallback onTap, {bool active = false}) {
      return Expanded(
        child: SizedBox(
          height: 44,
          child: Material(
            color: active
                ? accent.withOpacity(0.16)
                : Colors.white.withOpacity(0.05),
            borderRadius: BorderRadius.circular(14),
            child: InkWell(
              onTap: onTap,
              borderRadius: BorderRadius.circular(14),
              child: Container(
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(horizontal: 6),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                      color: active
                          ? accent.withOpacity(0.65)
                          : Colors.white.withOpacity(0.14)),
                ),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    label,
                    maxLines: 1,
                    textScaler: MediaQuery.textScalerOf(context)
                        .clamp(maxScaleFactor: 1.15),
                    style: TextStyle(
                        color: active ? accent : XcomixTheme.text,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return GlassPanel(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
      fillColor: adult ? const Color(0xF21A121C) : const Color(0xF214172A),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  _selection.isEmpty
                      ? 'Select chapters to download'
                      : '${_selection.count} selected',
                  style: const TextStyle(
                      color: XcomixTheme.text,
                      fontSize: 14.5,
                      fontWeight: FontWeight.w800),
                ),
              ),
              IconButton(
                key: const Key('detail-selection-close'),
                tooltip: 'Cancel selection',
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
                icon: const Icon(Icons.close, size: 20),
                color: XcomixTheme.dimText,
                onPressed: _exitSelection,
              ),
            ],
          ),
          if (_rangeMode)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Text(
                _rangeAnchorId == null
                    ? 'Range: tap the first chapter'
                    : 'Range: tap the last chapter',
                style: TextStyle(
                    color: accent, fontSize: 12.5, fontWeight: FontWeight.w700),
              ),
            ),
          Row(
            children: [
              chip('Select all', () {
                setState(() => _selection = _selection.selectAll(selectable));
              }),
              const SizedBox(width: 8),
              chip('Deselect all', () {
                setState(() => _selection = const ChapterSelection());
              }),
              const SizedBox(width: 8),
              chip('Unread only', () {
                setState(() => _selection = _selection.selectAll(
                    selectable.where((c) => !readIds.contains(c.id))));
              }),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              chip('Not downloaded', () {
                setState(() => _selection = _selection.selectAll(selectable));
              }),
              const SizedBox(width: 8),
              chip('Range', () {
                setState(() {
                  _rangeMode = !_rangeMode;
                  _rangeAnchorId = null;
                });
              }, active: _rangeMode),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _chaptersMenuAction(String action, MangaDetail d) async {
    final store = context.read<AppStore>();
    switch (action) {
      case 'mark-all-read':
        await store.setChaptersRead(d.manga, d.chapters, true);
        break;
      case 'mark-all-unread':
        await store.setChaptersRead(d.manga, d.chapters, false);
        break;
      case 'auto-download':
        final next = !_autoDownload;
        await DownloadSettings.setAutoForSeries(d.manga.id, next);
        if (mounted) setState(() => _autoDownload = next);
        break;
    }
    if (mounted) setState(() {});
  }

  /// Long-press chapter actions (v1.7.7): mark read/unread, mark up
  /// to here, download/delete, select.
  Future<void> _chapterSheet(MangaDetail d, Chapter c, bool isRead) async {
    final store = context.read<AppStore>();
    final dm = DownloadManager.instance;
    final downloaded = _isDownloaded(c.id);
    final action = await showModalBottomSheet<String>(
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
                c.title.isNotEmpty ? c.title : 'Chapter ${c.number}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: XcomixTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              ListTile(
                leading: Icon(
                    isRead ? Icons.visibility_off_outlined : Icons.done_all),
                title: Text(isRead ? 'Mark as unread' : 'Mark as read'),
                onTap: () => Navigator.pop(ctx, 'toggle-read'),
              ),
              ListTile(
                leading: const Icon(Icons.playlist_add_check),
                title: const Text('Mark read up to here'),
                onTap: () => Navigator.pop(ctx, 'read-up-to'),
              ),
              ListTile(
                leading: const Icon(Icons.remove_done),
                title: const Text('Mark unread from here'),
                onTap: () => Navigator.pop(ctx, 'unread-from'),
              ),
              if (downloaded)
                ListTile(
                  leading: const Icon(Icons.delete_outline),
                  title: const Text('Delete download'),
                  onTap: () => Navigator.pop(ctx, 'delete-download'),
                )
              else
                ListTile(
                  leading: const Icon(Icons.download_outlined),
                  title: const Text('Download chapter'),
                  onTap: () => Navigator.pop(ctx, 'download'),
                ),
              ListTile(
                leading: const Icon(Icons.checklist),
                title: const Text('Select chapters'),
                onTap: () => Navigator.pop(ctx, 'select'),
              ),
            ],
          ),
        ),
      ),
    );
    if (action == null || !mounted) return;
    final idx = d.chapters.indexWhere((x) => x.id == c.id);
    switch (action) {
      case 'toggle-read':
        await store.setChapterRead(d.manga, c, !isRead);
        break;
      case 'read-up-to':
        if (idx >= 0) {
          await store.setChaptersRead(
              d.manga, d.chapters.sublist(0, idx + 1), true);
        }
        break;
      case 'unread-from':
        if (idx >= 0) {
          await store.setChaptersRead(d.manga, d.chapters.sublist(idx), false);
        }
        break;
      case 'download':
        if (_isNovel) {
          final store = context.read<AppStore>();
          unawaited(NovelDownloads.instance.downloadChapters(d.manga, [c],
              fetch: (ch) => store.catalog.chapterText(d.manga, ch)));
        } else {
          unawaited(dm.downloadChapters(d.manga, [c], detail: d));
        }
        break;
      case 'delete-download':
        if (_isNovel) {
          await NovelDownloads.instance.deleteChapter(c.id);
        } else {
          await dm.deleteChapter(c.id);
        }
        break;
      case 'select':
        _enterSelection(d);
        // Only pre-select when selectable (v1.8.2): downloaded/active
        // chapters were toggled into the selection anyway.
        if (!_isDownloaded(c.id) && !_isActiveDownload(c.id)) {
          setState(() => _selection = _selection.toggle(c.id));
        }
        break;
    }
    if (mounted) setState(() {});
  }

  /// The detail action row (v1.8.3): [Start/Resume — wide
  /// primary][Bookmark icon][Download icon], all exactly
  /// [_kActionRowHeight] tall with identical corner radius and
  /// spacing, so the three controls sit on one clean baseline.
  ///
  /// Start/Resume label logic is unchanged from the old full-width
  /// button: "Resume Ch. N" when a last-read chapter is in the
  /// list, "Resume reading" for the saved-copy snapshot chapter
  /// (the old separate snapshot button, folded in here), otherwise
  /// "Start Reading" (first chapter). With no chapters at all the
  /// primary is disabled and says so instead of vanishing, so the
  /// row never changes shape.
  static const double _kActionRowHeight = 56;

  Widget _actionRow(MangaDetail d, Chapter? resumeChapter, Color accent) {
    final snapshotResume = resumeChapter == null &&
        _showingSnapshot &&
        _snapshotChapterId != null &&
        d.manga.sourceUrl.isNotEmpty;
    final String label;
    final VoidCallback? onRead;
    if (resumeChapter != null) {
      label = resumeChapter.number.isNotEmpty
          ? 'Resume Ch. ${resumeChapter.number}'
          : 'Continue Reading';
      onRead = () => _openChapter(resumeChapter);
    } else if (snapshotResume) {
      label = 'Resume reading';
      onRead = _openSnapshotChapter;
    } else if (d.chapters.isNotEmpty) {
      label = 'Start Reading';
      onRead = () => _openChapter(d.chapters.first);
    } else {
      label = 'No chapters yet';
      onRead = null;
    }
    return Row(
      key: const Key('detail-action-row'),
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: SizedBox(
            height: _kActionRowHeight,
            child: NeonButton(
              key: const Key('detail-read-button'),
              label: label,
              icon: Icons.play_arrow,
              onPressed: onRead,
            ),
          ),
        ),
        const SizedBox(width: 10),
        _bookmarkIconButton(accent),
        const SizedBox(width: 10),
        _downloadIconButton(d, accent),
      ],
    );
  }

  /// Bookmark square in the action row: filled + accent-tinted
  /// when the series is in the library, outline when it is not.
  /// Tap toggles library add/remove (the old "Add to library"
  /// behaviour, presentation only). Long-press while bookmarked
  /// opens the reading-status sheet — the same sheet the status
  /// pill below the row opens, so status stays discoverable.
  Widget _bookmarkIconButton(Color accent) {
    return Semantics(
      button: true,
      label: _bookmarked ? 'In your library' : 'Add to library',
      child: Tooltip(
        message: _bookmarked
            ? 'In your library — tap to remove, hold for status'
            : 'Add to library',
        child: SizedBox(
          key: const Key('detail-bookmark-button'),
          width: _kActionRowHeight,
          height: _kActionRowHeight,
          child: Material(
            color: _bookmarked
                ? accent.withOpacity(0.16)
                : Colors.white.withOpacity(0.06),
            borderRadius: BorderRadius.circular(16),
            child: InkWell(
              onTap: _bookmarkBusy ? null : _toggleBookmark,
              onLongPress: (_bookmarked && _readingStatus != null)
                  ? _showStatusSheet
                  : null,
              borderRadius: BorderRadius.circular(16),
              child: Container(
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: _bookmarked
                        ? accent.withOpacity(0.65)
                        : Colors.white.withOpacity(0.14),
                  ),
                ),
                child: _bookmarkBusy
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : TweenAnimationBuilder<double>(
                        // Bookmark toggle pop (v1.8.7).
                        key: ValueKey('bookmark-pop-$_bookmarked'),
                        tween: Tween(begin: 0.6, end: 1.0),
                        duration: const Duration(milliseconds: 320),
                        curve: Curves.easeOutBack,
                        builder: (context, scale, child) =>
                            Transform.scale(scale: scale, child: child),
                        child: Icon(
                          _bookmarked
                              ? Icons.bookmark
                              : Icons.bookmark_add_outlined,
                          size: 24,
                          color: _bookmarked ? accent : XcomixTheme.text,
                        ),
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Small download square in the action row. States mirror the
  /// old "Download series" button: tap enters chapter selection
  /// (preselecting not-downloaded chapters); while downloading it
  /// shows live percent and tap pauses the series queue; fully
  /// downloaded shows a done check and is disabled. A partial
  /// series carries a tiny "done/total" badge so progress is
  /// visible without a wide label.
  Widget _downloadIconButton(MangaDetail d, Color accent) {
    return ListenableBuilder(
      listenable: Listenable.merge(
          [DownloadManager.instance, NovelDownloads.instance]),
      builder: (context, _) {
        final dm = DownloadManager.instance;
        final chapters = d.chapters;
        final downloading = _isNovel
            ? chapters
                .where((c) => NovelDownloads.instance.isActive(c.id))
                .toList()
            : chapters.where((c) => dm.isDownloading(c.id)).toList();
        final done = chapters.where((c) => _isDownloaded(c.id)).length;
        final allDone = chapters.isNotEmpty && done == chapters.length;
        final String semanticsLabel;
        final String tooltip;
        final VoidCallback? onTap;
        Widget center;
        if (chapters.isEmpty) {
          semanticsLabel = 'Download series';
          tooltip = 'No chapters to download';
          onTap = null;
          center = const Icon(Icons.download_outlined,
              size: 24, color: XcomixTheme.dimText);
        } else if (downloading.isNotEmpty) {
          var sum = 0.0;
          for (final c in downloading) {
            sum += dm.progressOf(c.id) ?? 0;
          }
          final pct = ((sum / downloading.length) * 100).round();
          semanticsLabel = 'Downloading $pct%';
          tooltip =
              _isNovel ? 'Downloading…' : 'Downloading $pct% — tap to pause';
          onTap = _isNovel
              ? () {
                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                      content:
                          Text('Downloading — see Library, Downloads.')));
                }
              : () {
            // Pause the whole series queue (v1.8.2): pausing only
            // in-flight chapters let the pump start the next ones.
            dm.pauseSeriesDownloads(d.manga.id);
            for (final c in downloading) {
              dm.pauseChapter(c.id);
            }
          };
          center = Text(
            '$pct%',
            style: TextStyle(
                color: accent, fontSize: 13, fontWeight: FontWeight.w800),
          );
        } else if (allDone) {
          semanticsLabel = 'Downloaded';
          tooltip = 'All chapters downloaded';
          onTap = null;
          center = Icon(Icons.download_done, size: 24, color: accent);
        } else {
          semanticsLabel = done > 0
              ? 'Download $done/${chapters.length}'
              : 'Download series';
          tooltip = done > 0
              ? '$done of ${chapters.length} downloaded — tap to choose more'
              : 'Download chapters';
          onTap = () => _enterSelection(d, preselectNotDownloaded: true);
          center = Stack(
            clipBehavior: Clip.none,
            alignment: Alignment.center,
            children: [
              const Icon(Icons.download_outlined,
                  size: 24, color: XcomixTheme.text),
              if (done > 0)
                Positioned(
                  right: -14,
                  top: -10,
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                    decoration: BoxDecoration(
                      color: accent,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      '$done/${chapters.length}',
                      style: const TextStyle(
                        color: Colors.black,
                        fontSize: 9,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ),
            ],
          );
        }
        final active = downloading.isNotEmpty || allDone;
        return Semantics(
          button: true,
          label: semanticsLabel,
          child: Tooltip(
            message: tooltip,
            child: SizedBox(
              key: const Key('detail-download-button'),
              width: _kActionRowHeight,
              height: _kActionRowHeight,
              child: Material(
                color: active
                    ? accent.withOpacity(0.16)
                    : Colors.white.withOpacity(0.06),
                borderRadius: BorderRadius.circular(16),
                child: InkWell(
                  onTap: onTap,
                  borderRadius: BorderRadius.circular(16),
                  child: Container(
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: active
                            ? accent.withOpacity(0.65)
                            : Colors.white.withOpacity(0.14),
                      ),
                    ),
                    child: center,
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// Per-chapter download affordance: download icon when not on device,
  /// live progress % while downloading (tap pauses), download-done check
  /// when downloaded (tap deletes the downloaded chapter).
  Widget _chapterDownloadButton(Manga m, Chapter c, [MangaDetail? d]) {
    return ListenableBuilder(
      listenable: DownloadManager.instance,
      builder: (context, _) {
        final dm = DownloadManager.instance;
        final accent = XcomixTheme.modePrimary(m.isAdult);
        final active = dm.activeFor(c.id);
        if (active != null) {
          switch (active.state) {
            case DownloadState.downloading:
              final pct = (active.progress * 100).round();
              return InkWell(
                onTap: () => dm.pauseChapter(c.id),
                borderRadius: BorderRadius.circular(20),
                child: SizedBox(
                  width: 44,
                  height: 36,
                  child: Center(
                    child: Text(
                      '$pct%',
                      style: TextStyle(
                          color: accent,
                          fontSize: 12,
                          fontWeight: FontWeight.w700),
                    ),
                  ),
                ),
              );
            case DownloadState.queued:
              return IconButton(
                icon: Icon(Icons.schedule, size: 20, color: accent),
                tooltip: 'Queued — tap to cancel',
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
                onPressed: () => dm.cancelChapter(c.id),
              );
            case DownloadState.paused:
              return IconButton(
                icon: Icon(Icons.play_circle_outline, size: 20, color: accent),
                tooltip: 'Paused — tap to resume',
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
                onPressed: () => dm.resumeChapter(c.id),
              );
            case DownloadState.failed:
              return IconButton(
                icon: const Icon(Icons.error_outline,
                    size: 20, color: Color(0xFFE3B341)),
                tooltip: 'Download failed — tap to retry',
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
                onPressed: () => dm.resumeChapter(c.id),
              );
          }
        }
        if (_isDownloaded(c.id)) {
          return IconButton(
            icon: Icon(Icons.download_done, size: 20, color: accent),
            tooltip: 'Downloaded — tap to delete',
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
            onPressed: () => dm.deleteChapter(c.id),
          );
        }
        return IconButton(
          icon: const Icon(Icons.download_outlined,
              size: 20, color: XcomixTheme.dimText),
          tooltip: 'Download chapter',
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
          onPressed: () => dm.downloadChapters(m, [c], detail: d),
        );
      },
    );
  }

  /// Prominent "last updated" glass row with a cyan accent.
  Widget _updatedRow(MangaDetail d, String updatedDisplay) {
    final latest = d.manga.latestChapter;
    return GlassPanel(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      glowColor: XcomixTheme.violet,
      child: Row(
        children: [
          const Icon(Icons.update, size: 20, color: XcomixTheme.violet),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('LAST UPDATED', style: XcomixTheme.microLabel),
                const SizedBox(height: 2),
                Text(
                  latest != null && latest.isNotEmpty
                      ? 'Updated $updatedDisplay · Ch. $latest'
                      : 'Updated $updatedDisplay',
                  style: const TextStyle(
                      color: XcomixTheme.text,
                      fontSize: 15,
                      fontWeight: FontWeight.w700),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Every available fact as a grid of cells (up to 3 per row). A cell is
  /// only built when its value exists — absent fields leave no gap and
  /// no empty placeholder.
  Widget _infoGrid(MangaDetail d) {
    final m = d.manga;
    final cells = <Widget>[];
    if (m.status.isNotEmpty) cells.add(_infoCell('Status', m.status));
    if (m.type.isNotEmpty) cells.add(_infoCell('Type', m.type));
    // A saved copy has no chapter list: its count is unknown, not 0.
    if (!_showingSnapshot) {
      cells.add(_infoCell('Chapters', '${d.chapters.length}'));
    }
    if (d.ratingAvg != null) {
      cells.add(_infoCell(
        'Rating',
        d.ratingCount > 0
            ? '${d.ratingAvg!.toStringAsFixed(1)} (${formatCount(d.ratingCount)})'
            : d.ratingAvg!.toStringAsFixed(1),
        icon: Icons.star,
        iconColor: const Color(0xFFE3B341),
      ));
    }
    if (m.views > 0) {
      cells.add(_infoCell('Views', formatCount(m.views)));
    }
    if (m.followsCount != null) {
      cells.add(_infoCell('Follows', formatCount(m.followsCount!)));
    }
    if (d.demographic.isNotEmpty) {
      cells.add(_infoCell('Demographic', d.demographic));
    }
    if (d.releaseYear.isNotEmpty) {
      cells.add(_infoCell('Released', d.releaseYear));
    }
    // Balanced grid (v1.8.3): the old fixed 3-per-row left a lone
    // DEMOGRAPHIC cell orphaned under STATUS/TYPE/CHAPTERS. Column
    // count now follows the cell count so rows always balance:
    // 4 facts read as a clean 2x2, 5 as 3+2 (second row cells
    // stretch to fill), 7/8 as 4+3 / 4+4. Every cell is Expanded,
    // so labels and values share exact column centres.
    final columns = switch (cells.length) {
      <= 3 => cells.length,
      4 => 2,
      5 || 6 => 3,
      _ => 4,
    };
    final rows = <Widget>[];
    for (var i = 0; i < cells.length; i += columns) {
      final rowCells = cells
          .sublist(i, i + columns > cells.length ? cells.length : i + columns)
          .toList();
      rows.add(Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: rowCells,
      ));
      if (i + columns < cells.length) {
        rows.add(const Padding(
          padding: EdgeInsets.symmetric(horizontal: 10, vertical: 12),
          child: Divider(height: 1, color: XcomixTheme.glassBorder),
        ));
      }
    }
    return GlassPanel(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 16),
      child: Column(children: rows),
    );
  }

  Widget _infoCell(String label, String value,
      {IconData? icon, Color? iconColor}) {
    return Expanded(
      child: Column(
        children: [
          Text(
            label.toUpperCase(),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: XcomixTheme.microLabel.copyWith(letterSpacing: 1.6),
          ),
          const SizedBox(height: 4),
          if (icon != null)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 14, color: iconColor ?? XcomixTheme.violet),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                        color: XcomixTheme.text,
                        fontSize: 14,
                        fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            )
          else
            Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: const TextStyle(
                  color: XcomixTheme.text,
                  fontSize: 14,
                  fontWeight: FontWeight.w700),
            ),
        ],
      ),
    );
  }

  /// One "Label — value" line inside the author/artist panel.
  Widget _detailRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 92,
            child: Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(label.toUpperCase(),
                  style: XcomixTheme.microLabel.copyWith(letterSpacing: 1.6)),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(
                  color: XcomixTheme.text,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  height: 1.4),
            ),
          ),
        ],
      ),
    );
  }

  Widget _adultChip() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: XcomixTheme.crimson.withOpacity(0.16),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: XcomixTheme.crimson.withOpacity(0.35)),
      ),
      child: Text('18+',
          style: XcomixTheme.microLabel.copyWith(color: XcomixTheme.crimson)),
    );
  }

  /// Round glass icon button for the collapsing toolbar (back / bookmark).
  Widget _glassCircleButton({
    required IconData icon,
    required VoidCallback? onPressed,
    Color? iconColor,
    String? tooltip,
  }) {
    return Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        color: const Color(0x8C070812),
        shape: BoxShape.circle,
        border: Border.all(color: Colors.white.withOpacity(0.18)),
      ),
      child: IconButton(
        icon: Icon(icon, size: 20, color: iconColor ?? XcomixTheme.text),
        tooltip: tooltip,
        padding: EdgeInsets.zero,
        onPressed: onPressed,
      ),
    );
  }
}
