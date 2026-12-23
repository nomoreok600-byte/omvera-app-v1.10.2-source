// Shared Drama UI helpers: poster fallback, skeletons, empty/error states,
// dedupe + client-side sorting. No source/platform names are ever shown.
import 'package:flutter/material.dart';

import '../fx.dart';
import '../theme.dart';
import 'drama_models.dart';

/// Generic, reader-facing label for a collection. Real source names stay
/// internal and are never rendered. [index] is the provider's position
/// in the deduped provider list (see [dramaCollectionLabelFor]); the
/// number is index + 1 so every position gets a distinct number.
String dramaCollectionLabel(DramaProvider p, int index) {
  if (p.isAll) return 'All';
  if (p.isDramaBox) return 'HD Picks';
  return 'Collection ${index < 0 ? 1 : index + 1}';
}

/// Dedupes providers by key (first occurrence wins), preserving order.
/// Fetched provider lists can repeat a key, and the same key must never
/// render as two chips/tiles with two different collection numbers.
List<DramaProvider> dedupeDramaProviders(Iterable<DramaProvider> providers) {
  final seen = <String>{};
  final out = <DramaProvider>[];
  for (final p in providers) {
    final key = p.key.trim().toLowerCase();
    if (key.isEmpty || !seen.add(key)) continue;
    out.add(p);
  }
  return out;
}

/// Label for [p] within [providers], looked up BY KEY.
///
/// The quick chips are built from [kFeaturedDramaProviders] while the
/// provider list is later replaced by fetched instances, so an identity
/// lookup (`providers.indexOf(p)`) misses (-1) and every chip collapsed
/// to "Collection 1". Matching on [DramaProvider.key] against the
/// deduped list gives each collection a distinct, stable number that
/// agrees between the chip bar and the all-collections sheet. A
/// provider missing from [providers] (e.g. a featured chip the fetched
/// directory dropped) is numbered after the listed providers by its
/// featured position, so it still cannot collide with a listed one.
String dramaCollectionLabelFor(DramaProvider p, List<DramaProvider> providers) {
  if (p.isAll) return 'All';
  if (p.isDramaBox) return 'HD Picks';
  final deduped = dedupeDramaProviders(providers);
  final index = deduped.indexWhere((e) => e.key == p.key);
  if (index >= 0) return dramaCollectionLabel(p, index);
  final featuredIndex =
      kFeaturedDramaProviders.indexWhere((e) => e.key == p.key);
  if (featuredIndex >= 0) {
    return dramaCollectionLabel(p, deduped.length + featuredIndex);
  }
  return dramaCollectionLabel(p, deduped.length);
}

/// Strips any source/platform name that might arrive inside a section title.
String dramaSafeSectionTitle(String raw) {
  var title = raw.trim();
  if (title.isEmpty) return 'Trending';
  final names = <String>{
    for (final p in kFeaturedDramaProviders) p.label,
    ...kChartDramaSourceLabels.values,
  };
  for (final name in names) {
    if (name.length < 3) continue;
    title = title.replaceAll(
      RegExp(RegExp.escape(name), caseSensitive: false),
      '',
    );
  }
  title = title
      .replaceAll(RegExp(r'\s*[·|•-]\s*$'), '')
      .replaceAll(RegExp(r'^\s*[·|•-]\s*'), '')
      .replaceAll(RegExp(r'\s{2,}'), ' ')
      .trim();
  return title.isEmpty ? 'Trending' : title;
}

/// Dedupes by stable id (slug fallback), preserving first-seen order.
List<DramaItem> dedupeDramaItems(Iterable<DramaItem> items) {
  final seen = <String>{};
  final out = <DramaItem>[];
  for (final item in items) {
    final key = item.slug.isNotEmpty ? item.slug : item.id;
    if (key.isEmpty || seen.add(key)) out.add(item);
  }
  return out;
}

enum DramaSort {
  trending,
  newest,
  mostWatched,
  mostLiked,
  mostEpisodes,
  titleAz
}

