// Unified search UI shared by Manga/Novels, Anime, Movies & TV and
// Drama search: one frosted-glass crimson/violet header, per-mode
// recent searches (SharedPreferences), trending suggestion chips,
// skeleton loading grid, error/empty states and one results-grid
// geometry. Each screen keeps its own search logic/endpoints/filters;
// only the chrome and states live here.
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fx.dart';
import 'theme.dart';

/// The five searchable modes, canonical order (v1.10.2): Anime,
/// Movies, Drama, Manga, Novels — same as MediaMode. Manga and
/// Novels share a screen but keep separate titles, placeholders,
/// recents and trending chips. Recent-search keys use the mode
/// NAME, so reordering never mixes saved searches between modes.
enum SearchMode { anime, movies, drama, manga, novels }

extension SearchModeUi on SearchMode {
  String get title => switch (this) {
        SearchMode.anime => 'Search Anime',
        SearchMode.movies => 'Search Movies & TV',
        SearchMode.drama => 'Search Drama',
        SearchMode.manga => 'Search Manga',
        SearchMode.novels => 'Search Novels',
      };

  String get placeholder => switch (this) {
        SearchMode.anime => 'Search anime…',
        SearchMode.movies => 'Search movies & TV shows…',
        SearchMode.drama => 'Search short dramas…',
        SearchMode.manga => 'Search manga title or author…',
        SearchMode.novels => 'Search novel title or author…',
      };

  /// SharedPreferences key for this mode's recent searches. Movies
  /// keeps its pre-existing key so saved history survives the refactor.
  String get recentKey => switch (this) {
        SearchMode.movies => 'xcomix_movie_recent_searches_v1',
        _ => 'xcomix_recent_searches_${name}_v1',
      };

  /// Popular starting points shown before the user types. Plain titles
  /// (or title words for drama) so a tap runs a real search.
  List<String> get trending => switch (this) {
        SearchMode.anime => const [
            'Frieren',
            'Jujutsu Kaisen',
            'One Piece',
            'Solo Leveling',
            'Attack on Titan',
            'Demon Slayer',
          ],
        SearchMode.movies => const [
            'Avengers',
            'Breaking Bad',
            'Interstellar',
            'Dune',
            'Stranger Things',
            'Inception',
          ],
        SearchMode.drama => const [
            'Billionaire CEO',
            'Revenge',
            'Secret Marriage',
            'Alpha',
            'Divorce',
            'Pregnant',
          ],
        SearchMode.manga => const [
            'Solo Leveling',
            'One Piece',
            'Jujutsu Kaisen',
            'Tower of God',
            'Chainsaw Man',
            'Berserk',
          ],
        SearchMode.novels => const [
            'Omniscient Reader',
            'Shadow Slave',
            'Lord of the Mysteries',
            'Solo Leveling',
            'Reverend Insanity',
            'The Beginning After The End',
          ],
      };
}

/// One results-grid geometry for every search screen (skeleton,
/// results and the manga grid all use these).
const EdgeInsets kSearchGridPadding = EdgeInsets.fromLTRB(16, 12, 16, 32);
const double kSearchGridAspectRatio = 0.50;
const SliverGridDelegateWithFixedCrossAxisCount kSearchGridDelegate =
    SliverGridDelegateWithFixedCrossAxisCount(
  crossAxisCount: 3,
  mainAxisSpacing: 12,
  crossAxisSpacing: 10,
  childAspectRatio: kSearchGridAspectRatio,
);

/// Per-mode recent searches persisted in SharedPreferences.
///
/// Saves are deliberately conservative: queries shorter than 2
/// characters are ignored, duplicates (case-insensitive) move to the
/// front instead of repeating, and the list is capped. Callers save on
/// submit / chip tap, and on a successful debounced search only when
/// it produced results, so typing never spams the list with prefixes.
class RecentSearches {
  static const int maxEntries = 10;
  static const int minLength = 2;

  static String _clean(String query) =>
      query.trim().replaceAll(RegExp(r'\s+'), ' ');

