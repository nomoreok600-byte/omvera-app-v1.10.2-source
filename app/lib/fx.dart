import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/material.dart';

import 'theme.dart';

/// Sanitize an error for display — ABSOLUTE RULE (v1.3.2): the user
/// must never learn which site a title, chapter, or cover came from.
/// Catalog fetches throw errors that embed the source URL
/// (e.g. "HTTP 403 for https://hentaidb.xyz/..."), and those must
/// never reach the screen — not in error details, SnackBars, empty
/// states, or loading states.
///
/// Returns null when the text names a URL, a hostname, a domain, or a
/// source — the caller then shows its own generic message instead
/// ("Could not load this title", "Couldn't load this chapter", ...).
/// Also returns null for bare technical failures ("Request failed
/// (400)", "Network error: <dart exception>") — the status code and
/// the exception type are not information the user can act on, and
/// the raw form reads as a leak of internals (v1.4.7 audit: the
/// Messages error state showed "Request failed (400)"). Otherwise
/// returns the raw text trimmed.
String? userFacingError(Object error) {
  final raw = '$error'.trim();
  if (raw.isEmpty) return null;
  if (_sourceLeak.hasMatch(raw)) return null;
  if (_techyFailure.hasMatch(raw)) return null;
  // Raw Dart / lookup internals (v1.5.0, item 5): the detail screen
  // showed "Bad state: Title not found: <title>" verbatim — none of
  // the filters above matched it, so the StateError's toString
  // (including its "Bad state:" prefix) reached the user. Any text
  // carrying an exception class name, the "Bad state:" prefix, or the
  // catalog's internal lookup wording is suppressed; the caller then
  // shows its own generic message instead.
  if (_rawException.hasMatch(raw)) return null;
  return raw;
}

/// A bare technical failure: an HTTP status with no server message,
/// or a "Network error:" prefix carrying a raw Dart exception. The
/// plain words "Network error" (no colon, no exception attached)
/// are still a clean, human-readable message and pass through.
final _techyFailure = RegExp(
  r'^Request failed \(\d+\)$|^Network error: ',
);

/// Raw exception text: a Dart exception class name / prefix at the
/// start ("Bad state:", "StateError:", "TimeoutException ..."), or the
/// catalog's internal lookup wording ("Title not found") anywhere.
/// The class-name alternative is anchored to the start so ordinary
/// sentences that merely contain the word "error" still pass through.
final _rawException = RegExp(
  r'^(Bad state|StateError|ArgumentError|TypeError|FormatException|'
  r'RangeError|UnsupportedError|UnimplementedError|TimeoutException|'
  r'HttpException|SocketException|ClientException|CatalogUnavailableException|'
  r'Exception|Error)\b'
  r'|Title not found|No manga available|No sources enabled',
  caseSensitive: false,
);

/// Anything that could identify a source site: a URL, a bare hostname,
/// a domain suffix, or a source id / site name.
final _sourceLeak = RegExp(
  r'https?://|www\.|\.com|\.xyz|\.gg|\.to\b|\.site\b|katana|buddy|'
  r'manganato|manhuahot|mangatown|hentaifox|hentaidb|nhentai',
  caseSensitive: false,
);

/// Silent background retry with backoff (v1.8.5, user rule: "app
/// will try to do it by himself, user will only look at clean").
///
/// Partial source failures are INVISIBLE: no banner, no warning, no
/// Retry button over content. The screen schedules a quiet retry
/// here; when it succeeds the new titles simply merge in. Delays
/// back off 10s -> 20s -> 40s -> 60s (cap), at most [maxAttempts]
/// per episode; scrolling / a fresh load resets the episode via
/// [reset]. The only error UI left in the app is total failure with
/// nothing on screen.
class SilentRetry {
  Timer? _timer;
  int _attempts = 0;
  static const int maxAttempts = 6;

  bool get pending => _timer?.isActive ?? false;
  int get attempts => _attempts;

  void schedule(void Function() run) {
    if (pending || _attempts >= maxAttempts) return;
    final seconds = _attempts >= 3 ? 60 : 10 << _attempts;
    _timer = Timer(Duration(seconds: seconds), () {
      _timer = null;
      _attempts++;
      run();
    });
  }

