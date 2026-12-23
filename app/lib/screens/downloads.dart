// Downloads screen (v1.7.7 redesign) — ONLY downloaded series:
// cover, title, downloaded chapter count, size, live status, unread
// badge, new-chapters indicator. Tap a series -> its info page,
// fully offline from persisted series info. Expand for chapter
// management. Queue controls, search, sort, storage manager.
// Usable as a tab body (no Scaffold of its own).
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../download_settings.dart';
import '../downloads.dart';
import '../fx.dart';
import '../image_scraper.dart';
import '../models.dart';
import '../offline_banner.dart';
import '../store.dart';
import '../theme.dart';
import '../widgets.dart';
import 'browse.dart';
import 'detail.dart';
import 'reader.dart';

String _formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

String _count(int n, String singular) => '$n $singular${n == 1 ? '' : 's'}';

String _formatDate(DateTime dt) {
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
  final d = dt.toLocal();
  return '${d.day} ${months[d.month - 1]} ${d.year}';
}

enum _SortMode { recent, size, name }

class DownloadsScreen extends StatefulWidget {
  final VoidCallback? onBrowse;
  final bool showOfflineBanner;

  const DownloadsScreen(
      {super.key, this.onBrowse, this.showOfflineBanner = false});

  @override
  State<DownloadsScreen> createState() => _DownloadsScreenState();
}

class _DownloadsScreenState extends State<DownloadsScreen> {
  final _scroll = ScrollController();
  bool _loading = true;
  final Set<String> _expanded = {};
  String _query = '';
  _SortMode _sort = _SortMode.recent;
  int _storageLimitMb = 0;

  static const _kInitTimeout = Duration(seconds: 10);
  Timer? _initTimer;

  @override
  void initState() {
    super.initState();
    TabScrollTop.register(3, _scroll);
    DownloadManager.instance.init().then((_) {
      if (mounted) setState(() => _loading = false);
    });
    DownloadSettings.storageLimitMb().then((v) {
      if (mounted) setState(() => _storageLimitMb = v);
    });
    _initTimer = Timer(_kInitTimeout, () {
      if (mounted && _loading) setState(() => _loading = false);
    });
  }

  @override
  void dispose() {
    _initTimer?.cancel();
    TabScrollTop.unregister(3, _scroll);
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final content = _loading ? _loadingShimmer() : _buildList(context);
    if (!widget.showOfflineBanner) return content;
    return Column(
      children: [
        OfflineBanner(onRetry: _reload),
        Expanded(child: content),
      ],
    );
  }

  void _reload() {
    DownloadManager.instance.init().then((_) {
      if (mounted) setState(() {});
    });
  }

