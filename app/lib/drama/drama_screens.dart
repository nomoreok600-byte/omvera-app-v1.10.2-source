// Microdrama (Short Drama Reels) Home, Browse, Search & Library screens.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../fx.dart';
import '../novels/media_switcher.dart';
import '../search_ui.dart';
import '../store.dart';
import '../theme.dart';
import '../widgets.dart' show AuthForm;
import 'drama_api.dart';
import 'drama_detail.dart';
import 'drama_library.dart';
import 'drama_models.dart';
import 'drama_player.dart';
import 'drama_widgets.dart';

// ---------------------------------------------------------------------------
// Shared Drama Card (2:3 vertical short-drama poster with fast decode)
// ---------------------------------------------------------------------------

class _DramaPosterCard extends StatelessWidget {
  final DramaItem item;
  final VoidCallback onTap;
  final int? rank;
  final double? width;

  const _DramaPosterCard({
    required this.item,
    required this.onTap,
    this.rank,
    this.width,
  });

  @override
  Widget build(BuildContext context) {
    final badge = item.cleanEpisodeBadge;
    // RepaintBoundary + PressScale, same as MangaCard/AnimeCard: the
    // card scales to 0.97 while touched and its cover/ripple repaint
    // never repaints neighbouring cards while scrolling.
    final card = RepaintBoundary(
      child: PressScale(
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AspectRatio(
                aspectRatio: 2 / 3,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: DecoratedBox(
                    position: DecorationPosition.foreground,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: XcomixTheme.glassBorder),
                    ),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        DramaPosterImage(item: item),
                        if (rank != null && rank! > 0)
                          Positioned(
                            top: 6,
                            left: 6,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: rank! <= 3
                                    ? XcomixTheme.crimson
                                    : Colors.black.withOpacity(0.76),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                '#$rank',
                                style: TextStyle(
                                  color:
                                      rank! <= 3 ? Colors.white : Colors.white,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                            ),
                          ),
                        if (badge.isNotEmpty)
                          Positioned(
                            right: 6,
                            bottom: 6,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: Colors.black.withOpacity(0.78),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                badge,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                item.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: XcomixTheme.text,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  height: 1.2,
                ),
              ),
              if (item.playsLabel.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  '${item.playsLabel} views',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: XcomixTheme.dimText,
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
    if (width != null) {
      return SizedBox(width: width, child: card);
    }
    return card;
  }
}

// ---------------------------------------------------------------------------
// Shared Multi-Site Switcher (59+ live short drama platforms)
// ---------------------------------------------------------------------------

class _DramaSiteBar extends StatelessWidget {
  final String selectedKey;
  final List<DramaProvider> providers;
  final ValueChanged<DramaProvider> onSelect;
  final VoidCallback onOpenAll;

  const _DramaSiteBar({
    required this.selectedKey,
    required this.providers,
    required this.onSelect,
    required this.onOpenAll,
  });

  @override
  Widget build(BuildContext context) {
    // Dedupe by key, and resolve every quick chip to the fetched
    // provider instance with the same key when there is one. The
    // featured constants are different instances from the fetched
    // list, so identity lookups against [providers] miss; all
    // matching/labeling here is by key (see dramaCollectionLabelFor).
    final dedupedProviders = dedupeDramaProviders(providers);
    DramaProvider resolve(DramaProvider p) {
      for (final candidate in dedupedProviders) {
        if (candidate.key == p.key) return candidate;
      }
      return p;
    }

    final quick = <DramaProvider>[];
    final seen = <String>{};
    for (final p in kFeaturedDramaProviders.take(10)) {
      if (seen.add(p.key)) quick.add(resolve(p));
    }
    if (!seen.contains(selectedKey)) {
      for (final p in dedupedProviders) {
        if (p.key == selectedKey && seen.add(p.key)) {
          quick.insert(1, p);
          break;
        }
      }
    }
    // Numbering universe: listed providers first (so chip numbers
    // match the all-collections sheet), then any featured-only chips,
    // so every chip still gets a distinct Collection number.
    final numbering = dedupeDramaProviders([...dedupedProviders, ...quick]);
    return SizedBox(
      height: 38,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        itemCount: quick.length + 1,
        separatorBuilder: (_, __) => const SizedBox(width: 7),
        itemBuilder: (_, i) {
          if (i == quick.length) {
            return NeonPill(
              icon: Icons.apps_rounded,
              label: dedupedProviders.length > 16
                  ? 'More (${dedupedProviders.length - 1})'
                  : 'More',
              onTap: onOpenAll,
            );
          }
          final p = quick[i];
          // NeonPill cross-fades its selected fill instead of the
          // ChoiceChip snap, matching the other media browse bars.
          return NeonPill(
            label: dramaCollectionLabelFor(p, numbering),
            selected: p.key == selectedKey,
            onTap: () => onSelect(p),
          );
        },
      ),
    );
  }
}

Future<DramaProvider?> _showAllDramaSitesSheet(
  BuildContext context, {
  required List<DramaProvider> providers,
  required String selectedKey,
}) {
  final dedupedProviders = dedupeDramaProviders(providers);
  return showModalBottomSheet<DramaProvider>(
    context: context,
    backgroundColor: XcomixTheme.background2,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
    ),
    builder: (ctx) {
      String q = '';
      return StatefulBuilder(
        builder: (ctx, setSheetState) {
          // Filter on the reader-facing label only — source names
          // are never shown or searchable here.
          final filtered = q.isEmpty
              ? dedupedProviders
              : dedupedProviders
                  .where((p) => dramaCollectionLabelFor(p, dedupedProviders)
                      .toLowerCase()
                      .contains(q.toLowerCase()))
                  .toList(growable: false);
          return DraggableScrollableSheet(
            expand: false,
            initialChildSize: 0.72,
            minChildSize: 0.45,
            maxChildSize: 0.92,
            builder: (_, scrollCtrl) => Column(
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
                FadeSlideIn(
                  index: 0,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
                    child: Row(
                      children: [
                        const Expanded(
                          child: Text(
                            'Browse Collections',
                            style: XcomixTheme.titleMedium,
                          ),
                        ),
                        Text(
                          '${dedupedProviders.length} collections',
                          style: const TextStyle(
                            color: XcomixTheme.dimText,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                FadeSlideIn(
                  index: 1,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                    child: TextField(
                      onChanged: (v) => setSheetState(() => q = v.trim()),
                      style: const TextStyle(color: XcomixTheme.text),
                      decoration: InputDecoration(
                        hintText: 'Filter collections…',
                        hintStyle: const TextStyle(
                            color: XcomixTheme.dimText, fontSize: 13),
                        prefixIcon: const Icon(Icons.search,
                            color: XcomixTheme.dimText, size: 20),
                        filled: true,
                        fillColor: Colors.white.withOpacity(0.06),
                        contentPadding:
                            const EdgeInsets.symmetric(vertical: 10),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                  ),
                ),
                Expanded(
                  child: filtered.isEmpty
                      ? const DramaEmptyState(
                          icon: Icons.search_off_rounded,
                          title: 'No collections match',
                          message: 'Try a different search.',
                        )
                      : GridView.builder(
                          controller: scrollCtrl,
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 28),
                          gridDelegate:
                              const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 3,
                            mainAxisSpacing: 8,
                            crossAxisSpacing: 8,
                            childAspectRatio: 2.35,
                          ),
                          itemCount: filtered.length,
                          itemBuilder: (_, i) {
                            final p = filtered[i];
                            final active = p.key == selectedKey;
                            return PressScale(
                              child: InkWell(
                                borderRadius: BorderRadius.circular(12),
                                onTap: () => Navigator.of(ctx).pop(p),
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 220),
                                  curve: Curves.easeOut,
                                  alignment: Alignment.center,
                                  padding:
                                      const EdgeInsets.symmetric(horizontal: 6),
                                  decoration: BoxDecoration(
                                    color: active
                                        ? XcomixTheme.violet.withOpacity(0.22)
                                        : Colors.white.withOpacity(0.05),
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(
                                      color: active
                                          ? XcomixTheme.violet
                                          : XcomixTheme.glassBorder,
                                    ),
                                  ),
                                  child: Text(
                                    dramaCollectionLabelFor(
                                        p, dedupedProviders),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      color: active
                                          ? XcomixTheme.violet
                                          : XcomixTheme.text,
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w700,
                                    ),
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
        },
      );
    },
  );
}

// ---------------------------------------------------------------------------
// Home Screen — Unified 16/10.2 Hero + MediaSwitcher + Multi-Site Switcher +
//               Reels Banner + Unified 16:9 History Rail + Platform Rails
// ---------------------------------------------------------------------------

class DramaHomeScreen extends StatefulWidget {
  final VoidCallback onGoBrowse;
  const DramaHomeScreen({super.key, required this.onGoBrowse});

  @override
  State<DramaHomeScreen> createState() => _DramaHomeScreenState();
}

class _DramaHomeScreenState extends State<DramaHomeScreen> {
  DramaHomeData? _data;
  List<DramaProvider> _providers = kFeaturedDramaProviders;
  DramaProvider _selectedProvider = kFeaturedDramaProviders.first;
  List<DramaSection> _siteSections = const [];
  bool _loadingSite = false;
  bool _loading = true;
  final PageController _heroController = PageController();
  final ScrollController _homeScroll = ScrollController();
  int _heroIndex = 0;
  Timer? _heroTimer;

  @override
  void initState() {
    super.initState();
    TabScrollTop.register(0, _homeScroll);
    unawaited(DramaLibrary.instance.ensureLoaded());
    unawaited(_load());
    unawaited(_loadProviderDirectory());
  }

  Future<void> _loadProviderDirectory() async {
    final all = await DramaApi.instance.fetchAllProviders();
    if (!mounted || all.isEmpty) return;
    setState(() => _providers = all);
  }

  Future<void> _selectProvider(DramaProvider provider) async {
    if (provider.key == _selectedProvider.key) return;
    setState(() {
      _selectedProvider = provider;
      _loadingSite = !provider.isAll;
      _siteSections = const [];
    });
    if (provider.isAll) return;
    if (provider.isDramaBox) {
      final res = await DramaApi.instance.fetchDramaboxCatalog(page: 1);
      if (!mounted || _selectedProvider.key != provider.key) return;
      setState(() {
        _siteSections = res.items.isNotEmpty
            ? [DramaSection(title: 'HD Picks', items: res.items)]
            : const [];
        _loadingSite = false;
      });
      return;
    }
    final secs = await DramaApi.instance.fetchProviderSections(provider.key);
    if (!mounted || _selectedProvider.key != provider.key) return;
    setState(() {
      _siteSections = secs;
      _loadingSite = false;
    });
  }

  Future<void> _openSitesSheet() async {
    final picked = await _showAllDramaSitesSheet(
      context,
      providers: _providers,
      selectedKey: _selectedProvider.key,
    );
    if (picked != null && mounted) {
      unawaited(_selectProvider(picked));
    }
  }

  @override
  void dispose() {
    _heroTimer?.cancel();
    TabScrollTop.unregister(0, _homeScroll);
    _homeScroll.dispose();
    _heroController.dispose();
    super.dispose();
  }

  Future<void> _load({bool force = false}) async {
    final data = await DramaApi.instance.fetchHome(force: force);
    if (!mounted) return;
    setState(() {
      _data = data;
      _loading = false;
    });
    _startHeroTimer(data.spotlight.length);
  }

  void _startHeroTimer(int count) {
    _heroTimer?.cancel();
    if (count <= 1) return;
    _heroTimer = Timer.periodic(const Duration(seconds: 6), (_) {
      if (!mounted || !_heroController.hasClients) return;
      final next = (_heroIndex + 1) % count;
      if (MediaQuery.of(context).disableAnimations) {
        _heroController.jumpToPage(next);
        return;
      }
      _heroController.animateToPage(
        next,
        duration: const Duration(milliseconds: 450),
        curve: Curves.easeOutCubic,
      );
    });
  }

  void _openDetail(DramaItem item) {
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => DramaDetailScreen(item: item)),
    );
  }

  void _openReels(List<DramaItem> items, {int index = 0}) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => DramaReelPlayerScreen.feed(
          feedItems: items,
          initialFeedIndex: index,
        ),
      ),
    );
  }

  void _resumeHistory(DramaHistoryEntry entry) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => DramaReelPlayerScreen(
          item: entry.item,
          initialEpisode: entry.episode,
        ),
      ),
    );
  }

  void _openTag(String tag) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => DramaTagScreen(tag: tag),
      ),
    );
  }

  Widget _heroSlider(List<DramaItem> items) {
    if (items.isEmpty) return const SizedBox.shrink();
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: AspectRatio(
            aspectRatio: 16 / 10.2,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(18),
              child: PageView.builder(
                controller: _heroController,
                itemCount: items.length,
                onPageChanged: (i) => setState(() => _heroIndex = i),
                itemBuilder: (_, i) {
                  final d = items[i];
                  final current = i == _heroIndex;
                  return AnimatedScale(
                    scale: current ? 1.0 : 0.96,
                    duration: const Duration(milliseconds: 350),
                    curve: Curves.easeOutCubic,
                    child: AnimatedOpacity(
                      opacity: current ? 1.0 : 0.75,
                      duration: const Duration(milliseconds: 350),
                      curve: Curves.easeOutCubic,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          DramaPosterImage(item: d, cacheWidth: 680),
                          Container(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [
                                  Colors.black.withOpacity(0.1),
                                  Colors.black.withOpacity(0.35),
                                  Colors.black.withOpacity(0.92),
                                ],
                              ),
                            ),
                          ),
                          Positioned(
                            left: 16,
                            right: 16,
                            bottom: 14,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (d.tags.isNotEmpty)
                                  Text(
                                    d.tags.take(2).join(' · ').toUpperCase(),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: XcomixTheme.violet,
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: 0.8,
                                    ),
                                  ),
                                const SizedBox(height: 3),
                                Text(
                                  d.title,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 19,
                                    fontWeight: FontWeight.w800,
                                    height: 1.15,
                                  ),
                                ),
                                const SizedBox(height: 10),
                                Row(
                                  children: [
                                    PressScale(
                                      child: FilledButton.icon(
                                        onPressed: () =>
                                            Navigator.of(context).push(
                                          MaterialPageRoute(
                                            builder: (_) =>
                                                DramaReelPlayerScreen(
                                              item: d,
                                              initialEpisode: 1,
                                            ),
                                          ),
                                        ),
                                        style: FilledButton.styleFrom(
                                          backgroundColor: XcomixTheme.crimson,
                                          foregroundColor: Colors.white,
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 14, vertical: 8),
                                          minimumSize: const Size(0, 36),
                                          shape: RoundedRectangleBorder(
                                            borderRadius:
                                                BorderRadius.circular(10),
                                          ),
                                        ),
                                        icon: const Icon(
                                            Icons.play_arrow_rounded,
                                            size: 18),
                                        label: const Text(
                                          'Watch Now',
                                          style: TextStyle(
                                              fontSize: 12.5,
                                              fontWeight: FontWeight.w800),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    PressScale(
                                      child: OutlinedButton(
                                        onPressed: () => _openDetail(d),
                                        style: OutlinedButton.styleFrom(
                                          foregroundColor: Colors.white,
                                          side: BorderSide(
                                              color: Colors.white
                                                  .withOpacity(0.32)),
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 12, vertical: 8),
                                          minimumSize: const Size(0, 36),
                                          shape: RoundedRectangleBorder(
                                            borderRadius:
                                                BorderRadius.circular(10),
                                          ),
                                        ),
                                        child: const Text(
                                          'Details',
                                          style: TextStyle(
                                              fontSize: 12.5,
                                              fontWeight: FontWeight.w700),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
        if (items.length > 1) ...[
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              for (var i = 0; i < items.length; i++)
                GestureDetector(
                  onTap: () {
                    if (MediaQuery.of(context).disableAnimations) {
                      _heroController.jumpToPage(i);
                    } else {
                      _heroController.animateToPage(
                        i,
                        duration: const Duration(milliseconds: 350),
                        curve: Curves.easeOutCubic,
                      );
                    }
                  },
                  behavior: HitTestBehavior.opaque,
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 220),
                    curve: Curves.easeOut,
                    margin: const EdgeInsets.symmetric(horizontal: 3),
                    width: i == _heroIndex ? 18 : 6,
                    height: 5,
                    decoration: BoxDecoration(
                      color: i == _heroIndex
                          ? XcomixTheme.violet
                          : Colors.white.withOpacity(0.26),
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _reelsBanner(List<DramaItem> feed) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: PressScale(
        child: InkWell(
          onTap: feed.isEmpty
              ? () => ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                        content: Text('Reels are loading — try Browse')),
                  )
              : () => _openReels(feed),
          borderRadius: BorderRadius.circular(16),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [
                  XcomixTheme.violet.withOpacity(0.22),
                  const Color(0xFF7C6CF0).withOpacity(0.18),
                ],
              ),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: XcomixTheme.violet.withOpacity(0.45)),
            ),
            child: Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: XcomixTheme.violet.withOpacity(0.22),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(Icons.amp_stories_rounded,
                      color: XcomixTheme.violet, size: 22),
                ),
                const SizedBox(width: 12),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'For You Reels',
                        style: TextStyle(
                          color: XcomixTheme.text,
                          fontSize: 14.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      SizedBox(height: 1),
                      Text(
                        'Swipe vertically through trending short dramas',
                        style: TextStyle(
                          color: XcomixTheme.dimText,
                          fontSize: 11.5,
                        ),
                      ),
                    ],
                  ),
                ),
                const Icon(Icons.chevron_right_rounded,
                    color: XcomixTheme.violet, size: 22),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _continueWatchingRail() {
    return ListenableBuilder(
      listenable: DramaLibrary.instance,
      builder: (_, __) {
        final history = DramaLibrary.instance.sortedHistory;
        if (history.isEmpty) return const SizedBox.shrink();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 18, 16, 10),
              child: Text('Continue Watching', style: XcomixTheme.titleMedium),
            ),
            SizedBox(
              height: 188,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                itemCount: history.length.clamp(0, 16),
                separatorBuilder: (_, __) => const SizedBox(width: 10),
                itemBuilder: (_, i) {
                  final h = history[i];
                  return SizedBox(
                    width: 220,
                    child: PressScale(
                      child: InkWell(
                        onTap: () => _resumeHistory(h),
                        borderRadius: BorderRadius.circular(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            AspectRatio(
                              aspectRatio: 16 / 9,
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(14),
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    DramaPosterImage(
                                        item: h.item, cacheWidth: 360),
                                    Container(
                                      color: Colors.black.withOpacity(0.28),
                                    ),
                                    const Center(
                                      child: Icon(
                                        Icons.play_circle_fill_rounded,
                                        color: Colors.white,
                                        size: 36,
                                      ),
                                    ),
                                    Positioned(
                                      right: 8,
                                      bottom: 8,
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 7, vertical: 2),
                                        decoration: BoxDecoration(
                                          color: Colors.black.withOpacity(0.78),
                                          borderRadius:
                                              BorderRadius.circular(6),
                                        ),
                                        child: Text(
                                          h.epBadge,
                                          style: const TextStyle(
                                            color: XcomixTheme.violet,
                                            fontSize: 10,
                                            fontWeight: FontWeight.w800,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              h.item.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: XcomixTheme.text,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            Text(
                              h.positionSec > 5
                                  ? 'Resume ${h.epBadge} · ${dramaFmtDuration(h.positionSec)}'
                                  : 'Resume ${h.epBadge}',
                              style: const TextStyle(
                                color: XcomixTheme.dimText,
                                fontSize: 10.5,
                              ),
                            ),
                            if (h.durationSec > 0) ...[
                              const SizedBox(height: 4),
                              ClipRRect(
                                borderRadius: BorderRadius.circular(99),
                                child: LinearProgressIndicator(
                                  value: (h.positionSec / h.durationSec)
                                      .clamp(0.0, 1.0),
                                  minHeight: 3,
                                  backgroundColor: Colors.white12,
                                  color: XcomixTheme.crimson,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        );
      },
    );
  }

  /// Home rails must never repeat the same series in two sections
  /// (Hot and Latest arrived identical). Each rail keeps only items
  /// not already shown above it, ordered by its own real criterion:
  /// Hot by views, Latest by update time, Discover by likes.
  List<DramaItem> _railItems(
    List<DramaItem> items,
    Set<String> shown, {
    required int Function(DramaItem a, DramaItem b) compare,
  }) {
    final sorted = dedupeDramaItems(items)
        .where((e) => !shown.contains(e.slug.isNotEmpty ? e.slug : e.id))
        .toList()
      ..sort(compare);
    // Cap each rail so identical source lists still leave different
    // items for the next section instead of an empty rail.
    final out = sorted.take(12).toList();
    for (final e in out) {
      shown.add(e.slug.isNotEmpty ? e.slug : e.id);
    }
    return out;
  }

  Widget _rail(
    String title,
    List<DramaItem> rawItems, {
    bool ranked = false,
    VoidCallback? onSeeAll,
  }) {
    final items = dedupeDramaItems(rawItems);
    if (items.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 20, 12, 10),
          child: Row(
            children: [
              Expanded(
                child: Text(dramaSafeSectionTitle(title),
                    style: XcomixTheme.titleMedium),
              ),
              if (onSeeAll != null)
                PressScale(
                  child: TextButton(
                    onPressed: onSeeAll,
                    child: const Text(
                      'See all',
                      style: TextStyle(color: XcomixTheme.violet, fontSize: 12),
                    ),
                  ),
                ),
            ],
          ),
        ),
        SizedBox(
          height: 226,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            cacheExtent: 400,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: items.length,
            separatorBuilder: (_, __) => const SizedBox(width: 10),
            itemBuilder: (_, i) => _DramaPosterCard(
              item: items[i],
              width: 112,
              rank: ranked ? (items[i].rank > 0 ? items[i].rank : i + 1) : null,
              onTap: () => _openDetail(items[i]),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final data = _data;
    if (_loading && data == null) {
      return ListView(
        padding: const EdgeInsets.only(bottom: 32 + kFloatingNavClearance),
        children: [
          const FadeSlideIn(
            index: 0,
            child: Padding(
              padding: EdgeInsets.fromLTRB(16, 10, 16, 8),
              child:
                  ShimmerBox(width: double.infinity, height: 238, radius: 18),
            ),
          ),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 12, 16, 2),
            child: MediaSwitcher(),
          ),
          const SizedBox(height: 18),
          const FadeSlideIn(
            index: 1,
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: 16),
              child: ShimmerBox(width: double.infinity, height: 64, radius: 16),
            ),
          ),
          const SizedBox(height: 20),
          const FadeSlideIn(
            index: 2,
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: 16),
              child: ShimmerBox(width: 150, height: 18, radius: 6),
            ),
          ),
          const SizedBox(height: 12),
          SizedBox(
            height: 210,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              itemCount: 4,
              separatorBuilder: (_, __) => const SizedBox(width: 10),
              itemBuilder: (_, __) => const SizedBox(
                width: 112,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: ShimmerBox(radius: 12)),
                    SizedBox(height: 7),
                    ShimmerBox(width: double.infinity, height: 11, radius: 5),
                  ],
                ),
              ),
            ),
          ),
        ],
      );
    }
    if (data == null || data.isEmpty) {
      return DramaEmptyState(
        icon: Icons.wifi_off_rounded,
        title: 'Could not load short dramas',
        message: 'Check your connection and try again.',
        actionLabel: 'Retry',
        onAction: () {
          setState(() => _loading = true);
          unawaited(_load(force: true));
        },
        secondaryLabel: 'Go to Browse',
        onSecondary: widget.onGoBrowse,
      );
    }

    // Deduped home rails: no series appears in two sections.
    final shownIds = <String>{};
    final hdRail = _railItems(data.dramabox, shownIds,
        compare: (a, b) => b.playCount.compareTo(a.playCount));
    final trendingRail = _railItems(data.trending, shownIds,
        compare: (a, b) => b.heatIndex.compareTo(a.heatIndex));
    final hotRail = _railItems(data.hot, shownIds,
        compare: (a, b) => b.playCount.compareTo(a.playCount));
    final latestRail = _railItems(data.latest, shownIds, compare: (a, b) {
      final da = DateTime.tryParse(a.updatedAt);
      final db = DateTime.tryParse(b.updatedAt);
      if (da != null && db != null) return db.compareTo(da);
      return b.updatedAt.compareTo(a.updatedAt);
    });
    final discoverRail = _railItems(data.reels, shownIds,
        compare: (a, b) => b.likeCount.compareTo(a.likeCount));

    return RefreshIndicator(
      color: XcomixTheme.violet,
      onRefresh: () async {
        if (_selectedProvider.isAll) {
          await _load(force: true);
        } else {
          final p = _selectedProvider;
          setState(() => _loadingSite = true);
          if (p.isDramaBox) {
            final res = await DramaApi.instance.fetchDramaboxCatalog(page: 1);
            if (!mounted) return;
            setState(() {
              _siteSections = res.items.isNotEmpty
                  ? [DramaSection(title: 'HD Picks', items: res.items)]
                  : const [];
              _loadingSite = false;
            });
          } else {
            final secs = await DramaApi.instance
                .fetchProviderSections(p.key, force: true);
            if (!mounted) return;
            setState(() {
              _siteSections = secs;
              _loadingSite = false;
            });
          }
        }
      },
      child: ListView(
        controller: _homeScroll,
        cacheExtent: 500,
        padding: const EdgeInsets.only(bottom: 32 + kFloatingNavClearance),
        children: [
          FadeSlideIn(
            key: const ValueKey('drama-home-hero'),
            index: 0,
            child: _heroSlider(data.spotlight),
          ),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 12, 16, 2),
            child: MediaSwitcher(),
          ),
          const SizedBox(height: 10),
          FadeSlideIn(
            key: const ValueKey('drama-home-sites'),
            index: 1,
            child: _DramaSiteBar(
              selectedKey: _selectedProvider.key,
              providers: _providers,
              onSelect: (p) => unawaited(_selectProvider(p)),
              onOpenAll: () => unawaited(_openSitesSheet()),
            ),
          ),
          if (!_selectedProvider.isAll) ...[
            if (_loadingSite)
              FadeSlideIn(
                key: ValueKey(
                    'drama-home-site-loading-${_selectedProvider.key}'),
                index: 2,
                child: const SizedBox(
                    height: 420, child: DramaSkeletonGrid(count: 9)),
              )
            else if (_siteSections.isEmpty)
              FadeSlideIn(
                key: ValueKey('drama-home-site-empty-${_selectedProvider.key}'),
                index: 2,
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(vertical: 48, horizontal: 24),
                  child: Column(
                    children: [
                      const Icon(Icons.amp_stories_outlined,
                          size: 38, color: XcomixTheme.dimText),
                      const SizedBox(height: 8),
                      const Text(
                        'No series loaded in this collection yet.',
                        style: TextStyle(color: XcomixTheme.dimText),
                      ),
                      const SizedBox(height: 10),
                      PressScale(
                        child: OutlinedButton(
                          onPressed: () {
                            final p = _selectedProvider;
                            _selectedProvider = const DramaProvider(
                                key: '', label: '', kind: '');
                            unawaited(_selectProvider(p));
                          },
                          child: const Text('Retry'),
                        ),
                      ),
                    ],
                  ),
                ),
              )
            else
              for (var i = 0; i < _siteSections.length; i++)
                FadeSlideIn(
                  key: ValueKey(
                      'drama-home-site-${_selectedProvider.key}-${_siteSections[i].title}'),
                  index: 2 + i,
                  child: _rail(
                    _siteSections[i].title,
                    _siteSections[i].items,
                    onSeeAll:
                        _selectedProvider.isDramaBox ? widget.onGoBrowse : null,
                  ),
                ),
          ] else ...[
            FadeSlideIn(
              key: const ValueKey('drama-home-reels'),
              index: 2,
              child: _reelsBanner(
                  data.reels.isNotEmpty ? data.reels : data.trending),
            ),
            const SizedBox(height: 12),
            FadeSlideIn(
              key: const ValueKey('drama-home-tags'),
              index: 3,
              child: SizedBox(
                height: 38,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  itemCount: data.tags.take(14).length,
                  separatorBuilder: (_, __) => const SizedBox(width: 8),
                  itemBuilder: (_, i) {
                    final tag = data.tags[i];
                    return NeonPill(
                      label: tag,
                      onTap: () => _openTag(tag),
                    );
                  },
                ),
              ),
            ),
            FadeSlideIn(
              key: const ValueKey('drama-home-continue'),
              index: 4,
              child: _continueWatchingRail(),
            ),
            if (hdRail.isNotEmpty)
              FadeSlideIn(
                key: const ValueKey('drama-home-hd'),
                index: 5,
                child: _rail(
                  'HD Picks',
                  hdRail,
                  onSeeAll: () => unawaited(
                    _selectProvider(kFeaturedDramaProviders[1]),
                  ),
                ),
              ),
            FadeSlideIn(
              key: const ValueKey('drama-home-trending'),
              index: 6,
              child: _rail('Trending Now', trendingRail,
                  ranked: true, onSeeAll: widget.onGoBrowse),
            ),
            FadeSlideIn(
              key: const ValueKey('drama-home-hot'),
              index: 6,
              child: _rail('Hot Short Dramas', hotRail,
                  onSeeAll: widget.onGoBrowse),
            ),
            FadeSlideIn(
              key: const ValueKey('drama-home-latest'),
              index: 6,
              child: _rail('Latest Updates', latestRail,
                  onSeeAll: widget.onGoBrowse),
            ),
            FadeSlideIn(
              key: const ValueKey('drama-home-discover'),
              index: 6,
              child: _rail('Discover For You', discoverRail,
                  onSeeAll: () => _openReels(data.reels)),
            ),
          ],
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Tag Filtered Listing
// ---------------------------------------------------------------------------

class DramaTagScreen extends StatefulWidget {
  final String tag;
  const DramaTagScreen({super.key, required this.tag});

  @override
  State<DramaTagScreen> createState() => DramaTagScreenState();
}

class DramaTagScreenState extends State<DramaTagScreen> {
  final List<DramaItem> _items = [];
  bool _loading = true;
  bool _loadingMore = false;
  bool _hasMore = true;
  bool _failed = false;
  DramaSort _sort = DramaSort.trending;
  int _page = 1;
  final ScrollController _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    unawaited(_load(reset: true));
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_scroll.position.pixels >= _scroll.position.maxScrollExtent - 360) {
      unawaited(_load());
    }
  }

  Future<void> _load({bool reset = false}) async {
    if (!reset && (_loadingMore || !_hasMore)) return;
    if (reset) {
      _page = 1;
      setState(() => _loading = true);
    } else {
      setState(() => _loadingMore = true);
    }
    final res = await DramaApi.instance.fetchSeries(
      page: _page,
      limit: 24,
      sort: _sort.serverKey ?? 'hot',
      tag: widget.tag,
    );
    if (!mounted) return;
    setState(() {
      if (reset) _items.clear();
      final merged = dedupeDramaItems([..._items, ...res.items]);
      _items
        ..clear()
        ..addAll(merged);
      _failed = reset && res.items.isEmpty;
      _hasMore = res.hasMore;
      _page++;
      _loading = false;
      _loadingMore = false;
    });
  }

  List<DramaItem> get _visible => sortDramaItems(_items, _sort);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: XcomixTheme.background,
      appBar: AppBar(
        backgroundColor: Colors.black,
        title: Text(widget.tag),
      ),
      body: AuroraBackground(
        child: Column(
          children: [
            const SizedBox(height: 10),
            FadeSlideIn(
              index: 0,
              child: DramaSortBar(
                selected: _sort,
                onSelect: (sort) {
                  if (sort == _sort) return;
                  setState(() => _sort = sort);
                  if (sort.serverKey != null) unawaited(_load(reset: true));
                },
              ),
            ),
            const SizedBox(height: 8),
            Expanded(
              // Skeleton / empty / grid cross-fade; the grid keeps a
              // constant switcher key (its ScrollController must never
              // be attached twice) and replays its entrance via the
              // sort-keyed FadeSlideIn inside.
              child: DramaStateSwitcher(
                child: _loading
                    ? const DramaSkeletonGrid(key: ValueKey('tag-skeleton'))
                    : _items.isEmpty
                        ? DramaEmptyState(
                            key: const ValueKey('tag-empty'),
                            icon: _failed
                                ? Icons.wifi_off_rounded
                                : Icons.search_off_rounded,
                            title: _failed
                                ? 'Could not load dramas'
                                : 'Nothing here yet',
                            message: _failed
                                ? 'Check your connection and try again.'
                                : 'No dramas found for this category.',
                            actionLabel: 'Retry',
                            onAction: () => unawaited(_load(reset: true)),
                          )
                        : RefreshIndicator(
                            key: const ValueKey('tag-grid'),
                            color: XcomixTheme.crimson,
                            onRefresh: () => _load(reset: true),
                            child: FadeSlideIn(
                              key: ValueKey('tag-grid-$_sort'),
                              index: 0,
                              child: GridView.builder(
                                controller: _scroll,
                                cacheExtent: 600,
                                padding: const EdgeInsets.all(14),
                                gridDelegate:
                                    const SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: 3,
                                  mainAxisSpacing: 14,
                                  crossAxisSpacing: 10,
                                  childAspectRatio: 0.54,
                                ),
                                itemCount: _visible.length + 1,
                                itemBuilder: (_, i) {
                                  if (i == _visible.length) {
                                    return _gridFooter(
                                      loadingMore: _loadingMore,
                                      hasMore: _hasMore,
                                    );
                                  }
                                  final card = _DramaPosterCard(
                                    item: _visible[i],
                                    onTap: () => Navigator.of(context).push(
                                      MaterialPageRoute(
                                        builder: (_) => DramaDetailScreen(
                                            item: _visible[i]),
                                      ),
                                    ),
                                  );
                                  // Capped stagger: first screenful only,
                                  // transform/opacity, no per-item blur.
                                  return i < 12
                                      ? FadeSlideIn(index: i ~/ 3, child: card)
                                      : card;
                                },
                              ),
                            ),
                          ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

Widget _gridFooter({required bool loadingMore, required bool hasMore}) {
  return Center(
    child: loadingMore
        ? const SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(
              strokeWidth: 2.4,
              color: XcomixTheme.crimson,
            ),
          )
        : Text(
            hasMore ? '' : 'You are all caught up',
            style: const TextStyle(color: XcomixTheme.dimText, fontSize: 11),
          ),
  );
}

// ---------------------------------------------------------------------------
// Browse Screen — Sort + Real Tags + Infinite 3-col Poster Grid
// ---------------------------------------------------------------------------

class DramaBrowseScreen extends StatefulWidget {
  const DramaBrowseScreen({super.key});

  @override
  State<DramaBrowseScreen> createState() => _DramaBrowseScreenState();
}

class _DramaBrowseScreenState extends State<DramaBrowseScreen> {
  final List<DramaItem> _items = [];
  List<DramaProvider> _providers = kFeaturedDramaProviders;
  DramaProvider _selectedProvider = kFeaturedDramaProviders.first;
  List<DramaSection> _siteSections = const [];
  int _sectionIdx = 0;
  List<String> _tags = const [];
  DramaSort _sort = DramaSort.trending;
  String _tag = '';
  bool _failed = false;
  int _page = 1;
  bool _loading = true;
  bool _loadingMore = false;
  bool _hasMore = true;
  final ScrollController _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    TabScrollTop.register(1, _scroll);
    _scroll.addListener(_onScroll);
    unawaited(_init());
  }

  @override
  void dispose() {
    TabScrollTop.unregister(1, _scroll);
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _init() async {
    final results = await Future.wait<dynamic>([
      DramaApi.instance.fetchTags(limit: 24),
      DramaApi.instance.fetchAllProviders(),
    ]);
    if (!mounted) return;
    setState(() {
      _tags = results[0] as List<String>;
      final provs = results[1] as List<DramaProvider>;
      if (provs.isNotEmpty) _providers = provs;
    });
    await _load(reset: true);
  }

  void _onScroll() {
    if (!_selectedProvider.isAll && !_selectedProvider.isDramaBox) return;
    if (_scroll.position.pixels >= _scroll.position.maxScrollExtent - 380) {
      unawaited(_load());
    }
  }

  Future<void> _selectProvider(DramaProvider provider) async {
    if (provider.key == _selectedProvider.key) return;
    setState(() {
      _selectedProvider = provider;
      _sectionIdx = 0;
      _siteSections = const [];
    });
    await _load(reset: true);
  }

  Future<void> _openSitesSheet() async {
    final picked = await _showAllDramaSitesSheet(
      context,
      providers: _providers,
      selectedKey: _selectedProvider.key,
    );
    if (picked != null && mounted) {
      unawaited(_selectProvider(picked));
    }
  }

  Future<void> _load({bool reset = false}) async {
    if (!reset && (_loadingMore || !_hasMore)) return;
    if (reset) {
      _page = 1;
      setState(() => _loading = true);
    } else {
      setState(() => _loadingMore = true);
    }

    if (_selectedProvider.isDramaBox) {
      final res = await DramaApi.instance.fetchDramaboxCatalog(page: _page);
      if (!mounted || !_selectedProvider.isDramaBox) return;
      setState(() {
        if (reset) _items.clear();
        final merged = dedupeDramaItems([..._items, ...res.items]);
        _items
          ..clear()
          ..addAll(merged);
        _failed = reset && res.items.isEmpty;
        _hasMore = res.hasMore;
        _page++;
        _loading = false;
        _loadingMore = false;
      });
      return;
    }

    if (!_selectedProvider.isAll) {
      final key = _selectedProvider.key;
      final secs =
          await DramaApi.instance.fetchProviderSections(key, force: reset);
      if (!mounted || _selectedProvider.key != key) return;
      setState(() {
        _siteSections = secs;
        _sectionIdx = 0;
        _items
          ..clear()
          ..addAll(
              dedupeDramaItems(secs.isNotEmpty ? secs.first.items : const []));
        _failed = secs.isEmpty;
        _hasMore = false;
        _loading = false;
        _loadingMore = false;
      });
      return;
    }

    final res = await DramaApi.instance.fetchSeries(
      page: _page,
      limit: 24,
      sort: _sort.serverKey ?? 'hot',
      tag: _tag,
    );
    if (!mounted || !_selectedProvider.isAll) return;
    setState(() {
      if (reset) _items.clear();
      final merged = dedupeDramaItems([..._items, ...res.items]);
      _items
        ..clear()
        ..addAll(merged);
      _failed = reset && res.items.isEmpty;
      _hasMore = res.hasMore;
      _page++;
      _loading = false;
      _loadingMore = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final rawVisible = (!_selectedProvider.isAll &&
            !_selectedProvider.isDramaBox &&
            _siteSections.isNotEmpty)
        ? _siteSections[_sectionIdx.clamp(0, _siteSections.length - 1)].items
        : _items;
    final visibleItems = sortDramaItems(dedupeDramaItems(rawVisible), _sort);

    return Column(
      children: [
        FadeSlideIn(
          index: 0,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
            child: PressScale(
              child: InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const DramaSearchScreen()),
                ),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  decoration: BoxDecoration(
                    color: Colors.white.withOpacity(0.06),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: XcomixTheme.glassBorder),
                  ),
                  child: const Row(
                    children: [
                      Icon(Icons.search_rounded,
                          color: XcomixTheme.dimText, size: 20),
                      SizedBox(width: 10),
                      Text(
                        'Search short dramas…',
                        style: TextStyle(
                            color: XcomixTheme.dimText, fontSize: 13.5),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        FadeSlideIn(
          index: 1,
          child: _DramaSiteBar(
            selectedKey: _selectedProvider.key,
            providers: _providers,
            onSelect: (p) => unawaited(_selectProvider(p)),
            onOpenAll: () => unawaited(_openSitesSheet()),
          ),
        ),
        if (_selectedProvider.isAll) ...[
          const SizedBox(height: 8),
          FadeSlideIn(
            index: 2,
            child: DramaSortBar(
              selected: _sort,
              onSelect: (sort) {
                if (sort == _sort) return;
                setState(() => _sort = sort);
                if (sort.serverKey != null) unawaited(_load(reset: true));
              },
            ),
          ),
          const SizedBox(height: 6),
          if (_tags.isNotEmpty)
            FadeSlideIn(
              index: 3,
              child: SizedBox(
                height: 38,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  itemCount: _tags.length + 1,
                  separatorBuilder: (_, __) => const SizedBox(width: 7),
                  itemBuilder: (_, i) {
                    final isAll = i == 0;
                    final label = isAll ? 'All' : _tags[i - 1];
                    final selected = isAll ? _tag.isEmpty : _tag == label;
                    return NeonPill(
                      label: label,
                      selected: selected,
                      onTap: () {
                        final next = isAll ? '' : label;
                        if (_tag == next) return;
                        setState(() => _tag = next);
                        unawaited(_load(reset: true));
                      },
                    );
                  },
                ),
              ),
            ),
        ] else if (!_selectedProvider.isDramaBox &&
            _siteSections.length > 1) ...[
          const SizedBox(height: 8),
          FadeSlideIn(
            index: 2,
            child: SizedBox(
              height: 38,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                itemCount: _siteSections.length,
                separatorBuilder: (_, __) => const SizedBox(width: 7),
                itemBuilder: (_, i) {
                  return NeonPill(
                    label: dramaSafeSectionTitle(_siteSections[i].title),
                    selected: i == _sectionIdx,
                    onTap: () => setState(() => _sectionIdx = i),
                  );
                },
              ),
            ),
          ),
        ],
        const SizedBox(height: 8),
        Expanded(
          // Skeleton / empty / grid cross-fade; grid keeps a constant
          // switcher key (single ScrollController) and replays its
          // entrance via the filter-keyed FadeSlideIn inside.
          child: DramaStateSwitcher(
            child: _loading
                ? const DramaSkeletonGrid(key: ValueKey('browse-skeleton'))
                : visibleItems.isEmpty
                    ? DramaEmptyState(
                        key: const ValueKey('browse-empty'),
                        icon: _failed
                            ? Icons.wifi_off_rounded
                            : Icons.search_off_rounded,
                        title: _failed
                            ? 'Could not load dramas'
                            : 'No dramas found',
                        message: _failed
                            ? 'Check your connection and try again.'
                            : 'Try a different category or collection.',
                        actionLabel: 'Retry',
                        onAction: () => unawaited(_load(reset: true)),
                        secondaryLabel:
                            _tag.isNotEmpty ? 'Clear category' : null,
                        onSecondary: _tag.isNotEmpty
                            ? () {
                                setState(() => _tag = '');
                                unawaited(_load(reset: true));
                              }
                            : null,
                      )
                    : RefreshIndicator(
                        key: const ValueKey('browse-grid'),
                        color: XcomixTheme.crimson,
                        onRefresh: () => _load(reset: true),
                        child: FadeSlideIn(
                          key: ValueKey(
                              'browse-grid-${_selectedProvider.key}-$_sectionIdx-$_sort-$_tag'),
                          index: 0,
                          child: RepaintBoundary(
                            child: GridView.builder(
                              controller: _scroll,
                              cacheExtent: 600,
                              padding: const EdgeInsets.fromLTRB(
                                  14, 6, 14, 24 + kFloatingNavClearance),
                              gridDelegate:
                                  const SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: 3,
                                mainAxisSpacing: 14,
                                crossAxisSpacing: 10,
                                childAspectRatio: 0.54,
                              ),
                              itemCount: visibleItems.length + 1,
                              itemBuilder: (_, i) {
                                if (i == visibleItems.length) {
                                  return _gridFooter(
                                    loadingMore: _loadingMore,
                                    hasMore: _hasMore,
                                  );
                                }
                                final card = _DramaPosterCard(
                                  item: visibleItems[i],
                                  onTap: () => Navigator.of(context).push(
                                    MaterialPageRoute(
                                      builder: (_) => DramaDetailScreen(
                                          item: visibleItems[i]),
                                    ),
                                  ),
                                );
                                // Capped stagger: first screenful only.
                                return i < 12
                                    ? FadeSlideIn(index: i ~/ 3, child: card)
                                    : card;
                              },
                            ),
                          ),
                        ),
                      ),
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Search Screen — Debounced live search on 64,000+ ChartDrama catalog
// ---------------------------------------------------------------------------

class DramaSearchScreen extends StatefulWidget {
  const DramaSearchScreen({super.key});

  @override
  State<DramaSearchScreen> createState() => _DramaSearchScreenState();
}

class _DramaSearchScreenState extends State<DramaSearchScreen> {
  final TextEditingController _input = TextEditingController();
  Timer? _debounce;
  List<DramaItem> _results = const [];
  List<DramaItem> _trending = const [];
  List<String> _recent = const [];
  bool _searching = false;
  bool _searched = false;
  String _searchedQuery = '';
  DramaSort _sort = DramaSort.trending;

  @override
  void initState() {
    super.initState();
    unawaited(_loadRecent());
    unawaited(DramaApi.instance.fetchTrending().then((t) {
      if (mounted) setState(() => _trending = dedupeDramaItems(t));
    }));
  }

  Future<void> _loadRecent() async {
    final loaded = await RecentSearches.load(SearchMode.drama);
    if (mounted) setState(() => _recent = loaded);
  }

  Future<void> _saveRecent(String query) async {
    final updated = await RecentSearches.save(
      SearchMode.drama,
      query,
      current: _recent,
    );
    if (mounted) setState(() => _recent = updated);
  }

  void _clearRecent() {
    setState(() => _recent = const []);
    unawaited(RecentSearches.clear(SearchMode.drama));
  }

  void _clearSearch() {
    _debounce?.cancel();
    _input.clear();
    setState(() {
      _results = const [];
      _searching = false;
      _searched = false;
      _searchedQuery = '';
    });
  }

  void _submitSearch(String query) {
    _debounce?.cancel();
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      _clearSearch();
      return;
    }
    unawaited(_saveRecent(trimmed));
    unawaited(_runSearch(trimmed));
  }

  void _runSuggestion(String query) {
    _input.text = query;
    _input.selection =
        TextSelection.fromPosition(TextPosition(offset: query.length));
    _submitSearch(query);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _input.dispose();
    super.dispose();
  }

  void _onQueryChanged(String q) {
    _debounce?.cancel();
    final trimmed = q.trim();
    if (trimmed.isEmpty) {
      setState(() {
        _results = const [];
        _searching = false;
        _searched = false;
        _searchedQuery = '';
      });
      return;
    }
    _debounce = Timer(
      const Duration(milliseconds: 350),
      () => unawaited(_runSearch(trimmed, saveOnSuccess: true)),
    );
  }

  Future<void> _runSearch(String trimmed, {bool saveOnSuccess = false}) async {
    setState(() => _searching = true);
    final items = await DramaApi.instance.searchAll(trimmed);
    if (!mounted || _input.text.trim() != trimmed) return;
    final results = dedupeDramaItems(items);
    setState(() {
      _results = results;
      _searching = false;
      _searched = true;
      _searchedQuery = trimmed;
    });
    // Debounced searches save only once they succeed with results,
    // so partial prefixes never spam the recent list.
    if (saveOnSuccess && results.isNotEmpty) {
      unawaited(_saveRecent(trimmed));
    }
  }

  @override
  Widget build(BuildContext context) {
    final query = _input.text.trim();
    final showing = sortDramaItems(
      query.isEmpty ? _trending : _results,
      _sort,
    );
    // A typed query whose debounced search has not landed yet shows
    // the skeleton, never a flash of "no results".
    final pending = query.isNotEmpty && query != _searchedQuery;
    return Scaffold(
      backgroundColor: XcomixTheme.background,
      body: AuroraBackground(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SearchHeader(
              mode: SearchMode.drama,
              controller: _input,
              autofocus: true,
              onChanged: _onQueryChanged,
              onSubmitted: _submitSearch,
              onClear: _clearSearch,
            ),
            const SizedBox(height: 12),
            FadeSlideIn(
              index: 0,
              child: DramaSortBar(
                selected: _sort,
                onSelect: (sort) => setState(() => _sort = sort),
              ),
            ),
            const SizedBox(height: 8),
            Expanded(
              // Suggestions / skeleton / empty / results cross-fade;
              // results keep a constant switcher key and replay their
              // entrance via the query-keyed FadeSlideIn inside.
              child: DramaStateSwitcher(
                child: query.isEmpty
                    ? CustomScrollView(
                        key: const ValueKey('search-suggestions'),
                        slivers: [
                          SliverToBoxAdapter(
                            child: FadeSlideIn(
                              index: 1,
                              child: SearchSuggestions(
                                recent: _recent,
                                trending: SearchMode.drama.trending,
                                onTap: _runSuggestion,
                                onClearRecent: _clearRecent,
                                scrollable: false,
                              ),
                            ),
                          ),
                          if (showing.isNotEmpty) ...[
                            const SliverToBoxAdapter(
                              child: FadeSlideIn(
                                index: 2,
                                child: Padding(
                                  padding: EdgeInsets.fromLTRB(16, 20, 16, 4),
                                  child: Text(
                                    'Trending now',
                                    style: XcomixTheme.titleMedium,
                                  ),
                                ),
                              ),
                            ),
                            SliverPadding(
                              padding: kSearchGridPadding,
                              sliver: SliverGrid(
                                gridDelegate: kSearchGridDelegate,
                                delegate: SliverChildBuilderDelegate(
                                  (_, i) {
                                    final card = _DramaPosterCard(
                                      item: showing[i],
                                      onTap: () => Navigator.of(context).push(
                                        MaterialPageRoute(
                                          builder: (_) => DramaDetailScreen(
                                              item: showing[i]),
                                        ),
                                      ),
                                    );
                                    // Capped stagger, first screenful.
                                    return i < 12
                                        ? FadeSlideIn(
                                            index: i ~/ 3, child: card)
                                        : card;
                                  },
                                  childCount: showing.length,
                                ),
                              ),
                            ),
                          ],
                        ],
                      )
                    : _searching || pending
                        ? const SearchSkeletonGrid(
                            key: ValueKey('search-skeleton'))
                        : showing.isEmpty
                            ? SearchEmptyState(
                                key: const ValueKey('search-empty'),
                                title: 'No dramas found',
                                message: _searched
                                    ? 'Nothing matched "$query". Try fewer words.'
                                    : 'Searching…',
                                actionLabel: 'Clear search',
                                onAction: _clearSearch,
                              )
                            : FadeSlideIn(
                                key: ValueKey(
                                    'search-results-$_searchedQuery-$_sort'),
                                index: 0,
                                child: SearchResultsGrid(
                                  itemCount: showing.length,
                                  itemBuilder: (_, i) {
                                    final card = _DramaPosterCard(
                                      item: showing[i],
                                      onTap: () => Navigator.of(context).push(
                                        MaterialPageRoute(
                                          builder: (_) => DramaDetailScreen(
                                              item: showing[i]),
                                        ),
                                      ),
                                    );
                                    // Capped stagger, first screenful.
                                    return i < 12
                                        ? FadeSlideIn(
                                            index: i ~/ 3, child: card)
                                        : card;
                                  },
                                ),
                              ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Library Screen — Bookmarks (with status filter) & Watch History
// ---------------------------------------------------------------------------

class DramaLibraryScreen extends StatefulWidget {
  final VoidCallback onGoBrowse;
  const DramaLibraryScreen({super.key, required this.onGoBrowse});

  @override
  State<DramaLibraryScreen> createState() => _DramaLibraryScreenState();
}

class _DramaLibraryScreenState extends State<DramaLibraryScreen> {
  static int _lastTab = 0;
  int _tab = _lastTab; // 0 = bookmarks, 1 = history
  String _statusFilter = 'all';
  final _scroll = ScrollController();
  // History gets its own controller: bookmarks/history cross-fade via
  // AnimatedSwitcher, and one controller must never be attached to
  // two scroll views at once during that overlap.
  final _historyScroll = ScrollController();
  final _chipScroll = ScrollController();

  void _selectTab(int tab) => setState(() => _tab = _lastTab = tab);

  @override
  void initState() {
    super.initState();
    TabScrollTop.register(3, _scroll);
    TabScrollTop.register(3, _historyScroll);
    unawaited(DramaLibrary.instance.ensureLoaded());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final store = context.read<AppStore>();
      if (store.loggedIn) unawaited(store.refreshServerLibrary());
    });
  }

  @override
  void dispose() {
    TabScrollTop.unregister(3, _scroll);
    TabScrollTop.unregister(3, _historyScroll);
    _scroll.dispose();
    _historyScroll.dispose();
    _chipScroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AppStore>();
    return Column(
      children: [
        _accountCard(store),
        Expanded(
          child: RefreshIndicator(
            color: XcomixTheme.crimson,
            backgroundColor: XcomixTheme.panel,
            onRefresh: () async {
              if (store.loggedIn) {
                await store.refreshServerLibrary(force: true);
              } else {
                await DramaLibrary.instance.ensureLoaded();
              }
            },
            child: ListenableBuilder(
              listenable: DramaLibrary.instance,
              // Bookmarks <-> history cross-fade + rise, like the
              // shell tab transition.
              builder: (context, _) => DramaStateSwitcher(
                child: KeyedSubtree(
                  key: ValueKey('drama-library-tab-$_tab'),
                  child: _tab == 0 ? _bookmarks(context) : _history(context),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// Account header card, same design as anime/movies Library:
  /// identity + stat switcher tiles. Drama streams only, so the
  /// fourth tile switches media back to Manga — never a dead button.
  Widget _accountCard(AppStore store) {
    final loggedIn = store.loggedIn;
    final username =
        '${store.user?['username'] ?? store.user?['email'] ?? 'Your library'}';
    final email = '${store.user?['email'] ?? ''}';
    final initial = username.isNotEmpty ? username[0].toUpperCase() : '?';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
      child: Entrance(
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
                        backgroundColor: XcomixTheme.panel,
                        child: loggedIn
                            ? Text(initial,
                                style: const TextStyle(
                                    fontSize: 22,
                                    fontWeight: FontWeight.w800,
                                    color: XcomixTheme.crimson))
                            : const Icon(Icons.person_outline,
                                size: 28, color: XcomixTheme.dimText),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(loggedIn ? username : 'Browsing as guest',
                              style: XcomixTheme.titleMedium,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis),
                          const SizedBox(height: 2),
                          Text(
                            loggedIn
                                ? (email.isNotEmpty && email != username
                                    ? '$email · Synced'
                                    : 'Synced with your Omvera account')
                                : 'Sign in to sync across devices',
                            style: const TextStyle(
                                fontSize: 12, color: XcomixTheme.dimText),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                    if (!loggedIn)
                      SizedBox(
                        width: 104,
                        child: PressScale(
                          child: NeonButton(
                            label: 'Sign in',
                            onPressed: _showAuthSheet,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 14),
                ListenableBuilder(
                  listenable: DramaLibrary.instance,
                  builder: (context, _) {
                    final lib = DramaLibrary.instance;
                    return Row(
                      children: [
                        _statTile(Icons.bookmark,
                            '${lib.sortedWatchlist.length}', 'Bookmarks',
                            tab: 0),
                        const SizedBox(width: 10),
                        _statTile(Icons.history, '${lib.sortedHistory.length}',
                            'History',
                            tab: 1),
                        const SizedBox(width: 10),
                        _statTile(Icons.bar_chart_outlined,
                            '${lib.stats.episodesWatched}', 'Stats',
                            onTap: () => _showStatsSheet(context)),
                        const SizedBox(width: 10),
                        _statTile(Icons.auto_stories, 'Manga', 'Switch',
                            onTap: () => store.setMediaMode(MediaMode.manga),
                            modeTile: true),
                      ],
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _statTile(IconData icon, String value, String label,
      {int? tab, VoidCallback? onTap, bool modeTile = false}) {
    const accent = XcomixTheme.violet;
    final selected = tab != null && _tab == tab;
    final highlighted = selected || modeTile;
    return Expanded(
      child: PressScale(
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            key: ValueKey('drama-library-tab-$label'),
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
                            color: accent.withOpacity(0.35), blurRadius: 16)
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
      ),
    );
  }

  void _showStatsSheet(BuildContext context) {
    final st = DramaLibrary.instance.stats;
    Widget row(IconData icon, String label, int value) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 7),
          child: Row(
            children: [
              Icon(icon, size: 19, color: XcomixTheme.violet),
              const SizedBox(width: 12),
              Expanded(
                child: Text(label,
                    style: const TextStyle(
                        color: XcomixTheme.text,
                        fontSize: 14,
                        fontWeight: FontWeight.w600)),
              ),
              Text('$value',
                  style: const TextStyle(
                      color: XcomixTheme.text,
                      fontSize: 15,
                      fontWeight: FontWeight.w800)),
            ],
          ),
        );
    showModalBottomSheet(
      context: context,
      backgroundColor: XcomixTheme.background2,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Your short drama stats',
                  style: XcomixTheme.titleMedium),
              const SizedBox(height: 10),
              row(Icons.bookmark_outline, 'Bookmarked dramas', st.bookmarks),
              row(Icons.play_circle_outline, 'Watching', st.watching),
              row(Icons.schedule_outlined, 'Plan to Watch', st.plan),
              row(Icons.check_circle_outline, 'Completed', st.completed),
              row(Icons.remove_circle_outline, 'Dropped', st.dropped),
              row(Icons.history, 'Dramas in history', st.historySeries),
              row(Icons.movie_outlined, 'Episodes tracked', st.episodesWatched),
            ],
          ),
        ),
      ),
    );
  }

  void _showAuthSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: XcomixTheme.background2,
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

  Widget _emptyWithBrowse(IconData icon, String title, String detail,
      {ScrollController? controller}) {
    return ListView(
      controller: controller ?? _scroll,
      physics: const AlwaysScrollableScrollPhysics(),
      children: [
        FadeSlideIn(
          index: 1,
          child: Padding(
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
                    border:
                        Border.all(color: XcomixTheme.violet.withOpacity(0.4)),
                  ),
                  child: Icon(icon, size: 30, color: XcomixTheme.violet),
                ),
                const SizedBox(height: 14),
                Text(
                  title,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: XcomixTheme.text,
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  detail,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: XcomixTheme.dimText,
                    fontSize: 13,
                    height: 1.4,
                  ),
                ),
              ],
            ),
          ),
        ),
        Center(
          child: PressScale(
            child: FilledButton.icon(
              onPressed: widget.onGoBrowse,
              icon: const Icon(Icons.grid_view, size: 16),
              label: const Text('Browse dramas'),
              style: FilledButton.styleFrom(
                backgroundColor: XcomixTheme.violet,
                foregroundColor: const Color(0xFF0B0D1A),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _sectionHeader(String title) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Text(title, style: XcomixTheme.titleMedium),
      );

  Widget _statusFilterRow(DramaLibrary lib) {
    int countFor(String status) => status == 'all'
        ? lib.sortedWatchlist.length
        : lib.watchlistByStatus(status).length;
    final filters = <(String, String)>[
      ('all', 'All'),
      for (final s in kDramaWatchStatuses) (s, dramaStatusLabel(s)),
    ];
    return SizedBox(
      height: 44,
      child: ListView.separated(
        key: const ValueKey('drama-library-status-chip-slider'),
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

  Widget _bookmarks(BuildContext context) {
    final lib = DramaLibrary.instance;
    final entries = lib.sortedWatchlist;
    if (entries.isEmpty) {
      return _emptyWithBrowse(
        Icons.bookmark_outline,
        'No bookmarks yet',
        'Save short dramas with a watch status — Watching, Plan to Watch, '
            'Completed or Dropped — and they will live here, separate '
            'from anime, movies, manga and novels.',
      );
    }
    final filtered =
        _statusFilter == 'all' ? entries : lib.watchlistByStatus(_statusFilter);
    return CustomScrollView(
      controller: _scroll,
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        SliverToBoxAdapter(
          child: FadeSlideIn(
            index: 1,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
              child: Row(
                children: [
                  Expanded(
                      child: _sectionHeader('Bookmarks · ${entries.length}')),
                  TextButton(
                    onPressed: () => unawaited(_confirmClearBookmarks(lib)),
                    child: const Text('Clear all'),
                  ),
                ],
              ),
            ),
          ),
        ),
        SliverToBoxAdapter(
          child: FadeSlideIn(index: 2, child: _statusFilterRow(lib)),
        ),
        if (filtered.isEmpty)
          SliverFillRemaining(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(32, 24, 32, 32),
                child: Text(
                  'No ${dramaStatusLabel(_statusFilter)} titles yet.\n'
                  'Titles you mark as ${dramaStatusLabel(_statusFilter)} '
                  'will appear here.',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      fontSize: 13, color: XcomixTheme.dimText, height: 1.4),
                ),
              ),
            ),
          )
        else
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
            sliver: SliverGrid(
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3,
                mainAxisSpacing: 14,
                crossAxisSpacing: 10,
                childAspectRatio: 0.50,
              ),
              delegate: SliverChildBuilderDelegate(
                (context, i) {
                  final item = filtered[i];
                  final key = item.slug.isNotEmpty ? item.slug : item.id;
                  final tile = Stack(
                    children: [
                      GestureDetector(
                        onLongPress: () =>
                            unawaited(_pickStatus(item, lib.statusOf(key))),
                        child: _DramaPosterCard(
                          item: item,
                          width: double.infinity,
                          onTap: () => Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => DramaDetailScreen(item: item),
                            ),
                          ),
                        ),
                      ),
                      Positioned(
                        top: 4,
                        right: 4,
                        child: InkWell(
                          onTap: () async {
                            await lib.removeBookmark(key);
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                      content:
                                          Text('Removed from your bookmarks')));
                            }
                          },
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
                  );
                  // Capped stagger, first screenful; keyed by item +
                  // filter so switching status replays the entrance.
                  return i < 12
                      ? FadeSlideIn(
                          key: ValueKey('bookmark-$_statusFilter-$key'),
                          index: i ~/ 3,
                          child: tile,
                        )
                      : tile;
                },
                childCount: filtered.length,
              ),
            ),
          ),
        const SliverToBoxAdapter(
            child: SizedBox(height: kFloatingNavClearance)),
      ],
    );
  }

  Future<void> _pickStatus(DramaItem item, String current) async {
    final lib = DramaLibrary.instance;
    final picked = await showModalBottomSheet<String>(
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
                item.title,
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
              for (final s in kDramaWatchStatuses)
                ListTile(
                  leading: Icon(
                    Icons.bookmark_outline,
                    color:
                        s == current ? XcomixTheme.violet : XcomixTheme.dimText,
                  ),
                  title: Text(
                    dramaStatusLabel(s),
                    style: const TextStyle(
                      color: XcomixTheme.text,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  trailing: s == current
                      ? const Icon(Icons.check, color: XcomixTheme.violet)
                      : null,
                  onTap: () => Navigator.pop(ctx, s),
                ),
              ListTile(
                leading: const Icon(Icons.bookmark_remove_outlined,
                    color: XcomixTheme.crimson),
                title: const Text(
                  'Remove from bookmarks',
                  style: TextStyle(
                    color: XcomixTheme.crimson,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                onTap: () => Navigator.pop(ctx, 'remove'),
              ),
            ],
          ),
        ),
      ),
    );
    if (picked == null || !mounted) return;
    if (picked == 'remove') {
      await lib.removeBookmark(item.slug.isNotEmpty ? item.slug : item.id);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Removed from your bookmarks')),
        );
      }
      return;
    }
    await lib.setStatus(item, picked);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Moved to ${dramaStatusLabel(picked)}')),
      );
    }
  }

  Widget _history(BuildContext context) {
    final lib = DramaLibrary.instance;
    final history = lib.sortedHistory;
    if (history.isEmpty) {
      return _emptyWithBrowse(
        Icons.history,
        'No watch history yet',
        'Short dramas you start watching will appear here with your latest '
            'episode, ready to resume.',
        controller: _historyScroll,
      );
    }
    return ListView(
      controller: _historyScroll,
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24 + kFloatingNavClearance),
      children: [
        FadeSlideIn(
          index: 1,
          child: Row(
            children: [
              Expanded(child: _sectionHeader('History · ${history.length}')),
              TextButton(
                onPressed: () => unawaited(_confirmClearHistory(lib)),
                child: const Text('Clear all'),
              ),
            ],
          ),
        ),
        for (var i = 0; i < history.length; i++)
          _historyRow(history[i], lib, i),
      ],
    );
  }

  Widget _historyRow(DramaHistoryEntry entry, DramaLibrary lib, int i) {
    final row = Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Dismissible(
        key: ValueKey(
            'drama-history-${entry.item.slug.isNotEmpty ? entry.item.slug : entry.item.id}'),
        direction: DismissDirection.endToStart,
        onDismissed: (_) => unawaited(lib.removeHistory(
            entry.item.slug.isNotEmpty ? entry.item.slug : entry.item.id)),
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
        child: PressScale(
          child: GlassPanel(
            radius: 20,
            padding: const EdgeInsets.all(12),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => DramaReelPlayerScreen(
                  item: entry.item,
                  initialEpisode: entry.episode,
                ),
              ),
            ),
            child: Row(
              children: [
                Container(
                  decoration: BoxDecoration(
                    border: Border.all(color: Colors.white.withOpacity(0.10)),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(11),
                    child: SizedBox(
                      width: 54,
                      height: 81,
                      child:
                          DramaPosterImage(item: entry.item, cacheWidth: 160),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(entry.item.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 14.5,
                              height: 1.25,
                              color: XcomixTheme.titleText)),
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
                              color: XcomixTheme.crimson,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              entry.positionSec > 5
                                  ? 'RESUME ${entry.epBadge} · ${dramaFmtDuration(entry.positionSec)}'
                                  : 'LAST WATCHED ${entry.epBadge}',
                              style: const TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 0.5,
                                  color: Colors.white),
                            ),
                          ),
                          if (lib.isBookmarked(entry.item.slug.isNotEmpty
                              ? entry.item.slug
                              : entry.item.id))
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 7, vertical: 3),
                              decoration: BoxDecoration(
                                color: XcomixTheme.violet.withOpacity(0.16),
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(
                                    color: XcomixTheme.violet.withOpacity(0.5)),
                              ),
                              child: Text(
                                dramaStatusLabel(lib.statusOf(
                                    entry.item.slug.isNotEmpty
                                        ? entry.item.slug
                                        : entry.item.id)),
                                style: const TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: 0.5,
                                    color: XcomixTheme.violet),
                              ),
                            ),
                        ],
                      ),
                      if (entry.durationSec > 0) ...[
                        const SizedBox(height: 8),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(99),
                          child: LinearProgressIndicator(
                            value: (entry.positionSec / entry.durationSec)
                                .clamp(0.0, 1.0),
                            minHeight: 3,
                            backgroundColor: Colors.white12,
                            color: XcomixTheme.crimson,
                          ),
                        ),
                      ],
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
                        color: XcomixTheme.crimson,
                        boxShadow: [
                          BoxShadow(
                            color: XcomixTheme.crimson.withOpacity(0.4),
                            blurRadius: 12,
                          ),
                        ],
                      ),
                      child: const Icon(Icons.play_arrow,
                          size: 20, color: Colors.white),
                    ),
                    IconButton(
                      tooltip: 'Remove from history',
                      visualDensity: VisualDensity.compact,
                      onPressed: () {
                        unawaited(lib.removeHistory(entry.item.slug.isNotEmpty
                            ? entry.item.slug
                            : entry.item.id));
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: const Text('Removed from history'),
                            action: SnackBarAction(
                              label: 'Undo',
                              onPressed: () =>
                                  unawaited(lib.restoreHistory(entry)),
                            ),
                          ),
                        );
                      },
                      icon: const Icon(Icons.delete_outline,
                          size: 19, color: XcomixTheme.dimText),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    // Capped stagger: first rows rise in, the rest are plain so a
    // long history never spawns hundreds of animation controllers.
    return i < 8 ? FadeSlideIn(index: i, child: row) : row;
  }

  Future<void> _confirmClearHistory(DramaLibrary lib) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: XcomixTheme.background2,
        title: const Text('Clear watch history?'),
        content: const Text(
            'This removes every title from your short drama history. Bookmarks stay.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Clear'),
          ),
        ],
      ),
    );
    if (ok == true) await lib.clearHistory();
  }

  Future<void> _confirmClearBookmarks(DramaLibrary lib) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: XcomixTheme.background2,
        title: const Text('Clear bookmarks?'),
        content: const Text(
            'This removes every bookmarked short drama and its watch status. History stays.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Clear'),
          ),
        ],
      ),
    );
    if (ok == true) await lib.clearWatchlist();
  }
}