  void reset() {
    _timer?.cancel();
    _timer = null;
    _attempts = 0;
  }

  void dispose() {
    _timer?.cancel();
    _timer = null;
  }
}

/// Tap-current-tab scroll-to-top (v1.8.7, user): tapping the bottom
/// nav icon of the tab you are already on smooth-scrolls that tab
/// back to the top — but only when scrolled deep. If the top
/// section is still visible (offset within one viewport) the tap
/// does nothing, so it never yanks a barely-scrolled list around.
/// Each tab screen registers its main scroll controller(s) here;
/// MainShell calls [request] on a re-tap of the current tab.
/// Tab indexes match MainShell: 0 Home, 1 Browse, 2 Social,
/// 3 Library, 4 You.
class TabScrollTop {
  static final Map<int, Set<ScrollController>> _byTab = {};

  static void register(int tab, ScrollController controller) {
    (_byTab[tab] ??= <ScrollController>{}).add(controller);
  }

  static void unregister(int tab, ScrollController controller) {
    _byTab[tab]?.remove(controller);
  }

  /// Scrolls every deep-scrolled controller of [tab] to the top.
  /// Returns true when at least one scroll was started.
  static bool request(int tab) {
    final controllers = _byTab[tab];
    if (controllers == null || controllers.isEmpty) return false;
    var started = false;
    for (final controller in List.of(controllers)) {
      if (!controller.hasClients) continue;
      final position = controller.position;
      // Top section still visible: leave the list exactly as is.
      if (position.pixels <= position.viewportDimension) continue;
      started = true;
      controller.animateTo(
        0,
        duration: const Duration(milliseconds: 450),
        curve: Curves.easeOutCubic,
      );
    }
    return started;
  }
}

/// Full-screen deep-space background with three blurred aurora blobs.
class AuroraBackground extends StatelessWidget {
  final Widget child;

  const AuroraBackground({super.key, required this.child});

  Widget _blob({
    required Alignment alignment,
    required double size,
    required Color color,
  }) {
    // v1.8.5 scroll smoothness: a radial gradient is already soft.
    // The old sigma-60 ImageFiltered blur on three 360-420dp blobs
    // forced expensive offscreen blur work behind every scrolling
    // screen; the gradient alone reads the same at 16% opacity.
    return Align(
      alignment: alignment,
      child: Opacity(
        opacity: 0.10,
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: RadialGradient(
              colors: [color, color.withOpacity(0)],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Blobs follow the mode via the theme's color scheme:
    // cyan/violet/magenta in safe mode, ember/crimson/red in adult.
    final scheme = Theme.of(context).colorScheme;
    return Stack(
      fit: StackFit.expand,
      children: [
        // Static backdrop isolated from the scrolling child: scroll
        // repaints never repaint the aurora (v1.8.5).
        RepaintBoundary(
          child: Stack(
            fit: StackFit.expand,
            children: [
              Container(color: Theme.of(context).scaffoldBackgroundColor),
              _blob(
                alignment: Alignment.topLeft,
                size: 360,
                color: scheme.secondary,
              ),
              _blob(
                alignment: Alignment.topRight,
                size: 360,
                color: scheme.primary,
              ),
              _blob(
                alignment: Alignment.bottomCenter,
                size: 420,
                color: scheme.tertiary,
              ),
            ],
          ),
        ),
        child,
      ],
    );
  }
}

/// Frosted-glass panel with an optional neon glow.
///
/// [fillColor] overrides the default translucent white fill. Pass a
/// near-opaque dark fill (e.g. `Color(0xF20C0E1D)`) for floating controls
/// that sit over page content — e.g. the reader bars — so the content
/// behind them cannot wash the controls' text out. Leave [glowColor]
/// null there too: glow belongs on chrome, not on top of reading pages.
class GlassPanel extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry? padding;
  final double radius;
  final Color? glowColor;
  final Color? fillColor;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  const GlassPanel({
    super.key,
    required this.child,
    this.padding,
    this.radius = 20,
    this.glowColor,
    this.fillColor,
    this.onTap,
    this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    // v1.8.5: no BackdropFilter. Dozens of glass panels sit inside
    // scrolling lists; a sigma-18 backdrop blur per panel re-blurs
    // whatever scrolls beneath it every frame and was a primary
    // scroll-jitter source. A slightly denser translucent fill over
    // the aurora reads as the same glass at a fraction of the cost.
    final panel = ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: Container(
        padding: padding,
        decoration: BoxDecoration(
          color: fillColor ?? Colors.white.withOpacity(0.075),
          borderRadius: BorderRadius.circular(radius),
          border: Border.all(color: Colors.white.withOpacity(0.12)),
          boxShadow: glowColor == null
              ? null
              : [
                  BoxShadow(
                    color: glowColor!.withOpacity(0.35),
                    blurRadius: 24,
                    spreadRadius: 0,
                  ),
                ],
        ),
        child: child,
      ),
    );
    if (onTap == null && onLongPress == null) return panel;
    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      borderRadius: BorderRadius.circular(radius),
      child: panel,
    );
  }
}

/// Pill chip — SOLID crimson when selected, glass + dim when not.
/// (v1.4.1: same gradient removal as NeonButton.)

/// One-time premium entrance (v1.8.7): fade + 14px rise, played once
/// when the widget first mounts, staggered by [index]. Transform +
/// opacity only — no blur, no per-scroll-frame work. Section-level
/// use (rails, headers), never per-item in endless grids. Respects
/// reduced motion (MediaQuery.disableAnimations -> instant).
class FadeSlideIn extends StatefulWidget {
  final Widget child;
  final int index;
  const FadeSlideIn({super.key, required this.child, this.index = 0});