  static Future<List<String>> load(SearchMode mode) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getStringList(mode.recentKey) ?? const <String>[];
      final seen = <String>{};
      return [
        for (final entry in saved)
          if (_clean(entry).length >= minLength &&
              seen.add(_clean(entry).toLowerCase()))
            _clean(entry),
      ].take(maxEntries).toList(growable: false);
    } catch (_) {
      return const [];
    }
  }

  /// Records [query] at the front and returns the updated list (the
  /// unchanged [current] list when the query is too short to keep).
  static Future<List<String>> save(
    SearchMode mode,
    String query, {
    List<String> current = const [],
  }) async {
    final cleaned = _clean(query);
    if (cleaned.length < minLength) return current;
    final next = <String>[
      cleaned,
      ...current.where((e) => e.toLowerCase() != cleaned.toLowerCase()),
    ].take(maxEntries).toList(growable: false);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(mode.recentKey, next);
    } catch (_) {
      // Persistence is best-effort; the in-memory list still updates.
    }
    return next;
  }

  static Future<void> clear(SearchMode mode) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(mode.recentKey);
    } catch (_) {
      // Best-effort, as above.
    }
  }
}

/// Frosted-glass crimson/violet search header: back button, mode
/// title, optional trailing action (e.g. the anime filter button) and
/// a glass field with a clear button and a focus glow.
class SearchHeader extends StatefulWidget {
  final SearchMode mode;
  final TextEditingController controller;
  final FocusNode? focusNode;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;

  /// Called when the clear (×) button is tapped. The screen clears its
  /// controller/results here; when null the header clears the field
  /// and reports '' through [onChanged].
  final VoidCallback? onClear;
  final VoidCallback? onBack;
  final Widget? trailing;
  final bool autofocus;

  const SearchHeader({
    super.key,
    required this.mode,
    required this.controller,
    this.focusNode,
    this.onChanged,
    this.onSubmitted,
    this.onClear,
    this.onBack,
    this.trailing,
    this.autofocus = false,
  });

  @override
  State<SearchHeader> createState() => _SearchHeaderState();
}

class _SearchHeaderState extends State<SearchHeader> {
  FocusNode? _ownFocusNode;
  bool _focused = false;

