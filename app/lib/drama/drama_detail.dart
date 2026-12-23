// Microdrama (Short Drama) Series Detail screen with full metadata, tags,
// synopsis, watch/resume CTA, bookmark/like controls, and paged episode grid.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../fx.dart';
import '../theme.dart';
import 'drama_api.dart';
import 'drama_library.dart';
import 'drama_models.dart';
import 'drama_player.dart';
import 'drama_screens.dart' show DramaTagScreen;
import 'drama_widgets.dart';

class DramaDetailScreen extends StatefulWidget {
  final DramaItem item;
  const DramaDetailScreen({super.key, required this.item});

  @override
  State<DramaDetailScreen> createState() => _DramaDetailScreenState();
}

class _DramaDetailScreenState extends State<DramaDetailScreen> {
  late DramaItem _item;
  List<DramaEpisode> _episodes = const [];
  List<DramaItem> _related = const [];
  bool _loading = true;
  bool _loadFailed = false;
  bool _expanded = false;
  int _epRange = 0;

  DramaLibrary get _lib => DramaLibrary.instance;

  @override
  void initState() {
    super.initState();
    _item = widget.item;
    unawaited(_lib.ensureLoaded());
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadFailed = false;
    });
    final resolved = await DramaApi.instance.resolvePlayable(_item);
    if (!mounted) return;
    setState(() {
      _item = resolved.item;
      _episodes = resolved.episodes;
      _loading = false;
      _loadFailed =
          resolved.episodes.isEmpty && resolved.item.webWatchUrl.isEmpty;
    });
    unawaited(_loadRelated());
  }

  Future<void> _loadRelated() async {
    final tag = _item.tags.isNotEmpty ? _item.tags.first : '';
    final List<DramaItem> pool;
    if (tag.isNotEmpty) {
      final res = await DramaApi.instance
          .fetchSeries(page: 1, limit: 18, sort: 'hot', tag: tag);
      pool = res.items;
    } else {
      pool = await DramaApi.instance.fetchTrending();
    }
    if (!mounted) return;
    final selfKey = _item.slug.isNotEmpty ? _item.slug : _item.id;
    setState(() {
      _related = dedupeDramaItems(pool)
          .where((e) => (e.slug.isNotEmpty ? e.slug : e.id) != selfKey)
          .take(12)
          .toList(growable: false);
    });
  }

  void _openRelated(DramaItem item) {
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => DramaDetailScreen(item: item)),
    );
  }

  Future<void> _showStatusSheet(bool bookmarked) async {
    final current =
        _lib.statusOf(_item.slug.isNotEmpty ? _item.slug : _item.id);
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: XcomixTheme.background2,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 10),
            Container(
              width: 38,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.white24,
                borderRadius: BorderRadius.circular(99),
              ),
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(18, 14, 18, 6),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text('Watchlist Status', style: XcomixTheme.titleMedium),
              ),
            ),
            for (final status in kDramaWatchStatuses)
              ListTile(
                leading: Icon(
                  bookmarked && current == status
                      ? Icons.check_circle_rounded
                      : Icons.circle_outlined,
                  color: bookmarked && current == status
                      ? XcomixTheme.crimson
                      : XcomixTheme.dimText,
                ),
                title: Text(dramaStatusLabel(status)),
                onTap: () {
                  Navigator.pop(ctx);
                  unawaited(_lib.setStatus(_item, status));
                },
              ),
            if (bookmarked)
              ListTile(
                leading: const Icon(Icons.bookmark_remove_outlined,
                    color: Color(0xFFE93A5E)),
                title: const Text('Remove from Saved',
                    style: TextStyle(color: Color(0xFFE93A5E))),
                onTap: () {
                  Navigator.pop(ctx);
                  unawaited(_lib.removeBookmark(
                      _item.slug.isNotEmpty ? _item.slug : _item.id));
                },
              ),
            const SizedBox(height: 10),
          ],
        ),
      ),
    );
  }

  void _openEpisode(int ep) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => DramaReelPlayerScreen(
          item: _item,
          initialEpisodes: _episodes,
          initialEpisode: ep,
        ),
      ),
    );
  }

  void _openWebPlayer() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => DramaWebFallbackScreen(item: _item),
      ),
    );
  }

  void _share() {
    // No source/platform URL is ever shared — title + Omvera only.
    final tags = _item.tags.take(3).join(' · ');
    final text = tags.isEmpty
        ? '${_item.title}\nWatch on Omvera'
        : '${_item.title} ($tags)\nWatch on Omvera';
    unawaited(Clipboard.setData(ClipboardData(text: text)));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Share text copied'),
        duration: Duration(seconds: 2),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final key = _item.slug.isNotEmpty ? _item.slug : _item.id;
    const rangeSize = 30;
    final totalRanges = (_episodes.length / rangeSize).ceil().clamp(1, 99);
    final safeRange = _epRange.clamp(0, totalRanges - 1);
    final start = safeRange * rangeSize;
    final end = (start + rangeSize).clamp(0, _episodes.length);
    final visibleEps = _episodes.isNotEmpty
        ? _episodes.sublist(start, end)
        : const <DramaEpisode>[];

    return Scaffold(
      backgroundColor: XcomixTheme.background,
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        actions: [
          PressScale(
            child: IconButton(
              tooltip: 'Share',
              icon: const Icon(Icons.share_outlined),
              onPressed: _share,
            ),
          ),
        ],
      ),
      body: AuroraBackground(
        child: ListenableBuilder(
          listenable: _lib,
          builder: (_, __) {
            final bookmarked = _lib.isBookmarked(key);
            final liked = _lib.isLiked(key);
            final hist = _lib.historyFor(key);
            final resumeEp = hist?.episode ?? 1;
            return CustomScrollView(
              slivers: [
                SliverToBoxAdapter(
                  child: FadeSlideIn(
                    index: 0,
                    child: SizedBox(
                      height: 310,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          DramaPosterImage(item: _item, cacheWidth: 720),
                          Container(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [
                                  Colors.black.withOpacity(0.5),
                                  XcomixTheme.background.withOpacity(0.75),
                                  XcomixTheme.background,
                                ],
                              ),
                            ),
                          ),
                          Positioned(
                            left: 16,
                            right: 16,
                            bottom: 10,
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(14),
                                  child: SizedBox(
                                    width: 106,
                                    height: 152,
                                    child: DramaPosterImage(item: _item),
                                  ),
                                ),
                                const SizedBox(width: 14),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        _item.title,
                                        maxLines: 3,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          color: XcomixTheme.text,
                                          fontSize: 19,
                                          fontWeight: FontWeight.w800,
                                          height: 1.2,
                                        ),
                                      ),
                                      const SizedBox(height: 8),
                                      Wrap(
                                        spacing: 8,
                                        runSpacing: 6,
                                        children: [
                                          if (_episodes.isNotEmpty ||
                                              _item
                                                  .cleanEpisodeBadge.isNotEmpty)
                                            _statChip(
                                              Icons.video_library_outlined,
                                              _episodes.isNotEmpty
                                                  ? '${_episodes.length} Eps'
                                                  : _item.cleanEpisodeBadge,
                                            ),
                                          if (_item.playsLabel.isNotEmpty)
                                            _statChip(
                                              Icons.play_arrow_rounded,
                                              _item.playsLabel,
                                            ),
                                          if (_item.likeCount > 0)
                                            _statChip(
                                              Icons.favorite_border_rounded,
                                              '${_item.likeCount}',
                                            ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 36),
                  sliver: SliverList(
                    delegate: SliverChildListDelegate([
                      FadeSlideIn(
                        index: 1,
                        child: Row(
                          children: [
                            Expanded(
                              child: PressScale(
                                child: FilledButton.icon(
                                  onPressed: _episodes.isNotEmpty
                                      ? () => _openEpisode(resumeEp)
                                      : (_item.webWatchUrl.isNotEmpty &&
                                              !_loading
                                          ? _openWebPlayer
                                          : null),
                                  style: FilledButton.styleFrom(
                                    backgroundColor: XcomixTheme.crimson,
                                    foregroundColor: Colors.white,
                                    padding: const EdgeInsets.symmetric(
                                        vertical: 13),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(14),
                                    ),
                                  ),
                                  icon: const Icon(Icons.play_arrow_rounded,
                                      size: 22),
                                  label: Text(
                                    _episodes.isNotEmpty
                                        ? (hist != null
                                            ? (hist.positionSec > 5
                                                ? 'Continue EP $resumeEp · ${dramaFmtDuration(hist.positionSec)}'
                                                : 'Continue EP $resumeEp')
                                            : 'Watch EP 1')
                                        : (_item.webWatchUrl.isNotEmpty &&
                                                !_loading
                                            ? 'Watch Now'
                                            : (_loading
                                                ? 'Loading…'
                                                : 'Unavailable')),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                        fontWeight: FontWeight.w800),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            PressScale(
                              child: IconButton.outlined(
                                tooltip: bookmarked
                                    ? dramaStatusLabel(_lib.statusOf(key))
                                    : 'Save',
                                onPressed: () =>
                                    unawaited(_showStatusSheet(bookmarked)),
                                style: IconButton.styleFrom(
                                  minimumSize: const Size(48, 48),
                                  side: BorderSide(
                                    color: bookmarked
                                        ? XcomixTheme.crimson
                                        : XcomixTheme.glassBorder,
                                  ),
                                  backgroundColor: bookmarked
                                      ? XcomixTheme.crimson.withOpacity(0.18)
                                      : Colors.white.withOpacity(0.04),
                                ),
                                icon: AnimatedSwitcher(
                                  duration: const Duration(milliseconds: 220),
                                  transitionBuilder: (child, animation) =>
                                      ScaleTransition(
                                          scale: animation, child: child),
                                  child: Icon(
                                    bookmarked
                                        ? Icons.bookmark_rounded
                                        : Icons.bookmark_border_rounded,
                                    key: ValueKey(bookmarked),
                                    color: bookmarked
                                        ? XcomixTheme.crimson
                                        : XcomixTheme.text,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            PressScale(
                              child: IconButton.outlined(
                                tooltip: liked ? 'Liked' : 'Like',
                                onPressed: () =>
                                    unawaited(_lib.toggleLike(_item)),
                                style: IconButton.styleFrom(
                                  minimumSize: const Size(48, 48),
                                  side: BorderSide(
                                    color: liked
                                        ? const Color(0xFFE93A5E)
                                        : XcomixTheme.glassBorder,
                                  ),
                                  backgroundColor: liked
                                      ? const Color(0xFFE93A5E)
                                          .withOpacity(0.16)
                                      : Colors.white.withOpacity(0.04),
                                ),
                                icon: AnimatedSwitcher(
                                  duration: const Duration(milliseconds: 220),
                                  transitionBuilder: (child, animation) =>
                                      ScaleTransition(
                                          scale: animation, child: child),
                                  child: Icon(
                                    liked
                                        ? Icons.favorite_rounded
                                        : Icons.favorite_border_rounded,
                                    key: ValueKey(liked),
                                    color: liked
                                        ? const Color(0xFFE93A5E)
                                        : XcomixTheme.text,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (hist != null && _episodes.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        FadeSlideIn(
                          index: 1,
                          child: Row(
                            children: [
                              PressScale(
                                child: OutlinedButton.icon(
                                  onPressed: () =>
                                      _openEpisode(_episodes.first.ep),
                                  icon: const Icon(Icons.replay_rounded,
                                      size: 16),
                                  label: const Text('Start Over'),
                                ),
                              ),
                              const SizedBox(width: 8),
                              if (bookmarked)
                                NeonPill(
                                  icon: Icons.bookmark_rounded,
                                  label: dramaStatusLabel(_lib.statusOf(key)),
                                  selected: true,
                                  onTap: () =>
                                      unawaited(_showStatusSheet(bookmarked)),
                                ),
                            ],
                          ),
                        ),
                      ] else if (bookmarked) ...[
                        const SizedBox(height: 10),
                        FadeSlideIn(
                          index: 1,
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: NeonPill(
                              icon: Icons.bookmark_rounded,
                              label: dramaStatusLabel(_lib.statusOf(key)),
                              selected: true,
                              onTap: () =>
                                  unawaited(_showStatusSheet(bookmarked)),
                            ),
                          ),
                        ),
                      ],
                      if (_item.tags.isNotEmpty) ...[
                        const SizedBox(height: 14),
                        FadeSlideIn(
                          index: 2,
                          child: Wrap(
                            spacing: 7,
                            runSpacing: 7,
                            children: [
                              for (final t in _item.tags)
                                NeonPill(
                                  label: t,
                                  onTap: () => Navigator.of(context).push(
                                    MaterialPageRoute(
                                      builder: (_) => DramaTagScreen(tag: t),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                      if (_item.synopsis.isNotEmpty) ...[
                        const SizedBox(height: 16),
                        const FadeSlideIn(
                          index: 2,
                          child:
                              Text('Synopsis', style: XcomixTheme.titleMedium),
                        ),
                        const SizedBox(height: 6),
                        FadeSlideIn(
                          index: 2,
                          child: GestureDetector(
                            onTap: () => setState(() => _expanded = !_expanded),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                AnimatedSize(
                                  duration: const Duration(milliseconds: 260),
                                  curve: Curves.easeOutCubic,
                                  alignment: Alignment.topLeft,
                                  child: Text(
                                    _item.synopsis,
                                    maxLines: _expanded ? 20 : 4,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Color(0xFFC9CEDE),
                                      fontSize: 13.5,
                                      height: 1.5,
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 4),
                                AnimatedSwitcher(
                                  duration: const Duration(milliseconds: 180),
                                  child: Text(
                                    _expanded ? 'Read less' : 'Read more',
                                    key: ValueKey(_expanded),
                                    style: const TextStyle(
                                      color: XcomixTheme.crimson,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                      if (_item.starring.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        FadeSlideIn(
                          index: 2,
                          child: Text(
                            'Cast: ${_item.starring}',
                            style: const TextStyle(
                                color: XcomixTheme.dimText, fontSize: 12),
                          ),
                        ),
                      ],
                      const SizedBox(height: 20),
                      FadeSlideIn(
                        index: 3,
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                _loading
                                    ? 'Loading Episodes…'
                                    : 'Episodes (${_episodes.length})',
                                style: XcomixTheme.titleMedium,
                              ),
                            ),
                            if (!_loading && _episodes.isNotEmpty)
                              Text(
                                '${_lib.watchedEpisodeCount(key)} watched',
                                style: const TextStyle(
                                  color: XcomixTheme.dimText,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                          ],
                        ),
                      ),
                      if (!_loading && _episodes.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        FadeSlideIn(
                          index: 3,
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(99),
                            child: TweenAnimationBuilder<double>(
                              tween: Tween(
                                begin: 0,
                                end: (_lib.watchedEpisodeCount(key) /
                                        _episodes.length)
                                    .clamp(0.0, 1.0),
                              ),
                              duration: const Duration(milliseconds: 500),
                              curve: Curves.easeOutCubic,
                              builder: (_, value, __) =>
                                  LinearProgressIndicator(
                                value: value,
                                minHeight: 4,
                                backgroundColor: Colors.white12,
                                color: XcomixTheme.crimson,
                              ),
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(height: 10),
                      DramaStateSwitcher(
                        alignment: Alignment.topCenter,
                        child: _loading
                            ? GridView.builder(
                                key: const ValueKey('eps-loading'),
                                shrinkWrap: true,
                                physics: const NeverScrollableScrollPhysics(),
                                gridDelegate:
                                    const SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: 5,
                                  mainAxisSpacing: 8,
                                  crossAxisSpacing: 8,
                                  childAspectRatio: 1.4,
                                ),
                                itemCount: 15,
                                itemBuilder: (_, __) =>
                                    const ShimmerBox(radius: 10),
                              )
                            : _episodes.isEmpty
                                ? Padding(
                                    key: const ValueKey('eps-empty'),
                                    padding: const EdgeInsets.symmetric(
                                        vertical: 20),
                                    child: _item.webWatchUrl.isNotEmpty
                                        ? Container(
                                            padding: const EdgeInsets.all(14),
                                            decoration: BoxDecoration(
                                              color: Colors.white
                                                  .withOpacity(0.05),
                                              borderRadius:
                                                  BorderRadius.circular(14),
                                              border: Border.all(
                                                  color:
                                                      XcomixTheme.glassBorder),
                                            ),
                                            child: Row(
                                              children: [
                                                const Icon(
                                                    Icons.play_circle_outline,
                                                    color: XcomixTheme.violet),
                                                const SizedBox(width: 10),
                                                const Expanded(
                                                  child: Text(
                                                    'All episodes are ready to stream in the player.',
                                                    style: TextStyle(
                                                      color: XcomixTheme.text,
                                                      fontSize: 12.5,
                                                    ),
                                                  ),
                                                ),
                                                PressScale(
                                                  child: TextButton(
                                                    onPressed: _openWebPlayer,
                                                    child: const Text(
                                                      'Open',
                                                      style: TextStyle(
                                                          color:
                                                              XcomixTheme.violet,
                                                          fontWeight:
                                                              FontWeight.w800),
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          )
                                        : DramaEmptyState(
                                            icon: _loadFailed
                                                ? Icons.wifi_off_rounded
                                                : Icons.video_library_outlined,
                                            title: 'No episodes available',
                                            message:
                                                'Episodes could not be loaded right now.',
                                            actionLabel: 'Retry',
                                            onAction: () => unawaited(_load()),
                                          ),
                                  )
                                : Column(
                                    key: ValueKey('eps-$safeRange'),
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      if (totalRanges > 1) ...[
                                        SingleChildScrollView(
                                          scrollDirection: Axis.horizontal,
                                          child: Row(
                                            children: [
                                              for (var r = 0;
                                                  r < totalRanges;
                                                  r++)
                                                Padding(
                                                  padding:
                                                      const EdgeInsets.only(
                                                          right: 8),
                                                  child: NeonPill(
                                                    label:
                                                        '${r * rangeSize + 1}–${((r + 1) * rangeSize).clamp(1, _episodes.length)}',
                                                    selected: r == safeRange,
                                                    onTap: () => setState(
                                                        () => _epRange = r),
                                                  ),
                                                ),
                                            ],
                                          ),
                                        ),
                                        const SizedBox(height: 10),
                                      ],
                                      GridView.builder(
                                        shrinkWrap: true,
                                        physics:
                                            const NeverScrollableScrollPhysics(),
                                        gridDelegate:
                                            const SliverGridDelegateWithFixedCrossAxisCount(
                                          crossAxisCount: 5,
                                          mainAxisSpacing: 8,
                                          crossAxisSpacing: 8,
                                          childAspectRatio: 1.4,
                                        ),
                                        itemCount: visibleEps.length,
                                        itemBuilder: (_, i) {
                                          final ep = visibleEps[i];
                                          final isCurrent =
                                              hist?.episode == ep.ep;
                                          final watched =
                                              _lib.isEpisodeWatched(key, ep.ep);
                                          final cell = PressScale(
                                            child: InkWell(
                                              onTap: () => _openEpisode(ep.ep),
                                              borderRadius:
                                                  BorderRadius.circular(10),
                                              child: AnimatedContainer(
                                                duration: const Duration(
                                                    milliseconds: 220),
                                                curve: Curves.easeOut,
                                                alignment: Alignment.center,
                                                decoration: BoxDecoration(
                                                  color: isCurrent
                                                      ? XcomixTheme.crimson
                                                          .withOpacity(0.85)
                                                      : watched
                                                          ? Colors.white
                                                              .withOpacity(0.08)
                                                          : Colors.white
                                                              .withOpacity(
                                                                  0.04),
                                                  borderRadius:
                                                      BorderRadius.circular(10),
                                                  border: Border.all(
                                                    color: isCurrent
                                                        ? XcomixTheme.crimson
                                                        : watched
                                                            ? XcomixTheme
                                                                .crimson
                                                                .withOpacity(
                                                                    0.4)
                                                            : XcomixTheme
                                                                .glassBorder,
                                                  ),
                                                ),
                                                child: Stack(
                                                  fit: StackFit.expand,
                                                  children: [
                                                    Center(
                                                      child: Text(
                                                        '${ep.ep}',
                                                        style: TextStyle(
                                                          color: isCurrent
                                                              ? Colors.white
                                                              : watched
                                                                  ? Colors
                                                                      .white70
                                                                  : XcomixTheme
                                                                      .text,
                                                          fontWeight:
                                                              FontWeight.w800,
                                                          fontSize: 13,
                                                        ),
                                                      ),
                                                    ),
                                                    if (watched && !isCurrent)
                                                      const Positioned(
                                                        top: 3,
                                                        right: 3,
                                                        child: Icon(
                                                          Icons
                                                              .check_circle_rounded,
                                                          size: 11,
                                                          color: XcomixTheme
                                                              .crimson,
                                                        ),
                                                      ),
                                                    if (_lib.episodeProgress(
                                                                key, ep.ep) >
                                                            0 &&
                                                        _lib.episodeProgress(
                                                                key, ep.ep) <
                                                            1)
                                                      Positioned(
                                                        left: 6,
                                                        right: 6,
                                                        bottom: 4,
                                                        child: ClipRRect(
                                                          borderRadius:
                                                              BorderRadius
                                                                  .circular(99),
                                                          child:
                                                              LinearProgressIndicator(
                                                            value: _lib
                                                                .episodeProgress(
                                                                    key, ep.ep),
                                                            minHeight: 2.5,
                                                            backgroundColor:
                                                                Colors.white24,
                                                            color: XcomixTheme
                                                                .crimson,
                                                          ),
                                                        ),
                                                      ),
                                                  ],
                                                ),
                                              ),
                                            ),
                                          );
                                          // Capped stagger by row, keyed
                                          // by episode so a range switch
                                          // replays it.
                                          return i < 20
                                              ? FadeSlideIn(
                                                  key: ValueKey('ep-${ep.ep}'),
                                                  index: i ~/ 5,
                                                  child: cell,
                                                )
                                              : cell;
                                        },
                                      ),
                                    ],
                                  ),
                      ),
                      if (_related.isNotEmpty) ...[
                        const SizedBox(height: 24),
                        const FadeSlideIn(
                          index: 4,
                          child: Text('More Like This',
                              style: XcomixTheme.titleMedium),
                        ),
                        const SizedBox(height: 10),
                        FadeSlideIn(
                          index: 4,
                          child: SizedBox(
                            height: 196,
                            child: ListView.separated(
                              scrollDirection: Axis.horizontal,
                              cacheExtent: 400,
                              itemCount: _related.length,
                              separatorBuilder: (_, __) =>
                                  const SizedBox(width: 10),
                              itemBuilder: (_, i) {
                                final rel = _related[i];
                                final card = SizedBox(
                                  width: 104,
                                  child: PressScale(
                                    child: InkWell(
                                      borderRadius: BorderRadius.circular(12),
                                      onTap: () => _openRelated(rel),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          AspectRatio(
                                            aspectRatio: 2 / 3,
                                            child: ClipRRect(
                                              borderRadius:
                                                  BorderRadius.circular(12),
                                              child:
                                                  DramaPosterImage(item: rel),
                                            ),
                                          ),
                                          const SizedBox(height: 6),
                                          Text(
                                            rel.title,
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              color: XcomixTheme.text,
                                              fontSize: 11.5,
                                              fontWeight: FontWeight.w700,
                                              height: 1.2,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                );
                                return i < 6
                                    ? FadeSlideIn(index: i, child: card)
                                    : card;
                              },
                            ),
                          ),
                        ),
                      ],
                    ]),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _statChip(IconData icon, String label) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.10),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12.5, color: XcomixTheme.violet),
          const SizedBox(width: 4),
          Text(
            label,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 11,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}
