import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'api.dart';
import 'fx.dart';
import 'image_scraper.dart';
import 'models.dart';
import 'screens/forgot_password.dart';
import 'store.dart';
import 'theme.dart';

/// Grid card for a manga: cover, title, chapter/status meta.
class MangaCard extends StatelessWidget {
  final Manga manga;
  final VoidCallback onTap;

  /// Hero tag override (v1.7.3): Home shows the same title in several
  /// sections (Latest, Popular, Complete, Romance), and every card used
  /// to share the tag 'cover-<id>' — two heroes with the same tag in one
  /// route subtree throw the moment ANY route is pushed from Home
  /// (the v1.7.3 mode-switch loading screen was the first push in that
  /// flow). Callers that can repeat a title pass a section-scoped tag;
  /// everyone else keeps the default 'cover-<id>'.
  final String? heroTag;

  const MangaCard(
      {super.key, required this.manga, required this.onTap, this.heroTag});

  @override
  Widget build(BuildContext context) {
    // RepaintBoundary (v1.8.5): a card's cover/ripple repaint never
    // repaints neighbouring cards while scrolling.
    return RepaintBoundary(
      // Press scale feedback (v1.8.7 premium motion).
      child: PressScale(
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Hero(
                  tag: heroTag ?? 'cover-${manga.id}',
                  // Solid hairline frame (v1.4.1: the gradient border
                  // around every card was the same rainbow chrome).
                  child: DecoratedBox(
                    position: DecorationPosition.foreground,
                    decoration: BoxDecoration(
                      border: Border.all(color: Colors.white.withOpacity(0.10)),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          ScrapedImage(
                            url: manga.coverUrl,
                            fit: BoxFit.cover,
                            cacheWidth: 280,
                            filterQuality: FilterQuality.low,
                            fallbackLabel: coverFallbackInitial(manga.title),
                          ),
                          // Gradient scrim at the bottom of the cover.
                          const Positioned(
                            left: 0,
                            right: 0,
                            bottom: 0,
                            height: 72,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: [
                                    Colors.transparent,
                                    Color(0xB3000000),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          // No source/site name is shown on cards (v1.3.2):
                          // source tracking stays internal (adult gating).
                          if (manga.isAdult)
                            Positioned(
                              top: 6,
                              right: 6,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 7, vertical: 3),
                                decoration: BoxDecoration(
                                  color: XcomixTheme.brandDeep,
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: const Text('18+',
                                    style: TextStyle(
                                        fontSize: 10,
                                        fontWeight: FontWeight.bold,
                                        color: Colors.white)),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              // Grid-card title: PINNED to 13dp, max 2 lines, ellipsis.
              // It used to carry NO fontSize — it inherited the ambient
              // body text style (14) and, worse, the device font scale
              // unchecked. On a phone with a large system font (2.0x)
              // the title blew up to ~28dp inside a ~115dp cell, so
              // "One Piece" rendered as two lines of huge letters with
              // words split mid-word ("Shad ow"). The scaler is clamped
              // to 1.15x so the title can never outgrow its cell, while
              // a modest accessibility scale still applies.
              Text(
                manga.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textScaler: MediaQuery.textScalerOf(context)
                    .clamp(maxScaleFactor: 1.15),
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 13,
                  height: 1.25,
                  color: XcomixTheme.text,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                manga.latestChapter != null && manga.latestChapter!.isNotEmpty
                    ? 'Ch. ${manga.latestChapter}'
                    : manga.status,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                // Same clamp as the title: the meta line is one line and
                // ellipsized, so it cannot break the layout, but at 2.0x
                // it rendered larger than the title itself.
                textScaler: MediaQuery.textScalerOf(context)
                    .clamp(maxScaleFactor: 1.15),
                style: const TextStyle(
                  fontSize: 12,
                  color: XcomixTheme.dimText,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Section header with optional "see all" action.
class SectionHeader extends StatelessWidget {
  final String title;
  final VoidCallback? onSeeAll;

  const SectionHeader({super.key, required this.title, this.onSeeAll});

  @override
  Widget build(BuildContext context) {
    // v1.8.5 organization: ONE title line (the old header repeated
    // the title as an uppercase micro-label above itself), a mode
    // accent bar for hierarchy, See all aligned on the same row.
    final adult = context.watch<AppStore>().adult;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 8, 10),
      child: Row(
        children: [
          Container(
            width: 4,
            height: 20,
            decoration: BoxDecoration(
              color: XcomixTheme.modePrimary(adult),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              title,
              style: XcomixTheme.titleMedium,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textScaler:
                  MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.15),
            ),
          ),
          if (onSeeAll != null)
            TextButton(
              onPressed: onSeeAll,
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 40),
                padding: const EdgeInsets.symmetric(horizontal: 10),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('See all'),
                  SizedBox(width: 2),
                  Icon(Icons.chevron_right_rounded, size: 18),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Shared endless-grid card cache (v1.8.5 scroll smoothness).
///
/// Appending a page used to rebuild every visible card: the parent
/// setState re-ran the item builder, which created fresh MangaCard
/// widgets for items that had not changed. These grid widgets cache
/// the built card widget per title id and hand the IDENTICAL widget
/// instance back for existing items, so Flutter skips rebuilding
/// them entirely; only newly appended items build. The cache is
/// bounded (oldest entries evicted past [_kMaxCachedCards]) and
/// cleared when the list is replaced rather than appended to.
const int _kMaxCachedCards = 360;

mixin _MangaCardCache<T extends StatefulWidget> on State<T> {
  final Map<String, Widget> _cardCache = {};

  void _pruneCardCache(List<Manga> items, List<Manga> oldItems) {
    final replaced = items.isEmpty ||
        oldItems.isEmpty ||
        items.length < oldItems.length ||
        items.first.id != oldItems.first.id;
    if (replaced) {
      _cardCache.clear();
      return;
    }
    if (_cardCache.length > _kMaxCachedCards) {
      final keep = items
          .skip(items.length > 180 ? items.length - 180 : 0)
          .map((m) => m.id)
          .toSet();
      _cardCache.removeWhere((id, _) => !keep.contains(id));
    }
  }

  Widget _cachedCard(
    Manga manga,
    Widget Function(Manga manga) buildCard,
  ) {
    return _cardCache.putIfAbsent(manga.id, () => buildCard(manga));
  }
}

/// Sliver endless grid of MangaCards (Home Latest, See-all screens).
class MangaSliverGrid extends StatefulWidget {
  final List<Manga> items;
  final void Function(Manga manga, String heroTag) onTap;
  final String heroTagSection;

  /// Test seam: count builds per title to prove appends do not
  /// rebuild existing cards.
  final Widget Function(Manga manga)? cardBuilderForTest;

  const MangaSliverGrid({
    super.key,
    required this.items,
    required this.onTap,
    required this.heroTagSection,
    this.cardBuilderForTest,
  });

  @override
  State<MangaSliverGrid> createState() => _MangaSliverGridState();
}

class _MangaSliverGridState extends State<MangaSliverGrid>
    with _MangaCardCache<MangaSliverGrid> {
  @override
  void didUpdateWidget(MangaSliverGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    _pruneCardCache(widget.items, oldWidget.items);
  }

  @override
  Widget build(BuildContext context) {
    return SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      sliver: SliverGrid(
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 3,
          mainAxisSpacing: 12,
          crossAxisSpacing: 10,
          childAspectRatio: 0.62,
        ),
        delegate: SliverChildBuilderDelegate(
          (ctx, i) {
            final m = widget.items[i];
            return _cachedCard(m, (manga) {
              if (widget.cardBuilderForTest != null) {
                return widget.cardBuilderForTest!(manga);
              }
              final tag = 'cover-${manga.id}-${widget.heroTagSection}';
              return MangaCard(
                key: ValueKey(manga.id),
                manga: manga,
                heroTag: tag,
                onTap: () => widget.onTap(manga, tag),
              );
            });
          },
          childCount: widget.items.length,
        ),
      ),
    );
  }
}

/// Box endless grid of MangaCards (Browse, Search).
class MangaGridView extends StatefulWidget {
  final List<Manga> items;
  final void Function(Manga manga) onTap;
  final ScrollController? controller;
  final EdgeInsetsGeometry padding;
  final bool trailingShimmer;
  final Widget Function(Manga manga)? cardBuilderForTest;

  /// Cell aspect ratio; search passes the shared search-grid geometry
  /// (search_ui.dart), other callers keep the default.
  final double childAspectRatio;

  const MangaGridView({
    super.key,
    required this.items,
    required this.onTap,
    this.controller,
    this.padding = const EdgeInsets.all(12),
    this.trailingShimmer = false,
    this.cardBuilderForTest,
    this.childAspectRatio = 0.62,
  });

  @override
  State<MangaGridView> createState() => _MangaGridViewState();
}

class _MangaGridViewState extends State<MangaGridView>
    with _MangaCardCache<MangaGridView> {
  @override
  void didUpdateWidget(MangaGridView oldWidget) {
    super.didUpdateWidget(oldWidget);
    _pruneCardCache(widget.items, oldWidget.items);
  }

  @override
  Widget build(BuildContext context) {
    return GridView.builder(
      controller: widget.controller,
      // Keep enough lookahead for smooth flings without decoding
      // dozens of extra covers at once on mid-range phones.
      cacheExtent: 480,
      padding: widget.padding,
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        mainAxisSpacing: 12,
        crossAxisSpacing: 10,
        childAspectRatio: widget.childAspectRatio,
      ),
      itemCount: widget.items.length + (widget.trailingShimmer ? 1 : 0),
      itemBuilder: (_, i) {
        if (i >= widget.items.length) return const ShimmerCard();
        final m = widget.items[i];
        return _cachedCard(m, (manga) {
          if (widget.cardBuilderForTest != null) {
            return widget.cardBuilderForTest!(manga);
          }
          return MangaCard(
            key: ValueKey(manga.id),
            manga: manga,
            onTap: () => widget.onTap(manga),
          );
        });
      },
    );
  }
}

/// Simple error/empty state with retry.
class EmptyState extends StatelessWidget {
  final String message;
  final String? detail; // real error text, shown small and dim
  final VoidCallback? onRetry;

  /// Label for the action button (v1.8.3 no-dead-ends pass):
  /// 'Retry' for errors, but empty states can offer their logical
  /// next action ('Refresh', 'Clear search', 'New message', ...).
  final String actionLabel;

  /// Context icon (v1.8.8): search states show a magnifier,
  /// downloads a download arrow, etc. — not one inbox for all.
  final IconData icon;

  const EmptyState(
      {super.key,
      required this.message,
      this.detail,
      this.onRetry,
      this.actionLabel = 'Retry',
      this.icon = Icons.inbox_outlined});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: GlassPanel(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color:
                      Theme.of(context).colorScheme.secondary.withOpacity(0.12),
                  border: Border.all(
                      color: Theme.of(context)
                          .colorScheme
                          .secondary
                          .withOpacity(0.30)),
                ),
                child: Icon(icon,
                    size: 28, color: Theme.of(context).colorScheme.secondary),
              ),
              const SizedBox(height: 14),
              Text(
                message,
                textAlign: TextAlign.center,
                style: XcomixTheme.titleMedium,
              ),
              if (detail != null && detail!.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  detail!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 13,
                    color: XcomixTheme.dimText,
                  ),
                ),
              ],
              if (onRetry != null) ...[
                const SizedBox(height: 20),
                NeonButton(label: actionLabel, onPressed: onRetry),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Sign-in / register form, shared by the Library and You tabs.
class AuthForm extends StatefulWidget {
  const AuthForm({super.key});

  @override
  State<AuthForm> createState() => _AuthFormState();
}

class _AuthFormState extends State<AuthForm> {
  bool _isLogin = true;
  final _id = TextEditingController();
  final _user = TextEditingController();
  final _email = TextEditingController();
  final _pass = TextEditingController();
  bool _busy = false;
  bool _showPassword = false;
  String? _error;

  @override
  void dispose() {
    _id.dispose();
    _user.dispose();
    _email.dispose();
    _pass.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final store = context.read<AppStore>();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (_isLogin) {
        if (_id.text.trim().isEmpty || _pass.text.isEmpty) {
          throw ApiException('Enter your email or username and password.');
        }
        await store.login(_id.text.trim(), _pass.text);
      } else {
        if (_user.text.trim().isEmpty ||
            _email.text.trim().isEmpty ||
            _pass.text.isEmpty) {
          throw ApiException('Fill in username, email and password.');
        }
        await store.register(_user.text.trim(), _email.text.trim(), _pass.text);
      }
      if (mounted) Navigator.pop(context);
    } on ApiException catch (e) {
      if (mounted) {
        setState(() => _error = userFacingError(e.message) ??
            'Something went wrong. Please try again.');
      }
    } catch (e) {
      if (mounted) {
        setState(() => _error =
            userFacingError(e) ?? 'Something went wrong. Please try again.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  InputDecoration _glassDecoration(String label) {
    return InputDecoration(
      labelText: label,
      filled: true,
      fillColor: Colors.white.withOpacity(0.06),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: const BorderSide(color: XcomixTheme.glassBorder),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: const BorderSide(color: XcomixTheme.glassBorder),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(
            color: Theme.of(context).colorScheme.secondary, width: 1.5),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Keyboard-safe (v1.4.5): the form is hosted in a modal bottom
    // sheet, which does not resize for the keyboard, so the fields and
    // the submit button used to slide underneath it. Leave room for
    // the keyboard below the content so everything can always be
    // scrolled above it; the scroll view itself is unchanged.
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    return SingleChildScrollView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: EdgeInsets.fromLTRB(24, 24, 24, 24 + bottomInset),
      child: GlassPanel(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: AnimatedLogo(
                adult: context.read<AppStore>().adult,
                logoSize: 36,
                fontSize: 20,
              ),
            ),
            const SizedBox(height: 16),
            Text(
              _isLogin ? 'Sign in to Omvera' : 'Create account',
              style: XcomixTheme.titleMedium.copyWith(fontSize: 20),
            ),
            const SizedBox(height: 4),
            Text(
              _isLogin
                  ? 'Use your Omvera account.'
                  : 'Sync bookmarks and history across devices.',
              style: const TextStyle(fontSize: 13, color: XcomixTheme.dimText),
            ),
            const SizedBox(height: 16),
            if (_isLogin)
              TextField(
                controller: _id,
                keyboardType: TextInputType.emailAddress,
                autofillHints: const [AutofillHints.username],
                textInputAction: TextInputAction.next,
                decoration: _glassDecoration('Email or username'),
              )
            else ...[
              TextField(
                controller: _user,
                autofillHints: const [AutofillHints.newUsername],
                textInputAction: TextInputAction.next,
                decoration: _glassDecoration('Username'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _email,
                keyboardType: TextInputType.emailAddress,
                autofillHints: const [AutofillHints.email],
                textInputAction: TextInputAction.next,
                decoration: _glassDecoration('Email'),
              ),
            ],
            const SizedBox(height: 12),
            TextField(
              controller: _pass,
              obscureText: !_showPassword,
              autofillHints: [
                _isLogin ? AutofillHints.password : AutofillHints.newPassword
              ],
              textInputAction: TextInputAction.done,
              decoration: _glassDecoration('Password').copyWith(
                suffixIcon: IconButton(
                  tooltip: _showPassword ? 'Hide password' : 'Show password',
                  icon: Icon(
                    _showPassword
                        ? Icons.visibility_off_outlined
                        : Icons.visibility_outlined,
                    color: XcomixTheme.dimText,
                  ),
                  onPressed: () =>
                      setState(() => _showPassword = !_showPassword),
                ),
              ),
              onSubmitted: (_) => _submit(),
            ),
            if (_isLogin)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute(
                        builder: (_) => const ForgotPasswordScreen()),
                  ),
                  child: const Text('Forgot password?'),
                ),
              ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: const TextStyle(color: XcomixTheme.crimson)),
            ],
            const SizedBox(height: 16),
            NeonButton(
              label: _isLogin ? 'Sign in' : 'Register',
              onPressed: _busy ? null : _submit,
              isLoading: _busy,
            ),
            TextButton(
              onPressed: () => setState(() => _isLogin = !_isLogin),
              child: Text(_isLogin
                  ? 'No account? Register'
                  : 'Have an account? Sign in'),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }
}
