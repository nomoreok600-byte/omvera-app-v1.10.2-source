// Novel Downloads tab (v1.9.0): offline text chapters grouped by
// novel, storage total, delete, tap to read offline.
import 'package:flutter/material.dart';

import '../fx.dart';
import '../models.dart';
import '../theme.dart';
import '../widgets.dart';
import 'novel_downloads.dart';
import 'novel_reader.dart';

class NovelDownloadsScreen extends StatefulWidget {
  final VoidCallback? onBrowse;
  const NovelDownloadsScreen({super.key, this.onBrowse});

  @override
  State<NovelDownloadsScreen> createState() => _NovelDownloadsScreenState();
}

class _NovelDownloadsScreenState extends State<NovelDownloadsScreen> {
  final _dm = NovelDownloads.instance;

  @override
  void initState() {
    super.initState();
    _dm.init();
    _dm.addListener(_refresh);
  }

  @override
  void dispose() {
    _dm.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  String _size(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  void _openChapter(NovelDownloadSeries series, NovelDownloadedChapter c) {
    final chapters = [
      for (final x in series.chapters)
        Chapter(
            id: x.chapterId,
            mangaId: series.manga.id,
            number: x.number,
            title: x.title),
    ];
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => NovelReaderScreen(
        manga: series.manga,
        chapter: chapters.firstWhere((x) => x.id == c.chapterId),
        allChapters: chapters,
      ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final series = _dm.seriesSummaries();
    if (!_dm.ready) {
      return const Center(
          child: CircularProgressIndicator(color: XcomixTheme.violet));
    }
    if (series.isEmpty) {
      return EmptyState(
        icon: Icons.download_outlined,
        message: 'No downloaded novel chapters yet',
        detail:
            'Download chapters from a novel page and read them offline, anywhere.',
        actionLabel: 'Browse novels',
        onRetry: widget.onBrowse,
      );
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, kFloatingNavClearance),
      children: [
        GlassPanel(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              const Icon(Icons.storage_outlined,
                  color: XcomixTheme.violet, size: 22),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  '${_dm.chapterCount} chapters · ${_size(_dm.totalBytes)}',
                  style: const TextStyle(
                      color: XcomixTheme.text,
                      fontSize: 15,
                      fontWeight: FontWeight.w700),
                ),
              ),
              if (_dm.activeCount > 0)
                Text('Downloading ${_dm.activeCount}…',
                    style: const TextStyle(
                        color: XcomixTheme.violet, fontSize: 13)),
            ],
          ),
        ),
        if (_dm.queueProgress != null) ...[
          const SizedBox(height: 12),
          LinearProgressIndicator(
            value: _dm.queueProgress,
            color: XcomixTheme.violet,
            backgroundColor: Colors.white.withOpacity(0.08),
          ),
        ],
        const SizedBox(height: 16),
        for (final s in series) ...[
          Row(
            children: [
              Expanded(
                child: Text(s.manga.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        color: XcomixTheme.titleText,
                        fontSize: 16,
                        fontWeight: FontWeight.w800)),
              ),
              Text('${s.chapters.length} · ${_size(s.bytes)}',
                  style: const TextStyle(
                      color: XcomixTheme.dimText, fontSize: 12)),
              IconButton(
                tooltip: 'Delete downloads',
                icon: const Icon(Icons.delete_outline,
                    color: XcomixTheme.dimText, size: 20),
                onPressed: () async {
                  final ok = await showDialog<bool>(
                    context: context,
                    builder: (_) => AlertDialog(
                      title: const Text('Delete downloads?'),
                      content: Text(
                          'Remove ${s.chapters.length} downloaded chapters of ${s.manga.title}?'),
                      actions: [
                        TextButton(
                            onPressed: () => Navigator.pop(context, false),
                            child: const Text('Cancel')),
                        FilledButton(
                            onPressed: () => Navigator.pop(context, true),
                            child: const Text('Delete')),
                      ],
                    ),
                  );
                  if (ok == true) await _dm.deleteSeries(s.manga.id);
                },
              ),
            ],
          ),
          for (final c in s.chapters)
            ListTile(
              dense: true,
              leading: const Icon(Icons.menu_book_outlined,
                  color: XcomixTheme.violet, size: 20),
              title: Text(c.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: XcomixTheme.text)),
              subtitle: Text(_size(c.bytes),
                  style: const TextStyle(
                      color: XcomixTheme.dimText, fontSize: 12)),
              trailing: IconButton(
                icon: const Icon(Icons.close,
                    size: 18, color: XcomixTheme.dimText),
                onPressed: () => _dm.deleteChapter(c.chapterId),
              ),
              onTap: () => _openChapter(s, c),
            ),
          const SizedBox(height: 14),
        ],
      ],
    );
  }
}