  Widget _buildList(BuildContext context) {
    final store = context.watch<AppStore>();
    final adult = store.adult;
    final accent = XcomixTheme.modePrimary(adult);
    return ListenableBuilder(
      listenable: DownloadManager.instance,
      builder: (context, _) {
        final dm = DownloadManager.instance;
        // v1.8.2: totals/storage/delete use the UNFILTERED mode
        // list; search filters display only. Previously searching
        // shrank "storage used" and Delete-all silently deleted
        // only the matching series.
        final allSummaries = dm.seriesSummaries(adult: adult);
        var summaries = allSummaries;
        final active =
            dm.activeDownloads.where((a) => a.isAdult == adult).toList();
        if (summaries.isEmpty) {
          final hasOtherMode = dm.seriesSummaries(adult: !adult).isNotEmpty;
          return _emptyState(otherMode: hasOtherMode, adult: adult);
        }
        // Search within downloaded series (offline).
        if (_query.trim().isNotEmpty) {
          final q = _query.trim().toLowerCase();
          summaries = summaries
              .where((s) => s.title.toLowerCase().contains(q))
              .toList();
        }
        switch (_sort) {
          case _SortMode.recent:
            break; // aggregate order: newest activity first
          case _SortMode.size:
            summaries.sort((a, b) => b.totalBytes.compareTo(a.totalBytes));
            break;
          case _SortMode.name:
            summaries.sort((a, b) =>
                a.title.toLowerCase().compareTo(b.title.toLowerCase()));
            break;
        }
        final totalBytes =
            allSummaries.fold<int>(0, (sum, s) => sum + s.totalBytes);
        final totalChapters =
            allSummaries.fold<int>(0, (sum, s) => sum + s.downloadedCount);
        final overall = dm.overallProgressFor(adult);
        return ListView(
          controller: _scroll,
          padding:
              const EdgeInsets.fromLTRB(16, 14, 16, 24 + kFloatingNavClearance),
          children: [
            _storageSummary(dm, allSummaries, totalBytes, totalChapters, active,
                overall, accent, adult),
            const SizedBox(height: 14),
            _searchAndSort(accent),
            if (dm.wifiBlocked) ...[
              const SizedBox(height: 12),
              _wifiBlockedBanner(adult),
            ],
            const SizedBox(height: 18),
            const Text('DOWNLOADED SERIES', style: XcomixTheme.microLabel),
            const SizedBox(height: 12),
            if (summaries.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 24),
                child: Text(
                  'No downloaded series match your search.',
                  style: TextStyle(color: XcomixTheme.dimText),
                ),
              ),
            for (final s in summaries) _seriesCard(s, store, accent, adult),
          ],
        );
      },
    );
  }

  Widget _loadingShimmer() {
    // Structured skeleton (v1.8.8): cover thumb + title/meta lines
    // per row, matching the loaded series cards — the old plain
    // slabs read as blank black cards, not loading.
    Widget row() => const Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ShimmerBox(width: 52, height: 72, radius: 10),
            SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ShimmerBox(width: double.infinity, height: 14, radius: 6),
                  SizedBox(height: 8),
                  ShimmerBox(width: 140, height: 11, radius: 6),
                  SizedBox(height: 8),
                  ShimmerBox(width: 90, height: 11, radius: 6),
                ],
              ),
            ),
          ],
        );
    return ListView(
      padding:
          const EdgeInsets.fromLTRB(16, 14, 16, 24 + kFloatingNavClearance),
      children: [
        const ShimmerBox(width: 180, height: 16, radius: 6),
        const SizedBox(height: 14),
        const ShimmerBox(width: double.infinity, height: 48, radius: 16),
        const SizedBox(height: 20),
        for (var i = 0; i < 4; i++) ...[
          row(),
          const SizedBox(height: 22),
        ],
      ],
    );
  }

  Widget _emptyState({bool otherMode = false, bool adult = false}) {
    return ListView(
      padding:
          const EdgeInsets.fromLTRB(16, 14, 16, 24 + kFloatingNavClearance),
      children: [
        const SizedBox(height: 48),
        EmptyState(
          icon: Icons.download_outlined,
          message: otherMode
              ? 'No downloads in ${adult ? '18+' : 'Safe'} mode.\nSwitch modes to see your other downloads.'
              : 'No downloads yet.\nDownload chapters to read them offline.',
        ),
        const SizedBox(height: 16),
        NeonButton(
          label: 'Browse titles',
          icon: Icons.grid_view,
          onPressed: _goBrowse,
        ),
      ],
    );
  }

  /// Near-opaque dark panel fill (v1.7.8): the old translucent glass
  /// + accent glow over the aurora background washed these cards
  /// teal in Safe mode. Accent is now text/icon/border only.
  static Color _panelFill(bool adult) =>
      adult ? const Color(0xF21A121C) : const Color(0xF214172A);

  /// Balanced card action button: same height/radius/type for every
  /// action in the storage card, so no button dwarfs its neighbour.
  Widget _cardButton({
    required IconData icon,
    required String label,
    required VoidCallback onPressed,
    Color? foreground,
    Color? borderColor,
  }) {
    final fg = foreground ?? XcomixTheme.text;
    return SizedBox(
      height: 44,
      child: Material(
        color: Colors.white.withOpacity(0.05),
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          onTap: onPressed,
          borderRadius: BorderRadius.circular(14),
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                  color: borderColor ?? Colors.white.withOpacity(0.16)),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 17, color: fg),
                const SizedBox(width: 7),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textScaler: MediaQuery.textScalerOf(context)
                        .clamp(maxScaleFactor: 1.15),
                    style: TextStyle(
                        color: fg, fontSize: 13.5, fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _goBrowse() {
    if (widget.onBrowse != null) {
      widget.onBrowse!();
    } else {
      Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => const BrowseScreen()),
      );
    }
  }

  // ---------- Storage manager ----------

  Widget _storageSummary(
    DownloadManager dm,
    List<DownloadedSeriesSummary> summaries,
    int totalBytes,
    int totalChapters,
    List<ActiveDownload> active,
    double? overall,
    Color accent,
    bool adult,
  ) {
    final warning = DownloadSettings.storageWarning(
        totalBytes: totalBytes, limitMb: _storageLimitMb);
    final downloading =
        active.where((a) => a.state == DownloadState.downloading).length;
    final queued = active.where((a) => a.state == DownloadState.queued).length;
    // v1.7.8 organization: dark panel, accent as icon/text only, and
    // every action the same balanced button — no teal wash, no giant
    // red slab, no low-contrast purple label.
    return GlassPanel(
      padding: const EdgeInsets.all(16),
      fillColor: _panelFill(adult),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: accent.withOpacity(0.14),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: accent.withOpacity(0.35)),
                ),
                child: Icon(Icons.download_outlined, color: accent, size: 22),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${_formatBytes(totalBytes)} used',
                      style: const TextStyle(
                          fontSize: 19,
                          fontWeight: FontWeight.w800,
                          color: XcomixTheme.titleText),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${summaries.length} series · '
                      '${_count(totalChapters, 'chapter')} downloaded',
                      style: const TextStyle(
                          fontSize: 12.5, color: XcomixTheme.dimText),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (warning) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                const Icon(Icons.warning_amber_outlined,
                    size: 16, color: Color(0xFFE3B341)),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Downloads passed your $_storageLimitMb MB storage limit.',
                    style:
                        const TextStyle(fontSize: 12, color: Color(0xFFE3B341)),
                  ),
                ),
              ],
            ),
          ],
          if (active.isNotEmpty) ...[
            const SizedBox(height: 14),
            Text(
              [
                if (downloading > 0)
                  'Downloading ${_count(downloading, 'chapter')}',
                if (queued > 0) '${_count(queued, 'chapter')} queued',
                if (overall != null) '${(overall * 100).round()}% overall',
              ].join(' · '),
              style: TextStyle(
                  fontSize: 12.5, color: accent, fontWeight: FontWeight.w700),
            ),
            if (overall != null) ...[
              const SizedBox(height: 8),
              _progressBar(overall, accent),
            ],
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: _cardButton(
                    icon: dm.allPaused ? Icons.play_arrow : Icons.pause,
                    label: dm.allPaused ? 'Resume all' : 'Pause all',
                    onPressed: () => dm.allPaused
                        ? dm.resumeAll(adult: adult)
                        : dm.pauseAll(adult: adult),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _cardButton(
                    icon: Icons.close,
                    label: 'Cancel queue',
                    onPressed: () => dm.cancelAll(adult: adult),
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _cardButton(
                  icon: Icons.done_all,
                  label: 'Delete read',
                  onPressed: () => _confirmDeleteRead(dm, summaries),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _cardButton(
                  icon: Icons.delete_outline,
                  label: 'Delete all',
                  // Destructive but restrained: muted-red outline +
                  // label, same size as its neighbour.
                  foreground: const Color(0xFFD94F7A),
                  borderColor: XcomixTheme.crimson.withOpacity(0.55),
                  onPressed: () => _confirmDeleteAll(dm, summaries, active),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _progressBar(double value, Color accent) {
    return Container(
      height: 4,
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.10),
        borderRadius: BorderRadius.circular(2),
      ),
      child: Align(
        alignment: Alignment.centerLeft,
        child: FractionallySizedBox(
          widthFactor: value.clamp(0.0, 1.0),
          child: Container(
            decoration: BoxDecoration(
              color: accent,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ),
      ),
    );
  }

  Widget _wifiBlockedBanner(bool adult) {
    return GlassPanel(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      fillColor: _panelFill(adult),
      child: const Row(
        children: [
          Icon(Icons.wifi_off_outlined, size: 18, color: Color(0xFFE3B341)),
          SizedBox(width: 10),
          Expanded(
            child: Text(
              'Wi-Fi only is on — downloads will resume on Wi-Fi.',
              style: TextStyle(color: XcomixTheme.text, fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }

  Widget _searchAndSort(Color accent) {
    return Row(
      children: [
        Expanded(
          child: TextField(
            key: const Key('downloads-search'),
            onChanged: (v) => setState(() => _query = v),
            style: const TextStyle(color: XcomixTheme.text, fontSize: 14),
            decoration: InputDecoration(
              hintText: 'Search downloads',
              hintStyle: const TextStyle(color: XcomixTheme.dimText),
              prefixIcon: const Icon(Icons.search,
                  size: 18, color: XcomixTheme.dimText),
              filled: true,
              fillColor: Colors.white.withOpacity(0.06),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(16),
                borderSide: BorderSide(color: Colors.white.withOpacity(0.12)),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(16),
                borderSide: BorderSide(color: Colors.white.withOpacity(0.12)),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(16),
                borderSide: BorderSide(color: accent),
              ),
              contentPadding: const EdgeInsets.symmetric(vertical: 14),
            ),
          ),
        ),
        const SizedBox(width: 10),
        // Sort button boxed to the search field's height so the row
        // reads as one organized control pair.
        Container(
          width: 48,
          height: 48,
          decoration: BoxDecoration(
            color: Colors.white.withOpacity(0.06),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: Colors.white.withOpacity(0.12)),
          ),
          child: PopupMenuButton<_SortMode>(
            key: const Key('downloads-sort'),
            tooltip: 'Sort downloads',
            padding: EdgeInsets.zero,
            icon: const Icon(Icons.sort, color: XcomixTheme.dimText),
            color: XcomixTheme.background2,
            onSelected: (v) => setState(() => _sort = v),
            itemBuilder: (_) => [
              CheckedPopupMenuItem(
                value: _SortMode.recent,
                checked: _sort == _SortMode.recent,
                child: const Text('Recently downloaded'),
              ),
              CheckedPopupMenuItem(
                value: _SortMode.size,
                checked: _sort == _SortMode.size,
                child: const Text('Largest first'),
              ),
              CheckedPopupMenuItem(
                value: _SortMode.name,
                checked: _sort == _SortMode.name,
                child: const Text('Name A–Z'),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _confirmDeleteAll(
      DownloadManager dm,
      List<DownloadedSeriesSummary> summaries,
      List<ActiveDownload> active) async {
    final ok = await _confirm(
      'Delete all downloads?',
      'Every downloaded chapter in this mode will be removed from this '
          'device. You can download them again later.',
      confirmLabel: 'Delete all',
    );
    if (!ok) return;
    for (final s in summaries) {
      await dm.deleteSeries(s.mangaId);
    }
    for (final a in active) {
      await dm.cancelChapter(a.chapterId);
    }
  }

  /// Bulk-delete downloaded chapters the user has already read.
  Future<void> _confirmDeleteRead(
      DownloadManager dm, List<DownloadedSeriesSummary> summaries) async {
    final store = context.read<AppStore>();
    final readDownloaded = <DownloadedChapter>[];
    for (final s in summaries) {
      final info = dm.offlineDetailFor(s.mangaId);
      final chapters = info?.chapters ??
          s.chapters
              .map((c) => Chapter(
                  id: c.chapterId,
                  mangaId: c.mangaId,
                  number: c.chapterNumber,
                  title: c.chapterTitle))
              .toList();
      final manga = info?.manga ??
          Manga(
            id: s.mangaId,
            slug: s.slug,
            title: s.title,
            coverUrl: s.coverUrl,
            status: '',
            type: '',
            isAdult: s.isAdult,
            source: '',
            sourceUrl: '',
          );
      final readIds = store.readChapterIdsFor(manga, chapters);
      readDownloaded
          .addAll(s.chapters.where((c) => readIds.contains(c.chapterId)));
    }
    if (readDownloaded.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No read downloads to delete.')),
      );
      return;
    }
    final bytes = readDownloaded.fold<int>(0, (sum, c) => sum + c.bytes);
    final ok = await _confirm(
      'Delete read downloads?',
      '${_count(readDownloaded.length, 'read chapter')} '
          '(${_formatBytes(bytes)}) will be removed from this device.',
      confirmLabel: 'Delete',
    );
    if (!ok) return;
    for (final c in readDownloaded) {
      await dm.deleteChapter(c.chapterId);
    }
  }

  Future<bool> _confirm(String title, String message,
      {required String confirmLabel}) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        title: Text(title, style: XcomixTheme.titleMedium),
        content: Text(message, style: const TextStyle(color: XcomixTheme.text)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(confirmLabel,
                style: const TextStyle(color: XcomixTheme.crimson)),
          ),
        ],
      ),
    );
    return result ?? false;
  }

  // ---------- Series cards ----------

  Widget _seriesCard(
      DownloadedSeriesSummary s, AppStore store, Color accent, bool adult) {
    final dm = DownloadManager.instance;
    final expanded = _expanded.contains(s.mangaId);
    final info = dm.seriesInfoFor(s.mangaId);
    // Unread-downloaded badge + new-chapters indicator.
    final detail = dm.offlineDetailFor(s.mangaId);
    var unreadDownloaded = 0;
    var newAvailable = false;
    if (detail != null) {
      final readIds = store.readChapterIdsFor(detail.manga, detail.chapters);
      unreadDownloaded =
          s.chapters.where((c) => !readIds.contains(c.chapterId)).length;
      final downloadedIds = s.chapters.map((c) => c.chapterId).toSet();
      final downloadedNumbers = s.chapters.map((c) => c.chapterNumber).toSet();
      newAvailable = detail.chapters.any((c) =>
          !downloadedIds.contains(c.id) &&
          !downloadedNumbers.contains(c.number) &&
          s.downloadedCount > 0 &&
          info != null);
    }
    final headline = s.headlineActive;
    final localCover = dm.localCoverPath(s.mangaId);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: GlassPanel(
        radius: 20,
        padding: const EdgeInsets.all(14),
        fillColor: _panelFill(adult),
        onTap: () => _openSeries(s),
        child: Column(
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  // Fixed slot: the fallback tile fills it too, so a
                  // missing cover never shifts the card layout.
                  child: SizedBox(
                    width: 64,
                    height: 92,
                    child: localCover != null
                        ? Image.file(File(localCover),
                            width: 64,
                            height: 92,
                            cacheWidth: 192,
                            fit: BoxFit.cover,
                            errorBuilder: (_, __, ___) => ScrapedImage(
                                url: s.coverUrl,
                                width: 64,
                                height: 92,
                                cacheWidth: 192,
                                fit: BoxFit.cover))
                        : ScrapedImage(
                            url: s.coverUrl,
                            width: 64,
                            height: 92,
                            cacheWidth: 192,
                            fit: BoxFit.cover),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        s.title,
                        style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 16,
                            height: 1.25,
                            color: XcomixTheme.titleText),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '${_count(s.downloadedCount, 'chapter')} downloaded'
                        ' · ${_formatBytes(s.totalBytes)}',
                        style: const TextStyle(
                            fontSize: 12.5, color: XcomixTheme.dimText),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          if (unreadDownloaded > 0)
                            _badge('$unreadDownloaded unread', accent),
                          if (newAvailable)
                            _badge('New chapters available',
                                const Color(0xFFE3B341)),
                          if (s.queuedCount > 0)
                            _badge('${s.queuedCount} queued', accent),
                          if (s.pausedCount > 0)
                            _badge(
                                '${s.pausedCount} paused', XcomixTheme.dimText),
                          if (s.failedCount > 0)
                            _badge('${s.failedCount} failed — tap to retry',
                                const Color(0xFFE3B341)),
                        ],
                      ),
                      if (headline != null) ...[
                        const SizedBox(height: 8),
                        Text(
                          _statusLine(headline),
                          style: TextStyle(
                              fontSize: 12,
                              color: headline.state == DownloadState.failed
                                  ? const Color(0xFFE3B341)
                                  : accent,
                              fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 6),
                        _progressBar(headline.progress, accent),
                      ],
                    ],
                  ),
                ),
                Column(
                  children: [
                    IconButton(
                      tooltip: expanded ? 'Collapse' : 'Show chapters',
                      padding: EdgeInsets.zero,
                      constraints:
                          const BoxConstraints(minWidth: 40, minHeight: 40),
                      icon: Icon(
                          expanded
                              ? Icons.keyboard_arrow_up
                              : Icons.keyboard_arrow_down,
                          color: accent),
                      onPressed: () => setState(() {
                        if (expanded) {
                          _expanded.remove(s.mangaId);
                        } else {
                          _expanded.add(s.mangaId);
                        }
                      }),
                    ),
                    PopupMenuButton<String>(
                      padding: EdgeInsets.zero,
                      constraints:
                          const BoxConstraints(minWidth: 40, minHeight: 40),
                      icon: const Icon(Icons.more_vert,
                          color: XcomixTheme.dimText),
                      color: XcomixTheme.background2,
                      onSelected: (v) => _seriesAction(v, s, detail),
                      itemBuilder: (_) => [
                        const PopupMenuItem(
                            value: 'open', child: Text('Series info')),
                        const PopupMenuItem(
                            value: 'continue', child: Text('Continue reading')),
                        if (s.active.isNotEmpty) ...[
                          const PopupMenuItem(
                              value: 'next', child: Text('Download next')),
                          const PopupMenuItem(
                              value: 'pause-series',
                              child: Text('Pause series')),
                          const PopupMenuItem(
                              value: 'resume-series',
                              child: Text('Resume series')),
                          const PopupMenuItem(
                              value: 'cancel-series',
                              child: Text('Cancel downloads')),
                        ],
                        const PopupMenuItem(
                            value: 'auto',
                            child: Text('Auto-download new chapters')),
                        const PopupMenuItem(
                            value: 'delete', child: Text('Delete series')),
                      ],
                    ),
                  ],
                ),
              ],
            ),
            if (expanded) ...[
              const SizedBox(height: 12),
              const Divider(color: XcomixTheme.glassBorder, height: 1),
              const SizedBox(height: 4),
              for (final a in s.active) _activeRow(a, accent),
              for (final c in s.chapters)
                _chapterRow(c, s.chapters, store, detail, accent),
            ],
          ],
        ),
      ),
    );
  }

  Widget _badge(String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: color.withOpacity(0.14),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withOpacity(0.45)),
      ),
      child: Text(label,
          style: TextStyle(
              color: color, fontSize: 11, fontWeight: FontWeight.w700)),
    );
  }

  String _statusLine(ActiveDownload a) {
    final label = a.chapterNumber.isNotEmpty
        ? 'Chapter ${a.chapterNumber}'
        : a.chapterTitle;
    final pct = (a.progress * 100).round();
    final pages =
        a.totalPages > 0 ? ' · ${a.downloadedPages}/${a.totalPages} pages' : '';
    switch (a.state) {
      case DownloadState.downloading:
        final speed = a.speedBytesPerSec > 0
            ? ' · ${_formatBytes(a.speedBytesPerSec.round())}/s'
            : '';
        final eta = a.etaSeconds != null && a.etaSeconds! > 0
            ? ' · ${_formatEta(a.etaSeconds!)} left'
            : '';
        return 'Downloading $label · $pct%$pages$speed$eta';
      case DownloadState.queued:
        return 'Queued · $label';
      case DownloadState.paused:
        return 'Paused · $label · $pct%$pages';
      case DownloadState.failed:
        return 'Failed · $label — tap retry';
    }
  }

  String _formatEta(int seconds) {
    if (seconds < 60) return '${seconds}s';
    if (seconds < 3600) return '${(seconds / 60).ceil()} min';
    return '${(seconds / 3600).toStringAsFixed(1)} h';
  }

  Future<void> _seriesAction(
      String action, DownloadedSeriesSummary s, MangaDetail? detail) async {
    final dm = DownloadManager.instance;
    switch (action) {
      case 'open':
        _openSeries(s);
        break;
      case 'continue':
        _continueSeries(s, detail);
        break;
      case 'next':
        dm.downloadSeriesNext(s.mangaId);
        break;
      case 'pause-series':
        await dm.pauseSeriesDownloads(s.mangaId);
        break;
      case 'resume-series':
        await dm.resumeSeriesDownloads(s.mangaId);
        break;
      case 'cancel-series':
        await dm.cancelSeriesDownloads(s.mangaId);
        break;
      case 'auto':
        final current = await DownloadSettings.autoForSeries(s.mangaId);
        await DownloadSettings.setAutoForSeries(s.mangaId, !current);
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(!current
                ? 'New chapters of ${s.title} will download automatically.'
                : 'Auto-download off for ${s.title}.'),
          ),
        );
        break;
      case 'delete':
        final ok = await _confirm(
          'Delete ${s.title}?',
          'All ${_count(s.downloadedCount, 'downloaded chapter')} of this '
              'series will be removed from this device.',
          confirmLabel: 'Delete',
        );
        if (ok) await dm.deleteSeries(s.mangaId);
        break;
    }
  }

  /// Tap a downloaded series -> series info page, fully offline from
  /// persisted info (legacy downloads synthesize from chapters).
  void _openSeries(DownloadedSeriesSummary s) {
    final dm = DownloadManager.instance;
    final detail = dm.offlineDetailFor(s.mangaId);
    final manga = detail?.manga ??
        Manga(
          id: s.mangaId,
          slug: s.slug,
          title: s.title,
          coverUrl: s.coverUrl,
          status: '',
          type: '',
          isAdult: s.isAdult,
          source: '',
          sourceUrl: '',
        );
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => DetailScreen(
          manga: manga,
          initialDetail: detail,
        ),
      ),
    );
  }

  /// Offline continue: next unread downloaded chapter (or the first
  /// downloaded when all are read).
  void _continueSeries(DownloadedSeriesSummary s, MangaDetail? detail) {
    if (s.chapters.isEmpty) {
      _openSeries(s);
      return;
    }
    final store = context.read<AppStore>();
    final chapters = detail?.chapters ??
        s.chapters
            .map((c) => Chapter(
                id: c.chapterId,
                mangaId: c.mangaId,
                number: c.chapterNumber,
                title: c.chapterTitle))
            .toList();
    final manga = detail?.manga ??
        Manga(
          id: s.mangaId,
          slug: s.slug,
          title: s.title,
          coverUrl: s.coverUrl,
          status: '',
          type: '',
          isAdult: s.isAdult,
          source: '',
          sourceUrl: '',
        );
    final readIds = store.readChapterIdsFor(manga, chapters);
    final next = s.chapters.firstWhere(
      (c) => !readIds.contains(c.chapterId),
      orElse: () => s.chapters.first,
    );
    _openOffline(next, s.chapters, detail);
  }

  Widget _activeRow(ActiveDownload a, Color accent) {
    final dm = DownloadManager.instance;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                switch (a.state) {
                  DownloadState.downloading => Icons.downloading_outlined,
                  DownloadState.queued => Icons.schedule,
                  DownloadState.paused => Icons.pause_circle_outline,
                  DownloadState.failed => Icons.error_outline,
                },
                size: 18,
                color: a.state == DownloadState.failed
                    ? const Color(0xFFE3B341)
                    : accent,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      a.chapterTitle.isNotEmpty
                          ? a.chapterTitle
                          : 'Chapter ${a.chapterNumber}',
                      style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 14,
                          color: XcomixTheme.text),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    Text(_statusLine(a),
                        style: TextStyle(fontSize: 12, color: accent)),
                  ],
                ),
              ),
              if (a.state == DownloadState.queued)
                IconButton(
                  tooltip: 'Download next',
                  padding: EdgeInsets.zero,
                  constraints:
                      const BoxConstraints(minWidth: 40, minHeight: 40),
                  icon: const Icon(Icons.vertical_align_top,
                      size: 20, color: XcomixTheme.dimText),
                  onPressed: () => dm.downloadNext(a.chapterId),
                ),
              if (a.state == DownloadState.downloading)
                IconButton(
                  tooltip: 'Pause',
                  padding: EdgeInsets.zero,
                  constraints:
                      const BoxConstraints(minWidth: 40, minHeight: 40),
                  icon: const Icon(Icons.pause,
                      size: 20, color: XcomixTheme.text),
                  onPressed: () => dm.pauseChapter(a.chapterId),
                )
              else
                IconButton(
                  tooltip: a.state == DownloadState.failed ? 'Retry' : 'Resume',
                  padding: EdgeInsets.zero,
                  constraints:
                      const BoxConstraints(minWidth: 40, minHeight: 40),
                  icon: Icon(Icons.play_arrow, size: 20, color: accent),
                  onPressed: () => dm.resumeChapter(a.chapterId),
                ),
              IconButton(
                tooltip: 'Cancel download',
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
                icon: const Icon(Icons.close,
                    size: 20, color: XcomixTheme.dimText),
                onPressed: () => dm.cancelChapter(a.chapterId),
              ),
            ],
          ),
          const SizedBox(height: 6),
          _progressBar(a.progress, accent),
          if (a.error != null) ...[
            const SizedBox(height: 6),
            Text(a.error!,
                style:
                    const TextStyle(fontSize: 11, color: XcomixTheme.dimText),
                maxLines: 2,
                overflow: TextOverflow.ellipsis),
          ],
        ],
      ),
    );
  }

  Widget _chapterRow(
    DownloadedChapter c,
    List<DownloadedChapter> seriesChapters,
    AppStore store,
    MangaDetail? detail,
    Color accent,
  ) {
    final dm = DownloadManager.instance;
    final isRead = detail != null &&
        store
            .readChapterIdsFor(detail.manga, detail.chapters)
            .contains(c.chapterId);
    return InkWell(
      onTap: () => _openOffline(c, seriesChapters, detail),
      borderRadius: BorderRadius.circular(12),
      child: Opacity(
        opacity: isRead ? 0.55 : 1.0,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
          child: Row(
            children: [
              Icon(Icons.download_done, size: 18, color: accent),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      c.chapterTitle.isNotEmpty
                          ? c.chapterTitle
                          : 'Chapter ${c.chapterNumber}',
                      style: TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 14,
                          color:
                              isRead ? XcomixTheme.dimText : XcomixTheme.text),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${_formatDate(c.downloadedAt)} · '
                      '${_formatBytes(c.bytes)} · ${_count(c.pageCount, 'page')}'
                      '${isRead ? ' · Read' : ''}',
                      style: const TextStyle(
                          fontSize: 12, color: XcomixTheme.dimText),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Delete chapter',
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
                icon: const Icon(Icons.delete_outline,
                    size: 20, color: XcomixTheme.dimText),
                onPressed: () => _confirmDeleteChapter(dm, c),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _confirmDeleteChapter(
      DownloadManager dm, DownloadedChapter c) async {
    final ok = await _confirm(
      'Delete this chapter?',
      c.chapterTitle.isNotEmpty
          ? c.chapterTitle
          : 'Chapter ${c.chapterNumber} will be removed from this device.',
      confirmLabel: 'Delete',
    );
    if (ok) await dm.deleteChapter(c.chapterId);
  }

  void _openOffline(DownloadedChapter c, List<DownloadedChapter> seriesChapters,
      MangaDetail? detail) {
    final manga = detail?.manga ??
        Manga(
          id: c.mangaId,
          slug: c.mangaSlug,
          title: c.mangaTitle,
          coverUrl: c.coverUrl,
          status: '',
          type: '',
          isAdult: c.isAdult,
          source: c.mangaSource,
          sourceUrl: c.mangaSourceUrl,
        );
    // Full chapter list when persisted info exists (prev/next across
    // the series, downloaded ones readable offline); otherwise just
    // the downloaded chapters.
    final allChapters = detail?.chapters ??
        seriesChapters
            .map((e) => Chapter(
                  id: e.chapterId,
                  mangaId: e.mangaId,
                  number: e.chapterNumber,
                  title: e.chapterTitle,
                ))
            .toList();
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ReaderScreen(
          manga: manga,
          chapter: Chapter(
            id: c.chapterId,
            mangaId: c.mangaId,
            number: c.chapterNumber,
            title: c.chapterTitle,
          ),
          allChapters: allChapters,
        ),
      ),
    );
  }
}