extension DramaSortLabel on DramaSort {
  String get label => switch (this) {
        DramaSort.trending => 'Trending',
        DramaSort.newest => 'Newest',
        DramaSort.mostWatched => 'Most Watched',
        DramaSort.mostLiked => 'Most Liked',
        DramaSort.mostEpisodes => 'Most Episodes',
        DramaSort.titleAz => 'A–Z',
      };

  /// Server sort key, or null when sorting is done client-side.
  String? get serverKey => switch (this) {
        DramaSort.trending => 'hot',
        DramaSort.newest => 'latest',
        _ => null,
      };
}

List<DramaItem> sortDramaItems(List<DramaItem> items, DramaSort sort) {
  final out = List<DramaItem>.from(items);
  switch (sort) {
    case DramaSort.mostWatched:
      out.sort((a, b) => (b.playCount > 0 ? b.playCount : b.heatIndex)
          .compareTo(a.playCount > 0 ? a.playCount : a.heatIndex));
    case DramaSort.mostLiked:
      out.sort((a, b) => b.likeCount.compareTo(a.likeCount));
    case DramaSort.mostEpisodes:
      out.sort((a, b) => b.episodeCountHint.compareTo(a.episodeCountHint));
    case DramaSort.titleAz:
      out.sort(
          (a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
    case DramaSort.trending:
    case DramaSort.newest:
      break; // server order already reflects this
  }
  return out;
}

/// Cross-fade + slight rise between mutually exclusive screen states
/// (skeleton / empty / content, bookmarks / history), mirroring the
/// shell's tab transition. Children MUST carry distinct ValueKeys or
/// no switch animates. Opacity/transform only; honours reduced
/// motion (MediaQuery.disableAnimations -> instant swap).
class DramaStateSwitcher extends StatelessWidget {
  final Widget child;
  final Alignment alignment;
  const DramaStateSwitcher({
    super.key,
    required this.child,
    this.alignment = Alignment.center,
  });

  @override
  Widget build(BuildContext context) {
    final reduced = MediaQuery.of(context).disableAnimations;
    return AnimatedSwitcher(
      duration: reduced ? Duration.zero : const Duration(milliseconds: 240),
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      layoutBuilder: (current, previous) => Stack(
        alignment: alignment,
        fit: StackFit.passthrough,
        children: [...previous, if (current != null) current],
      ),
      transitionBuilder: (child, animation) => FadeTransition(
        opacity: animation,
        child: SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(0, 0.02),
            end: Offset.zero,
          ).animate(animation),
          child: child,
        ),
      ),
      child: child,
    );
  }
}

/// Gradient poster placeholder used whenever a cover is missing or fails.
class DramaPosterPlaceholder extends StatelessWidget {
  final String title;
  const DramaPosterPlaceholder({super.key, this.title = ''});

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF1A1426), Color(0xFF221426), Color(0xFF14122A)],
        ),
      ),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.amp_stories_rounded,
              size: 30,
              color: XcomixTheme.crimson.withOpacity(0.85),
            ),
            if (title.isNotEmpty) ...[
              const SizedBox(height: 6),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: Text(
                  title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Colors.white70,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    height: 1.25,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Network poster with placeholder on empty/error and a soft fade-in.
class DramaPosterImage extends StatelessWidget {
  final DramaItem item;
  final int cacheWidth;
  const DramaPosterImage(
      {super.key, required this.item, this.cacheWidth = 280});

  @override
  Widget build(BuildContext context) {
    if (item.displayCover.isEmpty) {
      return DramaPosterPlaceholder(title: item.title);
    }
    return Image.network(
      item.displayCover,
      fit: BoxFit.cover,
      cacheWidth: cacheWidth,
      filterQuality: FilterQuality.low,
      frameBuilder: (_, child, frame, wasSync) {
        if (wasSync || frame != null) return child;
        return DramaPosterPlaceholder(title: item.title);
      },
      errorBuilder: (_, __, ___) => DramaPosterPlaceholder(title: item.title),
    );
  }
}

/// Glass chip (crimson accent border) for overlays. No BackdropFilter,
/// same as GlassPanel: a denser translucent fill reads as the same
/// glass without per-chip backdrop blur work while scrolling.
class DramaGlassChip extends StatelessWidget {
  final Widget child;
  const DramaGlassChip({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: Colors.black.withOpacity(0.55),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: XcomixTheme.crimson.withOpacity(0.45)),
      ),
      child: child,
    );
  }
}

