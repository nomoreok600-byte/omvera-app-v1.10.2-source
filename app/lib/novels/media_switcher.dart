// Media switcher, canonical order (v1.10.2, user): Anime |
// Movies | Drama | Manga | Novels — the same order everywhere
// (guide, search, settings, library). Five compact boxes side by
// side, tap one and the whole app switches instantly. Selected
// box is clearly highlighted. Only Manga has an 18+ mode.
// Compact by user request (2026-12-14): a slim segmented control
// (~60dp tall), icon over label, one unit inside a glass track.
// Each box is Expanded with an ellipsized, scale-clamped label,
// so five boxes never overflow on small screens / large fonts.
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../fx.dart';
import '../store.dart';
import '../theme.dart';

/// The switcher entries in canonical order. Driven by this list
/// (not hand-written boxes) so the order has exactly one source.
const List<(MediaMode, IconData, String)> kMediaSwitcherOrder = [
  (MediaMode.anime, Icons.play_circle_outline, 'Anime'),
  (MediaMode.movies, Icons.movie_outlined, 'Movies'),
  (MediaMode.drama, Icons.amp_stories_rounded, 'Drama'),
  (MediaMode.manga, Icons.auto_stories, 'Manga'),
  (MediaMode.novels, Icons.menu_book, 'Novels'),
];

class MediaSwitcher extends StatelessWidget {
  const MediaSwitcher({super.key});

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AppStore>();
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.04),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: XcomixTheme.glassBorder),
      ),
      child: Row(
        children: [
          for (var i = 0; i < kMediaSwitcherOrder.length; i++) ...[
            if (i > 0) const SizedBox(width: 4),
            Expanded(
              child: _box(
                context,
                key: ValueKey(
                    'media-switcher-${kMediaSwitcherOrder[i].$1.name}'),
                icon: kMediaSwitcherOrder[i].$2,
                label: kMediaSwitcherOrder[i].$3,
                selected: store.media == kMediaSwitcherOrder[i].$1,
                onTap: () => store.setMediaMode(kMediaSwitcherOrder[i].$1),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _box(
    BuildContext context, {
    Key? key,
    required IconData icon,
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final store = context.watch<AppStore>();
    final accent = store.media == MediaMode.manga
        ? XcomixTheme.modePrimary(store.adult)
        : XcomixTheme.violet;
    return PressScale(
      key: key,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 240),
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 8),
          decoration: BoxDecoration(
            color: selected ? accent.withOpacity(0.18) : Colors.transparent,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: selected ? accent : Colors.transparent,
              width: 1.4,
            ),
            boxShadow: selected
                ? [
                    BoxShadow(
                      color: accent.withOpacity(0.30),
                      blurRadius: 12,
                      spreadRadius: 0,
                    ),
                  ]
                : null,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon,
                  size: 19, color: selected ? accent : XcomixTheme.dimText),
              const SizedBox(height: 3),
              Text(label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textScaler: MediaQuery.textScalerOf(context)
                      .clamp(maxScaleFactor: 1.1),
                  style: TextStyle(
                    color: selected ? XcomixTheme.text : XcomixTheme.dimText,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w800,
                  )),
              const SizedBox(height: 4),
              AnimatedContainer(
                duration: const Duration(milliseconds: 240),
                width: selected ? 20 : 6,
                height: 3,
                decoration: BoxDecoration(
                  color:
                      selected ? accent : XcomixTheme.dimText.withOpacity(0.35),
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
