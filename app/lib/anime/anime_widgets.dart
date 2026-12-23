// Shared anime UI pieces (v1.9.2+) — same design language as the
// manga/novel screens: premium dark, cyan Safe accent, glass panels.
import 'package:flutter/material.dart';

import '../fx.dart';
import '../theme.dart';
import 'anime_library.dart';
import 'anime_models.dart';

class AnimeCover extends StatelessWidget {
  final String url;
  final String title;
  final BoxFit fit;
  const AnimeCover(
      {super.key,
      required this.url,
      required this.title,
      this.fit = BoxFit.cover});

  @override
  Widget build(BuildContext context) {
    if (url.isEmpty) return _fallback();
    return Image.network(
      url,
      fit: fit,
      cacheWidth: 480,
      errorBuilder: (_, __, ___) => _fallback(),
      loadingBuilder: (_, child, progress) =>
          progress == null ? child : _fallback(),
    );
  }

  Widget _fallback() {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF14172A), Color(0xFF1A1633)],
        ),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final small = constraints.maxHeight < 90 || constraints.maxWidth < 70;
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.play_circle_outline,
                      size: small ? 18 : 30, color: XcomixTheme.violet),
                  if (!small) ...[
                    const SizedBox(height: 8),
                    Text(title,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                            color: XcomixTheme.text,
                            fontSize: 12,
                            fontWeight: FontWeight.w700)),
                  ],
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class AnimeCard extends StatelessWidget {
  final AnimeTitle anime;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  /// Watch-status badge (v1.9.3 library grid), e.g. 'watching'.
  final String? status;
  final double width;
  const AnimeCard(
      {super.key,
      required this.anime,
      required this.onTap,
      this.onLongPress,
      this.status,
      this.width = 128});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      child: PressScale(
        child: InkWell(
          onTap: onTap,
          onLongPress: onLongPress,
          borderRadius: BorderRadius.circular(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AspectRatio(
                aspectRatio: 0.72,
                child: Container(
                  decoration: BoxDecoration(
                    border: Border.all(color: Colors.white.withOpacity(0.10)),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(13),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        AnimeCover(url: anime.coverUrl, title: anime.title),
                        if (status != null)
                          Positioned(
                            left: 6,
                            bottom: 6,
                            child: AnimeStatusPill(status: status!),
                          ),
                        if (anime.score != null)
                          Positioned(
                            left: 6,
                            top: 6,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 3),
                              decoration: BoxDecoration(
                                color: Colors.black.withOpacity(0.65),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(Icons.star,
                                      size: 11, color: Color(0xFFE3B341)),
                                  const SizedBox(width: 3),
                                  Text((anime.score! / 10).toStringAsFixed(1),
                                      style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 11,
                                          fontWeight: FontWeight.w800)),
                                ],
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 7),
              Text(anime.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      color: XcomixTheme.text,
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      height: 1.2)),
              if (anime.metaLine.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(anime.metaLine,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        color: XcomixTheme.dimText, fontSize: 11)),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class AnimeRail extends StatelessWidget {
  final String title;
  final List<AnimeTitle> items;
  final void Function(AnimeTitle) onTap;
  final VoidCallback? onSeeAll;
  const AnimeRail(
      {super.key,
      required this.title,
      required this.items,
      required this.onTap,
      this.onSeeAll});

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _header(title, onSeeAll),
        SizedBox(
          height: 248,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: items.length,
            separatorBuilder: (_, __) => const SizedBox(width: 12),
            itemBuilder: (_, i) =>
                AnimeCard(anime: items[i], onTap: () => onTap(items[i])),
          ),
        ),
      ],
    );
  }
}

Widget animeSectionHeader(String title, [VoidCallback? onSeeAll]) =>
    _header(title, onSeeAll);

Widget _header(String title, VoidCallback? onSeeAll) {
  return Padding(
    padding: const EdgeInsets.fromLTRB(16, 22, 8, 10),
    child: Row(
      children: [
        Container(
          width: 4,
          height: 20,
          decoration: BoxDecoration(
            color: XcomixTheme.violet,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: XcomixTheme.titleMedium),
        ),
        if (onSeeAll != null)
          TextButton(
            onPressed: onSeeAll,
            child: const Row(mainAxisSize: MainAxisSize.min, children: [
              Text('See all'),
              Icon(Icons.chevron_right_rounded, size: 18),
            ]),
          ),
      ],
    ),
  );
}

