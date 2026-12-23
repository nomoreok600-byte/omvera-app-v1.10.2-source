import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../adult_confirm_dialog.dart';
import '../api.dart';
import '../downloads.dart';
import '../anime/anime_screens.dart';
import '../movies/movie_screens.dart';
import '../drama/drama_screens.dart';
import '../fx.dart';
import '../image_scraper.dart';
import '../models.dart';
import '../novels/novel_downloads.dart';
import '../novels/novel_downloads_screen.dart';
import '../novels/novel_reader.dart';
import '../sources/common.dart';
import '../store.dart';
import '../theme.dart';
import '../widgets.dart';
import 'browse.dart';
import 'detail.dart';
import 'downloads.dart';
import 'home.dart' show switchModeInstantly;
import 'reader.dart';

/// Test-only: reset the persisted Library tab (v1.8.6).
@visibleForTesting
void resetLibraryTabForTest() => _LibraryScreenState._lastTab = 0;

class LibraryScreen extends StatefulWidget {
  final VoidCallback? onGoBrowse;

  const LibraryScreen({super.key, this.onGoBrowse});

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  // Survives the mode-switch remount (main.dart keys tabs by mode):
  // tapping the Mode button in the header must not bounce the user
  // back to Bookmarks (v1.8.6).
  static int _lastTab = 0;
  int _tab = _lastTab; // 0 = bookmarks, 1 = history, 2 = downloads
  final _scroll = ScrollController();
  final _chipScroll = ScrollController();

  void _selectTab(int tab) => setState(() => _tab = _lastTab = tab);

  /// Reading-status filter on the bookmarks tab (v1.4.8): 'all' or one
  /// of kReadingStatuses ('reading' / 'plan' / 'complete' / 'dropped').
  String _statusFilter = 'all';
  // v1.4.9: NO local server lists any more. The server library and
  // history live in AppStore's persisted cache (the single source of
  // truth the You screen reads too) — this screen used to keep its
  // own _serverLib/_serverHistory, fetched per screen instance, so
  // every open started at null and flashed 0/0/0 + skeletons even
  // though the data had been fetched moments before. The cache is
  // seeded synchronously from SharedPreferences in AppStore.init,
  // so the first build already has the real lists.
  bool _loadingServer = false;
  bool _syncing = false;
  // v1.4.1 offline fix: a failed server fetch must show an error state
  // with Retry, never the "No bookmarks yet." / "No reading history
  // yet." empty state — offline is not empty.
  bool _serverError = false;
  bool _historyFailed = false;

  // ---- STRICT TWO-MODE filtering ----
  // Server library rows carry is_18_plus in the manga snapshot, so they
  // filter directly. Server history rows carry it too since migration
  // 004 (HistoryEntry.isAdult); rows that predate the flag fall back to
  // the source-key heuristic. The classification itself lives in
  // models.dart (historyEntryIsAdult / historyEntryVisibleInMode) so
  // the store's counts and this screen can never disagree. The
  // mode-filtered lists come from the store (serverLibraryEntries /
  // serverHistoryEntries), so this screen no longer filters rows
  // itself; only the per-row adult flag is still needed below (to
  // build the Continue Reading manga snapshots).
  /// Adult flag of a server history row: the stored flag when present,
  /// else the manga-id source key. Null for legacy numeric rows
  /// (pre-shutdown, no source prefix and no snapshot): they render as
  /// title-less "Untitled" stubs with no cover, so they display no adult
  /// content; they are shown in safe mode only.
  static bool? _historyRowIsAdult(HistoryEntry h) => historyEntryIsAdult(h);