  @override
  State<FadeSlideIn> createState() => _FadeSlideInState();
}

class _FadeSlideInState extends State<FadeSlideIn>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 480),
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (MediaQuery.of(context).disableAnimations) {
        _c.value = 1;
        return;
      }
      Future<void>.delayed(
        Duration(milliseconds: 60 * widget.index.clamp(0, 6)),
        () {
          if (mounted) _c.forward();
        },
      );
    });
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      builder: (context, child) {
        final t = Curves.easeOutCubic.transform(_c.value);
        return Opacity(
          opacity: t,
          child: Transform.translate(
            offset: Offset(0, 14 * (1 - t)),
            child: child,
          ),
        );
      },
      child: widget.child,
    );
  }
}

/// Press feedback (v1.8.7): scales to 0.97 while touched, springs
/// back on release. Listener-based so it never steals the tap from
/// the child's own InkWell/GestureDetector.
class PressScale extends StatefulWidget {
  final Widget child;
  const PressScale({super.key, required this.child});

  @override
  State<PressScale> createState() => _PressScaleState();
}

class _PressScaleState extends State<PressScale> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: (_) => setState(() => _down = true),
      onPointerUp: (_) => setState(() => _down = false),
      onPointerCancel: (_) => setState(() => _down = false),
      child: AnimatedScale(
        scale: _down ? 0.97 : 1.0,
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOut,
        child: widget.child,
      ),
    );
  }
}

class NeonPill extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback? onTap;
  final IconData? icon;
  final Color? selectedColor;

  const NeonPill({
    super.key,
    required this.label,
    this.selected = false,
    this.onTap,
    this.icon,
    this.selectedColor,
  });

  @override
  Widget build(BuildContext context) {
    // Animated fill (v1.8.7): selected state cross-fades instead of
    // snapping; transform/opacity-class cost only.
    final content = AnimatedContainer(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: selected
            ? (selectedColor ?? XcomixTheme.crimson)
            : Colors.white.withOpacity(0.075),
        borderRadius: BorderRadius.circular(999),
        border:
            selected ? null : Border.all(color: Colors.white.withOpacity(0.12)),
        boxShadow: selected
            ? [
                BoxShadow(
                  color:
                      (selectedColor ?? XcomixTheme.crimson).withOpacity(0.28),
                  blurRadius: 12,
                  spreadRadius: 0,
                ),
              ]
            : null,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(
              icon,
              size: 14,
              color: selected ? Colors.white : XcomixTheme.dimText,
            ),
            const SizedBox(width: 6),
          ],
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            // Fixed-height pill: clamp the device font scale the same
            // way the grid-card titles do, so a 2.0x system font
            // cannot blow the pill (or a FittedBox row of pills)
            // out of its bounds.
            textScaler:
                MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.15),
            style: TextStyle(
              fontWeight: FontWeight.bold,
              fontSize: 13,
              color: selected ? Colors.white : XcomixTheme.dimText,
            ),
          ),
        ],
      ),
    );
    if (onTap == null) return content;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(999),
      child: content,
    );
  }
}