  FocusNode get _focusNode =>
      widget.focusNode ?? (_ownFocusNode ??= FocusNode());

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_onFocusChanged);
    _focused = _focusNode.hasFocus;
  }

  @override
  void didUpdateWidget(SearchHeader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusNode != widget.focusNode) {
      (oldWidget.focusNode ?? _ownFocusNode)?.removeListener(_onFocusChanged);
      _focusNode.addListener(_onFocusChanged);
      _focused = _focusNode.hasFocus;
    }
  }

  void _onFocusChanged() {
    if (mounted && _focused != _focusNode.hasFocus) {
      setState(() => _focused = _focusNode.hasFocus);
    }
  }

  @override
  void dispose() {
    (widget.focusNode ?? _ownFocusNode)?.removeListener(_onFocusChanged);
    _ownFocusNode?.dispose();
    super.dispose();
  }

  void _clear() {
    if (widget.onClear != null) {
      widget.onClear!();
    } else {
      widget.controller.clear();
      widget.onChanged?.call('');
    }
    _focusNode.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    return ClipRect(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
        child: Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                XcomixTheme.crimson.withOpacity(0.30),
                XcomixTheme.violet.withOpacity(0.26),
                XcomixTheme.background2.withOpacity(0.72),
              ],
            ),
            border: Border(
              bottom: BorderSide(
                color: XcomixTheme.crimson.withOpacity(0.28),
              ),
            ),
          ),
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 6, 16, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      IconButton(
                        tooltip: 'Back',
                        icon: const Icon(Icons.arrow_back_rounded,
                            color: XcomixTheme.text),
                        onPressed: widget.onBack ??
                            () => Navigator.of(context).maybePop(),
                      ),
                      Expanded(
                        child: Text(
                          widget.mode.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textScaler: MediaQuery.textScalerOf(context)
                              .clamp(maxScaleFactor: 1.15),
                          style: XcomixTheme.displayMedium,
                        ),
                      ),
                      if (widget.trailing != null) widget.trailing!,
                    ],
                  ),
                  const SizedBox(height: 8),
                  Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 200),
                      curve: Curves.easeOut,
                      decoration: BoxDecoration(
                        color: Colors.black.withOpacity(0.32),
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(
                          color: _focused
                              ? XcomixTheme.crimson
                              : Colors.white.withOpacity(0.16),
                          width: 1.5,
                        ),
                        boxShadow: _focused
                            ? [
                                BoxShadow(
                                  color: XcomixTheme.crimson.withOpacity(0.38),
                                  blurRadius: 24,
                                ),
                                BoxShadow(
                                  color: XcomixTheme.violet.withOpacity(0.30),
                                  blurRadius: 32,
                                  offset: const Offset(0, 6),
                                ),
                              ]
                            : null,
                      ),
                      child: Row(
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(left: 14),
                            child: Icon(
                              Icons.search_rounded,
                              color: _focused
                                  ? XcomixTheme.crimson
                                  : XcomixTheme.dimText,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: TextField(
                              controller: widget.controller,
                              focusNode: _focusNode,
                              autofocus: widget.autofocus,
                              textInputAction: TextInputAction.search,
                              style: const TextStyle(
                                color: XcomixTheme.text,
                                fontSize: 16,
                              ),
                              cursorColor: XcomixTheme.crimson,
                              decoration: InputDecoration(
                                hintText: widget.mode.placeholder,
                                hintStyle: const TextStyle(
                                  color: XcomixTheme.dimText,
                                  fontSize: 15,
                                ),
                                filled: false,
                                border: InputBorder.none,
                                enabledBorder: InputBorder.none,
                                focusedBorder: InputBorder.none,
                                contentPadding:
                                    const EdgeInsets.symmetric(vertical: 15),
                              ),
                              onChanged: widget.onChanged,
                              onSubmitted: widget.onSubmitted,
                            ),
                          ),
                          ValueListenableBuilder<TextEditingValue>(
                            valueListenable: widget.controller,
                            builder: (_, value, __) {
                              if (value.text.isEmpty) {
                                return const SizedBox(width: 12);
                              }
                              return IconButton(
                                tooltip: 'Clear search',
                                icon: const Icon(Icons.clear_rounded,
                                    color: XcomixTheme.dimText),
                                onPressed: _clear,
                              );
                            },
                          ),
                        ],
                      ),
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
}

/// Recent + trending suggestion chips shown before a search runs.
/// Tapping a chip runs that search (the caller wires [onTap]).
class SearchSuggestions extends StatelessWidget {
  final List<String> recent;
  final List<String> trending;
  final ValueChanged<String> onTap;
  final VoidCallback? onClearRecent;

  /// Optional one-line hint above the chips (e.g. minimum query length).
  final String? hint;

  /// When false, renders as a plain column so it can sit above other
  /// content (e.g. the drama trending grid) inside a scroll view.
  final bool scrollable;

  const SearchSuggestions({
    super.key,
    required this.recent,
    required this.trending,
    required this.onTap,
    this.onClearRecent,
    this.hint,
    this.scrollable = true,
  });

  Widget _sectionTitle(String title, {Widget? action}) {
    return Row(
      children: [
        Container(
          width: 4,
          height: 18,
          decoration: BoxDecoration(
            color: XcomixTheme.crimson,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(child: Text(title, style: XcomixTheme.titleMedium)),
        if (action != null) action,
      ],
    );
  }

  Widget _chip(String label, IconData icon, Color accent) {
    return InkWell(
      onTap: () => onTap(label),
      borderRadius: BorderRadius.circular(999),
      child: Container(
        constraints: const BoxConstraints(maxWidth: 240),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: Colors.white.withOpacity(0.06),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: accent.withOpacity(0.38)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 15, color: accent),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: XcomixTheme.text,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // A trending chip that is already a recent search shows once.
    final recentKeys = recent.map((e) => e.toLowerCase()).toSet();
    final trendingChips = trending
        .where((e) => !recentKeys.contains(e.toLowerCase()))
        .toList(growable: false);
    final children = <Widget>[
      if (hint != null && hint!.isNotEmpty) ...[
        Text(
          hint!,
          style: const TextStyle(color: XcomixTheme.dimText, fontSize: 12.5),
        ),
        const SizedBox(height: 18),
      ],
      if (recent.isNotEmpty) ...[
        _sectionTitle(
          'Recent searches',
          action: onClearRecent == null
              ? null
              : TextButton(
                  onPressed: onClearRecent,
                  child: const Text('Clear'),
                ),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final entry in recent)
              _chip(entry, Icons.history_rounded, XcomixTheme.violet),
          ],
        ),
        const SizedBox(height: 24),
      ],
      if (trendingChips.isNotEmpty) ...[
        _sectionTitle('Trending searches'),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final entry in trendingChips)
              _chip(entry, Icons.trending_up_rounded, XcomixTheme.crimson),
          ],
        ),
      ],
    ];
    if (recent.isEmpty &&
        trendingChips.isEmpty &&
        (hint == null || hint!.isEmpty)) {
      return const SizedBox.shrink();
    }
    if (!scrollable) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: children,
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
      children: children,
    );
  }
}