class AnimeRailShimmer extends StatelessWidget {
  final String title;
  const AnimeRailShimmer({super.key, required this.title});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _header(title, null),
        SizedBox(
          height: 248,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: 5,
            separatorBuilder: (_, __) => const SizedBox(width: 12),
            itemBuilder: (_, __) => const Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ShimmerBox(width: 128, height: 178, radius: 14),
                SizedBox(height: 8),
                ShimmerBox(width: 110, height: 14, radius: 6),
                SizedBox(height: 6),
                ShimmerBox(width: 70, height: 11, radius: 6),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class AnimeEmpty extends StatelessWidget {
  final String title;
  final String message;
  final VoidCallback? onRetry;
  const AnimeEmpty(
      {super.key, required this.title, required this.message, this.onRetry});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 36, 28, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: XcomixTheme.violet.withOpacity(0.12),
              border: Border.all(color: XcomixTheme.violet.withOpacity(0.4)),
            ),
            child: const Icon(Icons.play_circle_outline,
                size: 30, color: XcomixTheme.violet),
          ),
          const SizedBox(height: 14),
          Text(title,
              textAlign: TextAlign.center,
              style: const TextStyle(
                  color: XcomixTheme.text,
                  fontSize: 16,
                  fontWeight: FontWeight.w800)),
          const SizedBox(height: 6),
          Text(message,
              textAlign: TextAlign.center,
              style: const TextStyle(
                  color: XcomixTheme.dimText, fontSize: 13, height: 1.4)),
          if (onRetry != null) ...[
            const SizedBox(height: 14),
            OutlinedButton.icon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh, size: 16),
              label: const Text('Try again'),
            ),
          ],
        ],
      ),
    );
  }
}

/// Kept as a silent no-op widget for API compatibility.
class AnimeApiStatusBanner extends StatelessWidget {
  final VoidCallback? onConfigured;
  const AnimeApiStatusBanner({super.key, this.onConfigured});

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

/// Micro watch-status pill, same language as the manga library
/// status pill (v1.9.3).
class AnimeStatusPill extends StatelessWidget {
  final String status;
  const AnimeStatusPill({super.key, required this.status});

  @override
  Widget build(BuildContext context) {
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
        watchStatusLabel(status).toUpperCase(),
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
}

IconData watchStatusIcon(String status) {
  switch (normalizeWatchStatus(status)) {
    case 'plan':
      return Icons.schedule_outlined;
    case 'complete':
      return Icons.check_circle_outline;
    case 'dropped':
      return Icons.cancel_outlined;
    case 'watching':
    default:
      return Icons.play_circle_outline;
  }
}

/// Watch-status picker sheet (v1.9.3), mirroring the manga reading
/// status picker. Returns the picked status, 'remove' when the
/// title is bookmarked and the user removes it, or null.
Future<String?> showWatchStatusPicker(
  BuildContext context, {
  required AnimeTitle anime,
  required String currentStatus,
  required bool bookmarked,
}) {
  return showModalBottomSheet<String>(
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
              anime.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: XcomixTheme.titleMedium,
            ),
            const SizedBox(height: 4),
            const Text(
              'Watch status',
              style: TextStyle(fontSize: 12, color: XcomixTheme.dimText),
            ),
            const SizedBox(height: 8),
            for (final s in kWatchStatuses)
              ListTile(
                leading: Icon(
                  watchStatusIcon(s),
                  color: bookmarked && s == currentStatus
                      ? XcomixTheme.violet
                      : XcomixTheme.dimText,
                ),
                title: Text(
                  watchStatusLabel(s),
                  style: const TextStyle(
                      color: XcomixTheme.text, fontWeight: FontWeight.w600),
                ),
                trailing: bookmarked && s == currentStatus
                    ? const Icon(Icons.check, color: XcomixTheme.violet)
                    : null,
                onTap: () => Navigator.pop(ctx, s),
              ),
            if (bookmarked)
              ListTile(
                leading: const Icon(Icons.bookmark_remove_outlined,
                    color: XcomixTheme.crimson),
                title: const Text(
                  'Remove from bookmarks',
                  style: TextStyle(
                      color: XcomixTheme.crimson,
                      fontWeight: FontWeight.w600),
                ),
                onTap: () => Navigator.pop(ctx, 'remove'),
              ),
          ],
        ),
      ),
    ),
  );
}