/// Primary action button: SOLID crimson fill, soft shadow, no gradient.
/// (v1.4.1: the cyan→magenta gradient fill read as cheap — the user
/// rejected gradient chrome repeatedly, most recently the gradient
/// buttons on the detail screen. Crimson is the brand color, so the
/// primary action is crimson in both modes. Disabled buttons are a
/// dim solid, never a washed-out gradient.)
///
/// The label is overflow-safe: it ellipsizes instead of clipping.
/// A clipped button label ("Download series (1/96)" cut off at the
/// edge) was one of the detail-screen defects.
class NeonButton extends StatelessWidget {
  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final bool isLoading;

  const NeonButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.isLoading = false,
  });

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null && !isLoading;
    return SizedBox(
      height: 52,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: enabled ? XcomixTheme.crimson : Colors.white.withOpacity(0.08),
          borderRadius: BorderRadius.circular(16),
          boxShadow: enabled
              ? [
                  BoxShadow(
                    color: XcomixTheme.crimson.withOpacity(0.28),
                    blurRadius: 16,
                    spreadRadius: 0,
                  ),
                ]
              : null,
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: isLoading ? null : onPressed,
            borderRadius: BorderRadius.circular(16),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: isLoading
                  ? const Center(
                      child: ShimmerBox(width: 22, height: 22, radius: 11))
                  : Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        if (icon != null) ...[
                          Icon(icon,
                              size: 18,
                              color:
                                  enabled ? Colors.white : XcomixTheme.dimText),
                          const SizedBox(width: 6),
                        ],
                        Flexible(
                          child: Text(
                            label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            // Same 1.15x clamp as the pill: at a 2.0x
                            // system font the label clipped to "Sig…"
                            // inside its fixed-height button.
                            textScaler: MediaQuery.textScalerOf(context)
                                .clamp(maxScaleFactor: 1.15),
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 15,
                              color:
                                  enabled ? Colors.white : XcomixTheme.dimText,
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

/// Animated shimmer placeholder box.
class ShimmerBox extends StatefulWidget {
  final double? width;
  final double? height;
  final double radius;

  const ShimmerBox({super.key, this.width, this.height, this.radius = 12});

  @override
  State<ShimmerBox> createState() => _ShimmerBoxState();
}

class _ShimmerBoxState extends State<ShimmerBox>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  )..repeat();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(widget.radius),
      child: Stack(
        children: [
          Container(
            width: widget.width,
            height: widget.height,
            color: Colors.white.withOpacity(0.06),
          ),
          Positioned.fill(
            child: AnimatedBuilder(
              animation: _controller,
              builder: (context, _) {
                return Align(
                  alignment: Alignment(_controller.value * 2 - 1, 0),
                  child: FractionallySizedBox(
                    widthFactor: 0.5,
                    heightFactor: 1,
                    child: Container(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          colors: [
                            Colors.white.withOpacity(0),
                            Colors.white.withOpacity(0.12),
                            Colors.white.withOpacity(0),
                          ],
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
  }
}

/// Skeleton matching MangaCard proportions: 2:3 cover + 2 text lines.
class ShimmerCard extends StatelessWidget {
  const ShimmerCard({super.key});

  @override
  Widget build(BuildContext context) {
    return const Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: AspectRatio(
            aspectRatio: 2 / 3,
            child: ShimmerBox(radius: 12),
          ),
        ),
        SizedBox(height: 8),
        ShimmerBox(width: double.infinity, height: 12),
        SizedBox(height: 6),
        ShimmerBox(width: 80, height: 10),
      ],
    );
  }
}

/// Fade + slide-up entrance on first build.
class Entrance extends StatefulWidget {
  final Widget child;
  final Duration delay;
  final double offset;

  const Entrance({
    super.key,
    required this.child,
    this.delay = Duration.zero,
    this.offset = 24,
  });

  @override
  State<Entrance> createState() => _EntranceState();
}

class _EntranceState extends State<Entrance>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 450),
  );

  /// Entrance delay timer (v1.5.2): kept so dispose() can cancel it.
  /// A bare Future.delayed cannot be cancelled, and a card that mounts
  /// late (e.g. during a mode-switch reload) leaves its delay pending
  /// at teardown — flutter_test then fails with "A Timer is still
  /// pending even after the widget tree was disposed", even though the
  /// mounted-check inside the callback would have made it a no-op.
  Timer? _delayTimer;

  @override
  void initState() {
    super.initState();
    _delayTimer = Timer(widget.delay, () {
      if (mounted) _controller.forward();
    });
  }

  @override
  void dispose() {
    _delayTimer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        final value = _controller.value;
        return Opacity(
          opacity: value,
          child: Transform.translate(
            offset: Offset(0, (1 - value) * widget.offset),
            child: child,
          ),
        );
      },
      child: widget.child,
    );
  }
}