  @override
  void initState() {
    super.initState();
    // Downloads count (v1.4.5): the stat tile + tab count read the
    // download index, so listen for changes and prime the index —
    // the same init DownloadsScreen performs for its own tab.
    TabScrollTop.register(3, _scroll);
    DownloadManager.instance.addListener(_onDownloadsChanged);
    unawaited(DownloadManager.instance.init());
    NovelDownloads.instance.addListener(_onDownloadsChanged);
    unawaited(NovelDownloads.instance.init());
    // v1.4.9: with a persisted cache the first build already shows
    // the real data — only a genuinely cache-less first load shows
    // the loading state. The background refresh below still runs so
    // the cache is revalidated on every open.
    final store = context.read<AppStore>();
    _loadingServer = store.loggedIn && store.cachedServerLibrary == null;
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadServer());
  }

  void _onDownloadsChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    TabScrollTop.unregister(3, _scroll);
    _scroll.dispose();
    _chipScroll.dispose();
    DownloadManager.instance.removeListener(_onDownloadsChanged);
    NovelDownloads.instance.removeListener(_onDownloadsChanged);
    super.dispose();
  }

  /// Refresh the shared server cache (v1.4.9): the fetch lives in
  /// AppStore.refreshServerLibrary, which keeps the old cache on
  /// failure and notifies both screens. This screen only tracks the
  /// local loading/error UI state. With a cache present the refresh
  /// is silent — the cached lists stay on screen, so the counts
  /// never flash to 0 while the network revalidates.
  Future<void> _loadServer({bool silent = false}) async {
    final store = context.read<AppStore>();
    if (!store.loggedIn) return;
    final hadCache = store.cachedServerLibrary != null;
    if (!silent && !hadCache) setState(() => _loadingServer = true);
    setState(() {
      _syncing = true;
      _serverError = false;
      _historyFailed = false;
    });
    final ok = await store.refreshServerLibrary(force: true);
    if (!mounted) return;
    setState(() {
      _loadingServer = false;
      _syncing = false;
      _serverError = !ok && store.cachedServerLibrary == null;
      _historyFailed = store.serverHistoryFailed;
    });
    if (!ok) {
      // Re-probe connectivity so the offline banner appears promptly
      // when the device is offline (v1.4.1 offline fix).
      store.noteLoadFailed();
    }
  }

  /// Counts from the SAME source of truth as the You screen
  /// (v1.4.9): AppStore's cached server lists when logged in, the
  /// local guest lists when logged out — mode-filtered either way.
  int get _bookmarkCount => context.read<AppStore>().libraryBookmarkCount;

  int get _historyCount => context.read<AppStore>().libraryHistoryCount;

  int get _downloadsCount {
    final store = context.read<AppStore>();
    if (store.isNovel) return NovelDownloads.instance.chapterCount;
    return DownloadManager.instance.downloadedChapters
        .where((c) => c.isAdult == store.adult && !isNovelId(c.mangaId))
        .length;
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AppStore>();
    if (store.isMovies) {
      return MoviesLibraryScreen(onGoBrowse: widget.onGoBrowse);
    }
    if (store.isAnime) {
      return AnimeLibraryScreen(onGoBrowse: widget.onGoBrowse);
    }
    if (store.isDrama) {
      return DramaLibraryScreen(onGoBrowse: widget.onGoBrowse ?? () {});
    }
    // v1.8.6 Library redesign (user): the user-info card is the
    // persistent Library header on EVERY tab — Bookmarks, History
    // and Downloads. Its four buttons ARE the tab switchers (plus
    // the Mode switch), so the duplicate tab pills below are gone,
    // and so is the Continue Reading slider (the History tab does
    // that job; Home keeps its own Continue Reading rail).
    return Column(
      children: [
        _buildAccountCard(store),
        Expanded(
          child: _tab == 2
              ? (store.isNovel
                  ? NovelDownloadsScreen(onBrowse: widget.onGoBrowse)
                  : DownloadsScreen(onBrowse: widget.onGoBrowse))
              : RefreshIndicator(
                  onRefresh: () => _loadServer(silent: true),
                  color: XcomixTheme.modePrimary(store.adult),
                  backgroundColor:
                      store.adult ? XcomixTheme.adultPanel : XcomixTheme.panel,
                  child: CustomScrollView(
                    controller: _scroll,
                    slivers: [
                      if (_tab == 0)
                        ..._buildBookmarksSlivers(store)
                      else
                        _buildHistorySliver(store),
                      // v1.8.9: clear the floating nav.
                      const SliverToBoxAdapter(
                          child: SizedBox(height: kFloatingNavClearance)),
                    ],
                  ),
                ),
        ),
      ],
    );
  }

  /// Open the reader straight at a saved chapter. The chapter list is
  /// empty here on purpose: the reader loads the series' list itself
  /// on open (v1.4.5, Issue 1), so prev/next work immediately.
  void _openReader(Manga manga, String chapterId) {
    final number = chapterNumberFromId(chapterId);
    if (isNovelManga(manga)) {
      Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => NovelReaderScreen(
              manga: manga,
              chapter: Chapter(
                  id: chapterId,
                  mangaId: manga.id,
                  number: number,
                  title: number.isNotEmpty ? 'Chapter $number' : ''),
              allChapters: const [])));
      return;
    }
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

  /// Mode button in the header card (v1.8.6): same flow as the
  /// header pill — 18+ confirm when switching to Adult, instant
  /// switch back to Safe.
  Future<void> _toggleMode() async {
    final store = context.read<AppStore>();
    if (store.adult) {
      await switchModeInstantly(store, ContentMode.safe);
      return;
    }
    final ok = await showAdultConfirmDialog(context);
    if (ok && mounted) {
      await switchModeInstantly(store, ContentMode.adult);
    }
  }

  // ---------- Account header card ----------

  Widget _buildAccountCard(AppStore store) {
    final loggedIn = store.loggedIn;
    final username =
        '${store.user?['username'] ?? store.user?['email'] ?? 'Your library'}';
    final email = '${store.user?['email'] ?? ''}';
    final initial = username.isNotEmpty ? username[0].toUpperCase() : '?';

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
      child: Entrance(
        // Solid hairline frame (v1.4.1: the gradient border was the
        // same rainbow chrome as the buttons).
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
                        backgroundColor: store.adult
                            ? XcomixTheme.adultPanel
                            : XcomixTheme.panel,
                        child: loggedIn
                            ? Text(
                                initial,
                                style: const TextStyle(
                                    fontSize: 22,
                                    fontWeight: FontWeight.w800,
                                    color: XcomixTheme.crimson),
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
                                    ? email
                                    : 'Synced across devices')
                                : 'Sign in to sync your library',
                            style: const TextStyle(
                                fontSize: 12, color: XcomixTheme.dimText),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                    if (loggedIn)
                      IconButton(
                        tooltip: 'Sync now',
                        onPressed:
                            _syncing ? null : () => _loadServer(silent: true),
                        icon: _syncing
                            ? const ShimmerBox(
                                width: 20, height: 20, radius: 10)
                            : Icon(Icons.sync,
                                color: XcomixTheme.modePrimary(store.adult)),
                      )
                    else
                      SizedBox(
                        width: 104,
                        child: NeonButton(
                          label: 'Sign in',
                          onPressed: () => _showAuthSheet(),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    _statTile(Icons.bookmark, '$_bookmarkCount', 'Bookmarks',
                        tab: 0),
                    const SizedBox(width: 10),
                    _statTile(Icons.history, '$_historyCount', 'History',
                        tab: 1),
                    const SizedBox(width: 10),
                    _statTile(Icons.download_outlined, '$_downloadsCount',
                        'Downloads',
                        tab: 2),
                    const SizedBox(width: 10),
                    if (store.isNovel)
                      // Novels: no 18+ toggle — tile switches media
                      // back to Manga instead (never a dead button).
                      _statTile(Icons.auto_stories, 'Manga', 'Switch',
                          onTap: () => store.setMediaMode(MediaMode.manga),
                          modeTile: true)
                    else
                      _statTile(Icons.shield_outlined,
                          store.adult ? '18+' : 'Safe', 'Mode',
                          onTap: _toggleMode, modeTile: true),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// One header button (v1.8.6): Bookmarks / History / Downloads
  /// switch tabs, Mode switches Safe/18+. The selected tab is
  /// unmistakable — accent fill, accent border + glow, accent
  /// icon/value; the rest stay muted. The Mode tile always carries
  /// the current mode accent so its state reads at a glance.
  Widget _statTile(IconData icon, String value, String label,
      {int? tab, VoidCallback? onTap, bool modeTile = false}) {
    final adult = context.read<AppStore>().adult;
    final accent = XcomixTheme.modePrimary(adult);
    final selected = tab != null && _tab == tab;
    final highlighted = selected || modeTile;
    return Expanded(
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: ValueKey('library-tab-$label'),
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
                  ? [
                      BoxShadow(
                        color: accent.withOpacity(0.35),
                        blurRadius: 16,
                      ),
                    ]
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
                // FittedBox: "BOOKMARKS" micro-label must fit the
                // tile on one line at 390dp (v1.4.7 F-7).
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

  // ---------- Bookmarks ----------

  /// Bookmarks tab as slivers: the status filter row (v1.4.8) above the
  /// grid, when there is anything to filter. The filter applies to the
  /// mode-filtered list; counts are per status.
  List<Widget> _buildBookmarksSlivers(AppStore store) {
    if (store.loggedIn) {
      // Loading shimmer ONLY when there is genuinely no cached data
      // yet (v1.4.9, Issue 2): with a cache the grid renders from it
      // immediately, even while the background refresh runs.
      if (_loadingServer && store.cachedServerLibrary == null) {
        return [_loadingBookmarkGrid()];
      }
      // Offline / backend down with nothing loaded yet: an error state
      // with Retry — not "No bookmarks yet." (v1.4.1 offline fix).
      if (_serverError && store.cachedServerLibrary == null) {
        return [
          SliverFillRemaining(
            child: EmptyState(
              icon: Icons.cloud_off_outlined,
              message: 'Could not load your library.',
              detail: 'Check your connection and try again.',
              onRetry: () => _loadServer(),
            ),
          ),
        ];
      }
      // STRICT TWO-MODE: only the current mode's bookmarks are shown.
      // Effective status = local override, else the server status
      // (v1.4.8: the picker writes both).
      final entries = store
          .serverLibraryEntries()
          .map((e) => (
                manga: e.manga,
                status:
                    store.libraryStatusFor(e.manga.id, serverStatus: e.status),
              ))
          .toList();
      if (entries.isEmpty) {
        return [
          SliverFillRemaining(
            child: _emptyWithBrowse(
              icon: Icons.bookmark_outline,
              title: 'No bookmarks yet',
              detail: 'Open a title and tap the bookmark icon to save it here.',
            ),
          ),
        ];
      }
      return _filteredBookmarkSlivers(
        entries,
        onRemove: (m) async {
          // A failed remove used to throw out of the tap handler as
          // an unhandled async error (v1.5.2: the DELETE can fail
          // whenever the device is offline or the server is down)
          // and left the user with no feedback. Catch it, say so in
          // plain words (never the raw error — it can name the
          // backend), and refresh so the bookmark stays.
          try {
            await store.removeFromLibrary(m.id);
          } catch (_) {
            if (mounted) {
              // No explicit background (v1.7.5 audit): the theme's
              // mode-aware snackBarTheme applies.
              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                  content: Text('Could not remove. Please try again.')));
            }
          }
          _loadServer(silent: true);
        },
      );
    }
    final entries = store.guestBookmarkEntries();
    if (entries.isEmpty) {
      return [
        SliverFillRemaining(
          child: _emptyWithBrowse(
            icon: Icons.bookmark_outline,
            title: 'No bookmarks yet',
            detail:
                'Open a title and tap the bookmark icon to save it here. Sign in to sync bookmarks across devices.',
          ),
        ),
      ];
    }
    return _filteredBookmarkSlivers(entries);
  }

  /// Filter row + grid for a non-empty bookmark list. A filter that
  /// matches nothing shows a plain note (no Browse button — the titles
  /// exist, just under another status).
  List<Widget> _filteredBookmarkSlivers(
    List<({Manga manga, String status})> entries, {
    Future<void> Function(Manga)? onRemove,
  }) {
    final filtered = _statusFilter == 'all'
        ? entries
        : entries.where((e) => e.status == _statusFilter).toList();
    final out = <Widget>[
      SliverToBoxAdapter(child: _buildStatusFilterRow(entries)),
    ];
    if (filtered.isEmpty) {
      out.add(
        SliverFillRemaining(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(32, 24, 32, 32),
              child: Text(
                'No ${readingStatusLabel(_statusFilter)} titles yet.\n'
                'Titles you mark as ${readingStatusLabel(_statusFilter)} '
                'will appear here.',
                textAlign: TextAlign.center,
                style: const TextStyle(
                    fontSize: 13, color: XcomixTheme.dimText, height: 1.4),
              ),
            ),
          ),
        ),
      );
      return out;
    }
    out.add(_bookmarkGrid(filtered, onRemove: onRemove));
    return out;
  }

  /// Reading-status filter chips: All / Reading / Plan to Read /
  /// Complete / Dropped, each with its count. ONE horizontal slider
  /// row (v1.8.7, user: "don't stack them like this make it a
  /// slider") — the old Wrap stacked them in two uneven rows. The
  /// row scrolls sideways; tapping a chip scrolls it fully into
  /// view so the selected filter is always visible.
  Widget _buildStatusFilterRow(List<({Manga manga, String status})> entries) {
    int countFor(String filter) => filter == 'all'
        ? entries.length
        : entries.where((e) => e.status == filter).length;
    final filters = <(String, String)>[
      ('all', 'All'),
      for (final s in kReadingStatuses) (s, readingStatusLabel(s)),
    ];
    return SizedBox(
      height: 44,
      child: ListView.separated(
        key: const ValueKey('library-status-chip-slider'),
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

  /// Status picker (v1.4.8): a bottom sheet with the four reading
  /// statuses. Opened by tapping the status pill on a card or by
  /// long-pressing the card. The choice is saved by the store
  /// (local first, server best-effort when logged in); the pill
  /// updates immediately from the local override.
  Future<void> _showStatusPicker(Manga m, String currentStatus) async {
    final picked = await showModalBottomSheet<String>(
      context: context,
      // Mode-aware sheet (v1.7.5 audit): adultPanel in adult mode,
      // background2 in safe mode.
      backgroundColor: context.read<AppStore>().adult
          ? XcomixTheme.adultPanel
          : XcomixTheme.background2,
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
                m.title,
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
                    color: s == currentStatus
                        ? XcomixTheme.crimson
                        : XcomixTheme.dimText,
                  ),
                  title: Text(
                    readingStatusLabel(s),
                    style: const TextStyle(
                        color: XcomixTheme.text, fontWeight: FontWeight.w600),
                  ),
                  trailing: s == currentStatus
                      ? const Icon(Icons.check, color: XcomixTheme.crimson)
                      : null,
                  onTap: () => Navigator.pop(ctx, s),
                ),
            ],
          ),
        ),
      ),
    );
    if (picked == null || picked == currentStatus || !mounted) return;
    final store = context.read<AppStore>();
    await store.setLibraryStatus(m, picked);
    if (!mounted) return;
    if (store.loggedIn) _loadServer(silent: true);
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

  /// Status pill (v1.4.8, Issue 4): the old pill was a full-size
  /// NeonPill (13dp text + 14x8 padding) — on a ~115dp grid card
  /// "READING" filled most of the card width and read as huge. The
  /// status pill is now a purpose-built micro pill: 10dp text with
  /// a 1.15x scaler clamp and tight padding, so it stays a small
  /// badge at 1.0x and at a 2.0x system font alike. Tapping it opens
  /// the status picker.
  Widget _statusPill(String status) {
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
        readingStatusLabel(status).toUpperCase(),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        textScaler:
            MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.15),
        style: const TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.5,
          color: Colors.white,
        ),
      ),
    );
  }

  /// Shimmer skeleton grid shown while the server library loads.
  Widget _loadingBookmarkGrid() {
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
      sliver: SliverGrid(
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 3,
          mainAxisSpacing: 14,
          crossAxisSpacing: 10,
          childAspectRatio: 0.62,
        ),
        delegate: SliverChildBuilderDelegate(
          (context, i) => const ShimmerCard(),
          childCount: 6,
        ),
      ),
    );
  }

  /// Empty state with a title, an explanation and a Browse call to
  /// action — never a bare "No bookmarks yet." with nowhere to go.
  Widget _emptyWithBrowse({
    required IconData icon,
    required String title,
    required String detail,
  }) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(32, 24, 32, 32),
        child: GlassPanel(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: XcomixTheme.crimson.withOpacity(0.14),
                  border:
                      Border.all(color: XcomixTheme.crimson.withOpacity(0.35)),
                ),
                child: Icon(icon, size: 28, color: XcomixTheme.crimson),
              ),
              const SizedBox(height: 14),
              Text(
                title,
                textAlign: TextAlign.center,
                style: XcomixTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              Text(
                detail,
                textAlign: TextAlign.center,
                style: const TextStyle(
                    fontSize: 13, color: XcomixTheme.dimText, height: 1.4),
              ),
              const SizedBox(height: 20),
              NeonButton(
                label: 'Browse titles',
                icon: Icons.grid_view,
                onPressed: () {
                  if (widget.onGoBrowse != null) {
                    widget.onGoBrowse!();
                  } else {
                    Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const BrowseScreen()),
                    );
                  }
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _bookmarkGrid(List<({Manga manga, String status})> entries,
      {Future<void> Function(Manga)? onRemove}) {
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
      sliver: SliverGrid(
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 3,
          mainAxisSpacing: 14,
          crossAxisSpacing: 10,
          childAspectRatio: 0.62,
        ),
        delegate: SliverChildBuilderDelegate(
          (context, i) {
            final m = entries[i].manga;
            final status = entries[i].status;
            // v1.8.5: no per-card entrance animation in grids.
            // Long-press the card to change its reading status.
            return GestureDetector(
              onLongPress: () => _showStatusPicker(m, status),
              child: Stack(
                children: [
                  Builder(
                    builder: (cardCtx) {
                      final store = cardCtx.read<AppStore>();
                      return MangaCard(
                        manga: m,
                        onTap: () => Navigator.of(cardCtx)
                            .push(MaterialPageRoute(
                                builder: (_) => DetailScreen(manga: m)))
                            .then((_) {
                          if (store.loggedIn) {
                            _loadServer(silent: true);
                          }
                        }),
                      );
                    },
                  ),
                  // Status pill (v1.4.8, Issue 4): micro pill, not
                  // a full-size NeonPill — see _statusPill.
                  Positioned(
                    top: 6,
                    left: 6,
                    child: InkWell(
                      onTap: () => _showStatusPicker(m, status),
                      borderRadius: BorderRadius.circular(999),
                      child: _statusPill(status),
                    ),
                  ),
                  if (onRemove != null)
                    Positioned(
                      top: 4,
                      right: 4,
                      child: InkWell(
                        onTap: () => onRemove(m),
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
              ),
            );
          },
          childCount: entries.length,
        ),
      ),
    );
  }

  // ---------- History ----------

  Widget _buildHistorySliver(AppStore store) {
    if (store.loggedIn) {
      // Loading shimmer ONLY when there is genuinely no cached data
      // yet (v1.4.9, Issue 2) — a cache renders immediately.
      if (_loadingServer && store.cachedServerHistory == null) {
        return _loadingHistoryList();
      }
      // Offline / backend down with nothing loaded yet: an error state
      // with Retry — not "No reading history yet." (v1.4.1 offline fix).
      // A history-only failure (library loaded fine) shows the same
      // error when it leaves the list empty; a genuinely empty history
      // (fetch succeeded) still shows the empty state below.
      final cachedHistory = store.cachedServerHistory;
      final historyUnavailable = cachedHistory == null
          ? (_serverError || _historyFailed)
          : (_historyFailed && cachedHistory.isEmpty && !_loadingServer);
      if (historyUnavailable) {
        return SliverFillRemaining(
          child: EmptyState(
            icon: Icons.history,
            message: 'Could not load your history.',
            detail: 'Check your connection and try again.',
            onRetry: () => _loadServer(),
          ),
        );
      }
      // STRICT TWO-MODE: only the current mode's history is shown
      // (classified by the manga-id source key — see _historyRowIsAdult).
      // One entry per series (v1.8.9), latest chapter shown.
      final items = store.groupedServerHistoryEntries();
      if (items.isEmpty) {
        return SliverFillRemaining(
          child: _emptyWithBrowse(
            icon: Icons.history,
            title: 'No reading history yet',
            detail: 'Titles you start reading will appear here.',
          ),
        );
      }
      return _groupedHistory(items);
    }
    final items = store.continueReading();
    if (items.isEmpty) {
      return SliverFillRemaining(
        child: _emptyWithBrowse(
          icon: Icons.history,
          title: 'Nothing here yet',
          detail:
              'Titles you start reading will appear here. Sign in to sync history across devices.',
        ),
      );
    }
    // Guest history (v1.8.6 restyle): premium resume rows, same
    // design as the signed-in list.
    final adult = store.adult;
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
      sliver: SliverList(
        delegate: SliverChildListDelegate([
          _historySectionTitle('Recently read', items.length, adult),
          ...items.map((e) => _historyRow(
                key: ValueKey('history-${e.manga.id}'),
                coverUrl: e.manga.coverUrl,
                title: e.manga.title,
                chapterId: e.chapterId,
                adult: adult,
                onTap: () => _openReader(e.manga, e.chapterId),
                onRemove: () => store.removeContinue(e.manga.id),
              )),
        ]),
      ),
    );
  }

  /// Shimmer skeleton rows shown while the server history loads.
  Widget _loadingHistoryList() {
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      sliver: SliverList(
        delegate: SliverChildBuilderDelegate(
          (context, i) => const Padding(
            padding: EdgeInsets.only(bottom: 8),
            child: ShimmerBox(width: double.infinity, height: 82, radius: 16),
          ),
          childCount: 5,
        ),
      ),
    );
  }

  /// Groups server history into Today / Yesterday / Earlier
  /// sections (v1.8.6 restyle).
  Widget _groupedHistory(List<HistoryEntry> items) {
    final adult = context.read<AppStore>().adult;
    final now = DateTime.now();
    final today = <HistoryEntry>[];
    final yesterday = <HistoryEntry>[];
    final earlier = <HistoryEntry>[];
    for (final h in items) {
      final dt = h.updatedAt != null
          ? DateTime.tryParse(h.updatedAt!)?.toLocal()
          : null;
      if (dt == null) {
        earlier.add(h);
        continue;
      }
      final day = DateTime(dt.year, dt.month, dt.day);
      final todayStart = DateTime(now.year, now.month, now.day);
      final diff = todayStart.difference(day).inDays;
      if (diff <= 0) {
        today.add(h);
      } else if (diff == 1) {
        yesterday.add(h);
      } else {
        earlier.add(h);
      }
    }
    final sections = <Widget>[];
    void addSection(String title, List<HistoryEntry> list) {
      if (list.isEmpty) return;
      sections.add(_historySectionTitle(title, list.length, adult));
      sections.addAll(list.map((h) {
        final manga = Manga(
          id: h.mangaId,
          slug: h.slug,
          title: h.title,
          coverUrl: h.coverUrl,
          status: '',
          type: '',
          isAdult: _historyRowIsAdult(h) ?? false,
          sourceUrl: h.sourceUrl,
          source: sourceKeyFromMangaId(h.mangaId),
        );
        final chapterId = h.chapterId;
        return _historyRow(
          key: ValueKey('history-${h.mangaId}'),
          coverUrl: h.coverUrl,
          title: h.title,
          chapterId: chapterId,
          timeLabel: h.updatedAt != null ? timeAgo(h.updatedAt) : null,
          adult: adult,
          // Tap resumes straight into the reader at the last-read
          // chapter; rows without a chapter open the series page.
          onTap: chapterId != null && chapterId.isNotEmpty
              ? () => _openReader(manga, chapterId)
              : h.slug.isNotEmpty
                  ? () => Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) => DetailScreen(manga: manga)))
                  : null,
          onRemove: () => _removeHistoryEntry(h),
        );
      }));
    }

    addSection('Today', today);
    addSection('Yesterday', yesterday);
    addSection('Earlier', earlier);
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
      sliver: SliverList(delegate: SliverChildListDelegate(sections)),
    );
  }

  /// Remove one title from history (v1.8.6): server row + local
  /// continue entry. Returns false when the server refused, so the
  /// swipe slides back and the row stays — never fake-removed.
  Future<bool> _removeHistoryEntry(HistoryEntry h) async {
    final store = context.read<AppStore>();
    final ok = await store.removeHistory(h.mangaId);
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not remove. Please try again.')));
    }
    return ok;
  }

  Widget _historySectionTitle(String title, int count, bool adult) {
    return Padding(
      padding: const EdgeInsets.only(top: 14, bottom: 10),
      child: Row(
        children: [
          Container(
            width: 3.5,
            height: 16,
            decoration: BoxDecoration(
              color: XcomixTheme.modePrimary(adult),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            title,
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w800,
              color: XcomixTheme.titleText,
            ),
            textScaler:
                MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.15),
          ),
          const SizedBox(width: 8),
          Text(
            '$count',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: XcomixTheme.modePrimary(adult),
            ),
          ),
        ],
      ),
    );
  }

  /// One history row (v1.8.7 restyle to MATCH the app style — the
  /// v1.8.6 mode-accent chip + play button clashed with the rest
  /// of Library): same GlassPanel card, crimson primary like the
  /// bookmarks READING pill / selected status chip / nav, micro
  /// uppercase chapter chip in that same pill language. Tap
  /// resumes, swipe/trash removes.
  Widget _historyRow({
    required Key key,
    required String coverUrl,
    required String title,
    String? chapterId,
    String? timeLabel,
    required bool adult,
    VoidCallback? onTap,
    required Future<bool> Function() onRemove,
  }) {
    const accent = XcomixTheme.crimson;
    final number = chapterId != null && chapterId.isNotEmpty
        ? chapterNumberFromId(chapterId)
        : '';
    final card = GlassPanel(
      radius: 20,
      padding: const EdgeInsets.all(12),
      onTap: onTap,
      child: Row(
        children: [
          Container(
            decoration: BoxDecoration(
              border: Border.all(color: Colors.white.withOpacity(0.10)),
              borderRadius: BorderRadius.circular(12),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(11),
              child: ScrapedImage(
                url: coverUrl,
                width: 54,
                height: 81,
                cacheWidth: 180,
                fit: BoxFit.cover,
                fallbackLabel: coverFallbackInitial(title),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textScaler: MediaQuery.textScalerOf(context)
                      .clamp(maxScaleFactor: 1.15),
                  style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 14.5,
                      height: 1.25,
                      color: XcomixTheme.titleText),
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
                        color: accent,
                        borderRadius: BorderRadius.circular(999),
                        boxShadow: [
                          BoxShadow(
                            color: accent.withOpacity(0.28),
                            blurRadius: 8,
                          ),
                        ],
                      ),
                      child: Text(
                        number.isNotEmpty
                            ? 'LAST READ CH. $number'
                            : 'CONTINUE READING',
                        maxLines: 1,
                        textScaler: MediaQuery.textScalerOf(context)
                            .clamp(maxScaleFactor: 1.15),
                        style: const TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.5,
                          color: Colors.white,
                        ),
                      ),
                    ),
                    if (timeLabel != null && timeLabel.isNotEmpty)
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.schedule,
                              size: 13, color: XcomixTheme.dimText),
                          const SizedBox(width: 4),
                          Text(
                            timeLabel,
                            maxLines: 1,
                            textScaler: MediaQuery.textScalerOf(context)
                                .clamp(maxScaleFactor: 1.15),
                            style: const TextStyle(
                                fontSize: 11.5, color: XcomixTheme.dimText),
                          ),
                        ],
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
                  color: accent,
                  boxShadow: [
                    BoxShadow(
                      color: accent.withOpacity(0.4),
                      blurRadius: 12,
                    ),
                  ],
                ),
                child: const Icon(
                  Icons.play_arrow,
                  size: 20,
                  color: Colors.white,
                ),
              ),
              IconButton(
                tooltip: 'Remove from history',
                visualDensity: VisualDensity.compact,
                onPressed: () => onRemove(),
                icon: const Icon(Icons.delete_outline,
                    size: 19, color: XcomixTheme.dimText),
              ),
            ],
          ),
        ],
      ),
    );
    return Padding(
      key: key,
      padding: const EdgeInsets.only(bottom: 10),
      child: Dismissible(
        key: ValueKey('dismiss-${key.toString()}'),
        direction: DismissDirection.endToStart,
        confirmDismiss: (_) => onRemove(),
        background: Container(
          alignment: Alignment.centerRight,
          padding: const EdgeInsets.only(right: 20),
          decoration: BoxDecoration(
            color: XcomixTheme.crimson.withOpacity(0.85),
            borderRadius: BorderRadius.circular(20),
          ),
          child:
              const Icon(Icons.delete_outline, color: Colors.white, size: 24),
        ),
        child: card,
      ),
    );
  }

  void _showAuthSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      // Mode-aware sheet (v1.7.5 audit): adultPanel in adult mode,
      // background2 in safe mode.
      backgroundColor: context.read<AppStore>().adult
          ? XcomixTheme.adultPanel
          : XcomixTheme.background2,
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
}