/// Apply a picker result to the library (v1.9.3). Returns a short
/// confirmation message, or null when nothing changed.
Future<String?> applyWatchStatusPick(
    AnimeTitle anime, String? picked) async {
  if (picked == null) return null;
  final lib = AnimeLibrary.instance;
  if (picked == 'remove') {
    await lib.removeBookmark(anime.id);
    return 'Removed from your bookmarks';
  }
  await lib.setStatus(anime, picked);
  return 'Marked as ${watchStatusLabel(picked)}';
}

// ---- Episode search, sort & pagination helpers ----

const int kEpisodePageSize = 25;
const List<int> kEpisodePageSizes = [25, 50, 100];

typedef IndexedEpisode = ({int originalIndex, AnimeEpisode episode});

List<IndexedEpisode> filterAndOrderEpisodes(
  List<AnimeEpisode> episodes, {
  String query = '',
  String seriesTitle = '',
  String romaji = '',
  bool newestFirst = false,
  bool hideFiller = false,
}) {
  final rawQuery = query.trim().toLowerCase();
  final exactPrefix = rawQuery.startsWith('#') || rawQuery.startsWith('=');
  final normalizedNumQuery = rawQuery
      .replaceFirst(RegExp(r'^(episode|ep|#|=)\s*'), '')
      .trim();

  final out = <IndexedEpisode>[];
  for (var i = 0; i < episodes.length; i++) {
    final ep = episodes[i];
    if (hideFiller && ep.filler) continue;

    if (rawQuery.isNotEmpty) {
      final numVal = ep.number ?? (i + 1);
      final numStr = '$numVal';
      final matchesNumber = exactPrefix
          ? numStr == normalizedNumQuery
          : (normalizedNumQuery.isNotEmpty &&
              numStr.contains(normalizedNumQuery));
      final epLabel = 'episode $numStr';
      final epShort = 'ep $numStr';
      final descriptive = ep
          .descriptiveTitle(seriesTitle: seriesTitle, romaji: romaji)
          .toLowerCase();
      final titleLower = ep.title.toLowerCase();
      final descLower = ep.description.toLowerCase();

      final matchesText = epLabel.contains(rawQuery) ||
          epShort.contains(rawQuery) ||
          titleLower.contains(rawQuery) ||
          descriptive.contains(rawQuery) ||
          descLower.contains(rawQuery);

      if (!matchesNumber && !matchesText) continue;
    }

    out.add((originalIndex: i, episode: ep));
  }

  if (newestFirst && out.length > 1) {
    return out.reversed.toList();
  }
  return out;
}

({
  List<T> items,
  int page,
  int totalPages,
  int totalItems,
  int startItem,
  int endItem,
}) paginateEpisodeList<T>(
  List<T> items, {
  required int page,
  int pageSize = kEpisodePageSize,
}) {
  final safeSize = pageSize < 1 ? kEpisodePageSize : pageSize;
  final total = items.length;
  if (total == 0) {
    return (
      items: <T>[],
      page: 0,
      totalPages: 1,
      totalItems: 0,
      startItem: 0,
      endItem: 0,
    );
  }
  final totalPages = (total + safeSize - 1) ~/ safeSize;
  final safePage = page.clamp(0, totalPages - 1);
  final start = safePage * safeSize;
  final end = (start + safeSize) > total ? total : (start + safeSize);
  return (
    items: items.sublist(start, end),
    page: safePage,
    totalPages: totalPages,
    totalItems: total,
    startItem: start + 1,
    endItem: end,
  );
}

String episodePageRangeLabel(
  List<IndexedEpisode> filtered,
  int pageIndex,
  int pageSize,
) {
  final paged = paginateEpisodeList(
    filtered,
    page: pageIndex,
    pageSize: pageSize,
  );
  if (paged.items.isEmpty) return '';
  final firstEp = paged.items.first;
  final lastEp = paged.items.last;
  final firstNum = firstEp.episode.number ?? (firstEp.originalIndex + 1);
  final lastNum = lastEp.episode.number ?? (lastEp.originalIndex + 1);
  if (firstNum == lastNum) return '$firstNum';
  return '$firstNum\u2013$lastNum';
}

int pageIndexForOriginalEpisode(
  List<IndexedEpisode> filtered,
  int originalIndex, {
  int pageSize = kEpisodePageSize,
}) {
  final safeSize = pageSize < 1 ? kEpisodePageSize : pageSize;
  final pos = filtered.indexWhere((e) => e.originalIndex == originalIndex);
  if (pos < 0) return 0;
  return pos ~/ safeSize;
}