/// Floating glass bottom navigation — the app's ONE nav implementation
/// (v1.3.1 assembly: the local 6-tab copy that lived in main.dart and
/// this 5-tab bar were the same look twice; this is now the only one).
/// 5 tabs (v1.4.8, user 2026-11-10: "Make them in one place so the
/// bottom don't feel cramped" — Community, Messages and Leaderboard
/// share ONE "Social" tab, a hub, instead of three cramped tabs):
/// Home, Browse, Social, Library, You. Search lives behind the AppBar
/// icon, Notifications behind the bell.
/// [msgUnread] badges the Social tab (unread direct messages live
/// inside the hub's Messages section). The accent is solid crimson
/// (v1.4.1: the gradient nav accent was removed with the buttons).
/// Height the floating GlassNavBar occupies from the bottom edge
/// (12 margin + ~66 bar + 12 margin, rounded up). Tab scrollables
/// add this to their bottom padding (v1.8.9) so the last items can
/// scroll clear of the nav while content passes UNDER its glass.
const double kFloatingNavClearance = 104;

class GlassNavBar extends StatelessWidget {
  final int index;
  final int msgUnread;
  final ValueChanged<int> onTap;

  const GlassNavBar({
    super.key,
    required this.index,
    this.msgUnread = 0,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    const items = [
      (Icons.home_outlined, Icons.home, 'Home'),
      (Icons.grid_view_outlined, Icons.grid_view, 'Browse'),
      (Icons.groups_outlined, Icons.groups, 'Social'),
      (Icons.bookmark_outline, Icons.bookmark, 'Library'),
      (Icons.person_outline, Icons.person, 'You'),
    ];
    return RepaintBoundary(
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        child: ClipRRect(
        borderRadius: BorderRadius.circular(28),
        // v1.8.7 (user): back to the previous frosted-glass style —
        // the v1.8.5 solid navy fill read flat and wrong. Sigma-18
        // backdrop blur + translucent glass fill + hairline border,
        // exactly the pre-v1.8.5 bar. (v1.8.9: the shell Scaffold
        // uses extendBody, so scrolling content passes under this
        // glass and the blur frosts it — before, the body stopped
        // above the nav slot and the slot painted a solid black
        // box around the pill. One small blur region; the v1.8.5
        // jitter fix that mattered was removing blur from the
        // dozens of in-list glass panels.)
        child: BackdropFilter(
          filter: ui.ImageFilter.blur(sigmaX: 18, sigmaY: 18),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
            decoration: BoxDecoration(
              color: Colors.white.withOpacity(0.075),
              borderRadius: BorderRadius.circular(28),
              border: Border.all(color: Colors.white.withOpacity(0.12)),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withOpacity(0.35),
                  blurRadius: 24,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children: [
                // F-1 (v1.4.7 audit): the 7 items used to size themselves
                // in a bare Row — in test Roboto they need ~387px inside
                // a 340px bar, so Library + You were cut off with a
                // striped overflow marker. Each item is now Expanded
                // (equal slots, never a Row overflow) and its label
                // ellipsizes instead of pushing the bar wider. The
                // tighter margin/padding (12/6 instead of 16/8) buys
                // back the slack. v1.4.8: 5 tabs, not 7 — the slots
                // are ~68px each at 390dp, so every full label fits
                // with room to spare; the Expanded + FittedBox stay
                // as the backstop for a 2.0x system font.
                for (var i = 0; i < items.length; i++)
                  Expanded(
                    child: _NavItem(
                      icon: items[i].$1,
                      selectedIcon: items[i].$2,
                      label: items[i].$3,
                      selected: index == i,
                      badge: i == 2 ? msgUnread : 0,
                      onTap: () => onTap(i),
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

class _NavItem extends StatelessWidget {
  final IconData icon;
  final IconData selectedIcon;
  final String label;
  final bool selected;
  final int badge;
  final VoidCallback onTap;

  const _NavItem({
    required this.icon,
    required this.selectedIcon,
    required this.label,
    required this.selected,
    required this.badge,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    // Solid crimson nav accent (v1.4.1: the gradient selected icon +
    // gradient badge were the same rainbow chrome as the buttons).
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                // Selected icon pops in (v1.8.7 premium motion).
                AnimatedScale(
                  scale: selected ? 1.12 : 1.0,
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutBack,
                  child: Icon(
                    selected ? selectedIcon : icon,
                    size: 24,
                    color: selected ? XcomixTheme.crimson : XcomixTheme.dimText,
                  ),
                ),
                if (badge > 0)
                  Positioned(
                    right: -6,
                    top: -4,
                    child: TweenAnimationBuilder<double>(
                      // Badge count change pops (v1.8.7).
                      key: ValueKey('nav-badge-$badge'),
                      tween: Tween(begin: 0.6, end: 1.0),
                      duration: const Duration(milliseconds: 260),
                      curve: Curves.easeOutBack,
                      builder: (context, scale, child) =>
                          Transform.scale(scale: scale, child: child),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 4, vertical: 1),
                        decoration: BoxDecoration(
                          color: XcomixTheme.crimson,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          badge > 9 ? '9+' : '$badge',
                          textScaler: MediaQuery.textScalerOf(context)
                              .clamp(maxScaleFactor: 1.15),
                          style: const TextStyle(
                            fontSize: 9,
                            fontWeight: FontWeight.w800,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 3),
            if (selected)
              Container(
                width: 16,
                height: 3,
                decoration: BoxDecoration(
                  color: XcomixTheme.crimson,
                  borderRadius: BorderRadius.circular(2),
                  boxShadow: [
                    BoxShadow(
                      color: XcomixTheme.crimson.withOpacity(0.7),
                      blurRadius: 6,
                    ),
                  ],
                ),
              )
            else
              const SizedBox(height: 3),
            // Full label, never truncated: the slot is ~68px at 390dp
            // (5 tabs, v1.4.8), so every label fits — the FittedBox
            // scales down only as far as needed (same pattern as the
            // Library pills row) instead of clipping. Short labels
            // render at full size.
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                // Same 1.15x clamp as the grid-card titles (v1.4.7,
                // Issue 2): at a 2.0x system font the labels blew the
                // bar out by 329px. The clamp + flex slots keep the
                // bar intact; icons still identify every tab.
                textScaler: MediaQuery.textScalerOf(context)
                    .clamp(maxScaleFactor: 1.15),
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: selected ? FontWeight.bold : FontWeight.normal,
                  color: selected ? Colors.white : XcomixTheme.dimText,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Animated XCOMIX logo + wordmark — animation #4 "X spin + slide"
/// (user pick, v1.8.7). ONE shared component everywhere the logo
/// appears: top header, splash/launch, onboarding, auth, forgot
/// password, update dialog, detail cover fallback.
///
/// Choreography (~1.5s, then settles still): the red X logo does a
/// 3D coin-flip (rotateY, perspective) with a scale pop on landing
/// (~0.8s); the letters X-C-O-M-I-X slide in staggered from behind
/// the logo with fade + a brief mode-color glow (cyan Safe / ember
/// Adult). Header use replays every ~3 minutes and on tab/mode
/// switch ([replayTrigger]); one-shot surfaces pass
/// [replayEvery] null. Cheap: one small RepaintBoundary, transforms
/// + opacity only — scrolling never pays for it. Splash use plays
/// while loading and never blocks app start.
class AnimatedLogo extends StatefulWidget {
  final bool adult;
  final double logoSize;
  final double fontSize;
  final double letterSpacing;

  /// Replay interval (header: ~3 minutes). Null = play once.
  final Duration? replayEvery;

  /// Change this (e.g. current tab index) to replay immediately.
  final int replayTrigger;

  const AnimatedLogo({
    super.key,
    required this.adult,
    this.logoSize = 28,
    this.fontSize = 20,
    this.letterSpacing = 2.0,
    this.replayEvery,
    this.replayTrigger = 0,
  });

  @override
  State<AnimatedLogo> createState() => _AnimatedLogoState();
}

class _AnimatedLogoState extends State<AnimatedLogo>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1500),
  )..forward();

  Timer? _replayTimer;

  @override
  void initState() {
    super.initState();
    final every = widget.replayEvery;
    if (every != null) {
      _replayTimer = Timer.periodic(every, (_) {
        if (!mounted || !TickerMode.of(context)) return;
        _controller.forward(from: 0);
      });
    }
  }

  @override
  void didUpdateWidget(AnimatedLogo oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.replayTrigger != widget.replayTrigger ||
        oldWidget.adult != widget.adult) {
      _controller.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _replayTimer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final accent = XcomixTheme.modePrimary(widget.adult);
    final gap = widget.logoSize * 0.36;
    const letters = ['O', 'M', 'V', 'E', 'R', 'A'];
    return Semantics(
      label: 'Omvera',
      container: true,
      child: ExcludeSemantics(
        child: RepaintBoundary(
          child: AnimatedBuilder(
            animation: _controller,
            builder: (context, _) {
              final v = _controller.value;
              // Logo coin-flip: rotateY 0 -> 2pi over ~0.8s
              // (0.53 of 1.5s), ease-out so it lands facing front.
              final flipT = (v / 0.53).clamp(0.0, 1.0);
              final flip = Curves.easeOutCubic.transform(flipT);
              // Scale pop on landing (t 0.53 -> 0.78).
              final popT = ((v - 0.53) / 0.25).clamp(0.0, 1.0);
              final pop = 1.0 + 0.16 * math.sin(popT * math.pi);
              final logo = Transform(
                alignment: Alignment.center,
                transform: Matrix4.identity()
                  ..setEntry(3, 2, 0.0012)
                  ..rotateY(flip * 2 * math.pi)
                  ..scale(pop),
                child: Image.asset(
                  'assets/logo.png',
                  width: widget.logoSize,
                  height: widget.logoSize,
                ),
              );
              final word = Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < letters.length; i++)
                    _letter(letters[i], i, v, accent, context),
                ],
              );
              // Row sizes the component intrinsically (logo slot +
              // gap + letters); the flipping logo overlays its slot
              // on top, so letters slide out from behind it.
              return Stack(
                clipBehavior: Clip.none,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(width: widget.logoSize, height: widget.logoSize),
                      SizedBox(width: gap),
                      word,
                    ],
                  ),
                  Positioned(left: 0, top: 0, child: logo),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _letter(
      String letter, int i, double v, Color accent, BuildContext context) {
    // Staggered glow sweep only: every letter stays fully visible and
    // in place at all times, so the wordmark always reads OMVERA
    // (the old slide+fade showed "OMVE" mid-animation).
    final start = 0.30 + i * 0.06;
    final t = ((v - start) / 0.28).clamp(0.0, 1.0);
    final p = Curves.easeOutCubic.transform(t);
    final glow = math.sin(p * math.pi);
    return Transform.translate(
      offset: Offset(0, -(1 - p) * 1.5),
      child: Opacity(
        opacity: 1.0,
        child: Text(
          letter,
          maxLines: 1,
          textScaler:
              MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.15),
          style: TextStyle(
            fontWeight: FontWeight.w800,
            letterSpacing: widget.letterSpacing,
            fontSize: widget.fontSize,
            color: Color.lerp(XcomixTheme.titleText, accent, glow * 0.55),
            shadows: glow > 0.02
                ? [
                    Shadow(
                      color: accent.withOpacity(glow * 0.85),
                      blurRadius: 14,
                    ),
                  ]
                : null,
          ),
        ),
      ),
    );
  }
}