/// Skeleton poster grid shown while a listing loads.
class DramaSkeletonGrid extends StatelessWidget {
  final int count;
  const DramaSkeletonGrid({super.key, this.count = 12});

  @override
  Widget build(BuildContext context) {
    return GridView.builder(
      physics: const NeverScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(14, 6, 14, 24),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        mainAxisSpacing: 14,
        crossAxisSpacing: 10,
        childAspectRatio: 0.54,
      ),
      itemCount: count,
      itemBuilder: (_, __) => const Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: ShimmerBox(radius: 12)),
          SizedBox(height: 7),
          ShimmerBox(width: double.infinity, height: 11, radius: 5),
          SizedBox(height: 5),
          ShimmerBox(width: 64, height: 10, radius: 5),
        ],
      ),
    );
  }
}

/// Empty / error state with a working action. Every drama list uses this so
/// no screen can dead-end.
class DramaEmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;
  final String? secondaryLabel;
  final VoidCallback? onSecondary;

  const DramaEmptyState({
    super.key,
    this.icon = Icons.amp_stories_outlined,
    required this.title,
    this.message = '',
    this.actionLabel,
    this.onAction,
    this.secondaryLabel,
    this.onSecondary,
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      // Entrance (not FadeSlideIn): its delay timer is cancelled on
      // dispose, so short-lived empty states never leak a timer.
      child: Entrance(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 72,
                height: 72,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: XcomixTheme.crimson.withOpacity(0.12),
                  border:
                      Border.all(color: XcomixTheme.crimson.withOpacity(0.35)),
                ),
                child: Icon(icon, size: 32, color: XcomixTheme.crimson),
              ),
              const SizedBox(height: 14),
              Text(
                title,
                textAlign: TextAlign.center,
                style: XcomixTheme.titleMedium,
              ),
              if (message.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  message,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: XcomixTheme.dimText,
                    fontSize: 12.5,
                    height: 1.4,
                  ),
                ),
              ],
              if (actionLabel != null && onAction != null) ...[
                const SizedBox(height: 16),
                PressScale(
                  child: FilledButton.icon(
                    onPressed: onAction,
                    style: FilledButton.styleFrom(
                      backgroundColor: XcomixTheme.crimson,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 20, vertical: 11),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: Text(
                      actionLabel!,
                      style: const TextStyle(fontWeight: FontWeight.w800),
                    ),
                  ),
                ),
              ],
              if (secondaryLabel != null && onSecondary != null) ...[
                const SizedBox(height: 8),
                TextButton(
                  onPressed: onSecondary,
                  child: Text(
                    secondaryLabel!,
                    style: const TextStyle(color: XcomixTheme.violet),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Horizontal sort chip row shared by browse/tag/search.
class DramaSortBar extends StatelessWidget {
  final DramaSort selected;
  final ValueChanged<DramaSort> onSelect;
  const DramaSortBar(
      {super.key, required this.selected, required this.onSelect});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 38,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        itemCount: DramaSort.values.length,
        separatorBuilder: (_, __) => const SizedBox(width: 7),
        itemBuilder: (_, i) {
          final sort = DramaSort.values[i];
          // NeonPill animates its selected fill (220ms cross-fade),
          // matching manga/anime/movie browse chips.
          return NeonPill(
            label: sort.label,
            selected: sort == selected,
            onTap: () => onSelect(sort),
          );
        },
      ),
    );
  }
}

String dramaFmtDuration(int sec) {
  if (sec <= 0) return '0:00';
  final m = sec ~/ 60;
  final s = sec % 60;
  return '$m:${s.toString().padLeft(2, '0')}';
}