class AnimeEpisodeControlsBar extends StatelessWidget {
  final TextEditingController controller;
  final String query;
  final ValueChanged<String> onQueryChanged;
  final VoidCallback onClearQuery;
  final bool newestFirst;
  final VoidCallback onToggleSort;
  final bool hasFiller;
  final bool hideFiller;
  final VoidCallback? onToggleFiller;
  final VoidCallback? onJumpToCurrent;
  final int filteredCount;
  final int totalCount;
  final double horizontalPadding;

  const AnimeEpisodeControlsBar({
    super.key,
    required this.controller,
    required this.query,
    required this.onQueryChanged,
    required this.onClearQuery,
    required this.newestFirst,
    required this.onToggleSort,
    this.hasFiller = false,
    this.hideFiller = false,
    this.onToggleFiller,
    this.onJumpToCurrent,
    required this.filteredCount,
    required this.totalCount,
    this.horizontalPadding = 0,
  });

  @override
  Widget build(BuildContext context) {
    final isFiltered = query.trim().isNotEmpty || hideFiller;
    return Padding(
      padding: EdgeInsets.fromLTRB(horizontalPadding, 6, horizontalPadding, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            key: const Key('anime-episode-search'),
            controller: controller,
            onChanged: onQueryChanged,
            style: const TextStyle(color: XcomixTheme.text, fontSize: 13.5),
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              hintText: 'Search ep # or title…',
              hintStyle:
                  const TextStyle(color: XcomixTheme.dimText, fontSize: 13),
              prefixIcon: const Icon(Icons.search_rounded,
                  size: 19, color: XcomixTheme.dimText),
              suffixIcon: query.isNotEmpty
                  ? IconButton(
                      key: const Key('anime-episode-search-clear'),
                      tooltip: 'Clear search',
                      icon: const Icon(Icons.close_rounded,
                          size: 18, color: XcomixTheme.dimText),
                      onPressed: onClearQuery,
                    )
                  : null,
              filled: true,
              fillColor: Colors.white.withOpacity(0.05),
              isDense: true,
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: XcomixTheme.glassBorder),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: XcomixTheme.glassBorder),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide:
                    BorderSide(color: XcomixTheme.violet.withOpacity(0.75)),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _controlChip(
                key: const Key('anime-episode-sort'),
                icon: Icons.swap_vert_rounded,
                label: newestFirst ? 'Newest first' : '1 \u2192 N',
                active: newestFirst,
                onTap: onToggleSort,
              ),
              if (onJumpToCurrent != null)
                _controlChip(
                  key: const Key('anime-episode-jump-current'),
                  icon: Icons.my_location_rounded,
                  label: 'Current ep',
                  active: true,
                  onTap: onJumpToCurrent!,
                ),
              if (hasFiller && onToggleFiller != null)
                _controlChip(
                  key: const Key('anime-episode-filler-toggle'),
                  icon: hideFiller
                      ? Icons.filter_alt
                      : Icons.filter_alt_outlined,
                  label: 'Hide filler',
                  active: hideFiller,
                  onTap: onToggleFiller!,
                ),
              if (isFiltered)
                Text(
                  '$filteredCount of $totalCount eps',
                  style: const TextStyle(
                    color: XcomixTheme.dimText,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _controlChip({
    Key? key,
    required IconData icon,
    required String label,
    required bool active,
    required VoidCallback onTap,
  }) {
    return InkWell(
      key: key,
      onTap: onTap,
      borderRadius: BorderRadius.circular(999),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: active
              ? XcomixTheme.violet.withOpacity(0.16)
              : Colors.white.withOpacity(0.05),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: active
                ? XcomixTheme.violet.withOpacity(0.6)
                : XcomixTheme.glassBorder,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 14,
              color: active ? XcomixTheme.violet : XcomixTheme.dimText,
            ),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                color: active ? XcomixTheme.violet : XcomixTheme.text,
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class AnimeEpisodePaginationBar extends StatelessWidget {
  final List<IndexedEpisode> filtered;
  final int currentPage;
  final int totalPages;
  final int pageSize;
  final ValueChanged<int> onPageChanged;
  final ValueChanged<int> onPageSizeChanged;
  final double horizontalPadding;

  const AnimeEpisodePaginationBar({
    super.key,
    required this.filtered,
    required this.currentPage,
    required this.totalPages,
    required this.pageSize,
    required this.onPageChanged,
    required this.onPageSizeChanged,
    this.horizontalPadding = 0,
  });

  @override
  Widget build(BuildContext context) {
    if (totalPages <= 1) return const SizedBox.shrink();
    return Padding(
      padding: EdgeInsets.fromLTRB(horizontalPadding, 2, horizontalPadding, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _navArrow(
                key: const Key('anime-episode-prev-page-top'),
                icon: Icons.chevron_left_rounded,
                enabled: currentPage > 0,
                onTap: () => onPageChanged(currentPage - 1),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Page ${currentPage + 1} / $totalPages',
                  style: const TextStyle(
                    color: XcomixTheme.dimText,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              PopupMenuButton<int>(
                key: const Key('anime-episode-page-size'),
                color: XcomixTheme.background2,
                initialValue: pageSize,
                onSelected: onPageSizeChanged,
                itemBuilder: (_) => [
                  for (final sz in kEpisodePageSizes)
                    PopupMenuItem<int>(
                      value: sz,
                      child: Text(
                        '$sz per page',
                        style: TextStyle(
                          color: sz == pageSize
                              ? XcomixTheme.violet
                              : XcomixTheme.text,
                          fontWeight: FontWeight.w700,
                          fontSize: 13,
                        ),
                      ),
                    ),
                ],
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: Colors.white.withOpacity(0.05),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: XcomixTheme.glassBorder),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '$pageSize/pg',
                        style: const TextStyle(
                          color: XcomixTheme.text,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(width: 2),
                      const Icon(Icons.arrow_drop_down,
                          size: 16, color: XcomixTheme.dimText),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              _navArrow(
                key: const Key('anime-episode-next-page-top'),
                icon: Icons.chevron_right_rounded,
                enabled: currentPage < totalPages - 1,
                onTap: () => onPageChanged(currentPage + 1),
              ),
            ],
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 32,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: totalPages,
              separatorBuilder: (_, __) => const SizedBox(width: 6),
              itemBuilder: (_, p) {
                final active = p == currentPage;
                final range = episodePageRangeLabel(filtered, p, pageSize);
                return InkWell(
                  key: ValueKey('anime-episode-page-pill-$p'),
                  onTap: active ? null : () => onPageChanged(p),
                  borderRadius: BorderRadius.circular(10),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 11),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: active
                          ? XcomixTheme.violet.withOpacity(0.18)
                          : Colors.white.withOpacity(0.05),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: active
                            ? XcomixTheme.violet.withOpacity(0.75)
                            : XcomixTheme.glassBorder,
                      ),
                    ),
                    child: Text(
                      range,
                      style: TextStyle(
                        color: active ? XcomixTheme.violet : XcomixTheme.text,
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                      ),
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

  Widget _navArrow({
    Key? key,
    required IconData icon,
    required bool enabled,
    required VoidCallback onTap,
  }) {
    return InkWell(
      key: key,
      onTap: enabled ? onTap : null,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        width: 30,
        height: 30,
        decoration: BoxDecoration(
          color: Colors.white.withOpacity(enabled ? 0.06 : 0.02),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: XcomixTheme.glassBorder),
        ),
        child: Icon(
          icon,
          size: 18,
          color: enabled ? XcomixTheme.text : XcomixTheme.dimText.withOpacity(0.4),
        ),
      ),
    );
  }
}

class AnimeEpisodePaginationFooter extends StatelessWidget {
  final int currentPage;
  final int totalPages;
  final ValueChanged<int> onPageChanged;
  final double horizontalPadding;

  const AnimeEpisodePaginationFooter({
    super.key,
    required this.currentPage,
    required this.totalPages,
    required this.onPageChanged,
    this.horizontalPadding = 0,
  });

  @override
  Widget build(BuildContext context) {
    if (totalPages <= 1) return const SizedBox.shrink();
    return Padding(
      padding: EdgeInsets.fromLTRB(horizontalPadding, 6, horizontalPadding, 4),
      child: Row(
        children: [
          OutlinedButton.icon(
            key: const Key('anime-episode-prev-page-bottom'),
            onPressed:
                currentPage > 0 ? () => onPageChanged(currentPage - 1) : null,
            icon: const Icon(Icons.chevron_left_rounded, size: 17),
            label: const Text('Prev'),
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              textStyle:
                  const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
            ),
          ),
          Expanded(
            child: Text(
              'Page ${currentPage + 1} of $totalPages',
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: XcomixTheme.dimText,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          OutlinedButton.icon(
            key: const Key('anime-episode-next-page-bottom'),
            onPressed: currentPage < totalPages - 1
                ? () => onPageChanged(currentPage + 1)
                : null,
            icon: const Icon(Icons.chevron_right_rounded, size: 17),
            label: const Text('Next'),
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              textStyle:
                  const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
  }
}