/// Skeleton poster grid shown while a search loads, in the same
/// geometry as the results grid so nothing jumps when results land.
class SearchSkeletonGrid extends StatelessWidget {
  final int count;
  const SearchSkeletonGrid({super.key, this.count = 12});

  @override
  Widget build(BuildContext context) {
    return GridView.builder(
      physics: const NeverScrollableScrollPhysics(),
      padding: kSearchGridPadding,
      gridDelegate: kSearchGridDelegate,
      itemCount: count,
      itemBuilder: (_, __) => const Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: ShimmerBox(radius: 14)),
          SizedBox(height: 8),
          ShimmerBox(width: double.infinity, height: 12, radius: 5),
          SizedBox(height: 6),
          ShimmerBox(width: 64, height: 10, radius: 5),
        ],
      ),
    );
  }
}

/// Results grid with the shared search geometry.
class SearchResultsGrid extends StatelessWidget {
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final ScrollController? controller;
  final bool trailingShimmer;

  const SearchResultsGrid({
    super.key,
    required this.itemCount,
    required this.itemBuilder,
    this.controller,
    this.trailingShimmer = false,
  });

  @override
  Widget build(BuildContext context) {
    return GridView.builder(
      controller: controller,
      cacheExtent: 600,
      padding: kSearchGridPadding,
      gridDelegate: kSearchGridDelegate,
      itemCount: itemCount + (trailingShimmer ? 1 : 0),
      itemBuilder: (context, i) {
        if (i >= itemCount) return const ShimmerCard();
        return itemBuilder(context, i);
      },
    );
  }
}

/// Shared error / empty state for search: never a dead end, always an
/// action (Retry for errors, Clear search for no results).
class SearchEmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String message;
  final bool isError;
  final String? actionLabel;
  final VoidCallback? onAction;
  final String? secondaryLabel;
  final VoidCallback? onSecondary;

  const SearchEmptyState({
    super.key,
    this.icon = Icons.search_off_rounded,
    required this.title,
    this.message = '',
    this.isError = false,
    this.actionLabel,
    this.onAction,
    this.secondaryLabel,
    this.onSecondary,
  });

  @override
  Widget build(BuildContext context) {
    final accent = isError ? XcomixTheme.crimson : XcomixTheme.violet;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 72,
              height: 72,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: accent.withOpacity(0.12),
                border: Border.all(color: accent.withOpacity(0.38)),
              ),
              child: Icon(icon, size: 32, color: accent),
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
              FilledButton.icon(
                onPressed: onAction,
                style: FilledButton.styleFrom(
                  backgroundColor: XcomixTheme.crimson,
                  foregroundColor: Colors.white,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 20, vertical: 11),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                icon: Icon(
                  isError ? Icons.refresh_rounded : Icons.clear_rounded,
                  size: 18,
                ),
                label: Text(
                  actionLabel!,
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
              ),
            ],
            if (secondaryLabel != null && onSecondary != null) ...[
              const SizedBox(height: 8),
              TextButton(
                onPressed: onSecondary,
                child: Text(
                  secondaryLabel!,
                  style: const TextStyle(color: XcomixTheme.cyan),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
