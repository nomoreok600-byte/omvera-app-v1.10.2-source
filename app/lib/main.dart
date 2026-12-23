import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'adult_confirm_dialog.dart';
import 'anime/anime_library.dart';
import 'anime/anime_screens.dart';
import 'movies/movie_library.dart';
import 'movies/movie_screens.dart';
import 'drama/drama_library.dart';
import 'drama/drama_screens.dart';
import 'double_back_exit.dart';
import 'fx.dart';
import 'app_update.dart';
import 'new_chapter_notifications.dart';
import 'offline_banner.dart';
import 'screens/browse.dart';
import 'screens/social.dart';
import 'screens/detail.dart';
import 'screens/home.dart';
import 'screens/library.dart';
import 'screens/notifications.dart';
import 'screens/onboarding.dart';
import 'screens/search.dart';
import 'screens/splash.dart';
import 'screens/you.dart';
import 'social_api.dart';
import 'splash_gate.dart';
import 'store.dart';
import 'theme.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  PaintingBinding.instance.imageCache.maximumSize = 240;
  PaintingBinding.instance.imageCache.maximumSizeBytes = 120 << 20;
  // Local new-chapter notifications (v1.4.9, item 13): plugin +
  // WorkManager setup; never throws — a failure here must never stop
  // the app starting. The navigator key routes notification taps to
  // the tapped title's detail screen.
  // Cold-start guard (v1.5.2): initialize() catches its own errors
  // but a HUNG plugin init (WorkManager on a bad device state) would
  // stall startup forever with no splash — runApp is below this
  // await. 15s is far past any healthy init; on timeout the app
  // starts anyway and the abandoned init may still finish in the
  // background (its scheduling is harmless if late).
  try {
    await NewChapterNotifications.initialize(
            navigatorKey: XcomixApp.navigatorKey)
        .timeout(const Duration(seconds: 15));
  } catch (_) {
    // Notifications are best-effort; the app works without them.
  }
  runApp(const XcomixApp());
  unawaited(_removeTranslationLeftovers());
}

class XcomixApp extends StatefulWidget {
  const XcomixApp({super.key});

  /// Routes notification taps (item 13) and any other navigation
  /// that happens outside a widget's own context.
  static final GlobalKey<NavigatorState> navigatorKey =
      GlobalKey<NavigatorState>();

  @override
  State<XcomixApp> createState() => _XcomixAppState();
}

/// Header mode pill (v1.7.6 restyle — see the app-bar usage above).
/// SOLID mode fill in both states (cyan in Safe, ember in Adult),
/// white text, a leading mode icon (shield / flame), and a
/// letterspaced uppercase label that matches the header title's
/// typography. The fill cross-fades on flip (AnimatedContainer).
/// Function is unchanged: tap flips the mode through the shared
/// 18+ confirm (see _confirmAdultToggle below).
class _ModePill extends StatelessWidget {
  final bool adult;
  final VoidCallback onTap;

  const _ModePill({required this.adult, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final fill = adult ? XcomixTheme.ember : XcomixTheme.violet;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(999),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 250),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: fill,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: Colors.white.withOpacity(0.25)),
          boxShadow: [
            BoxShadow(
              color: fill.withOpacity(0.35),
              blurRadius: 12,
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              adult ? Icons.local_fire_department : Icons.shield_outlined,
              size: 14,
              color: Colors.white,
            ),
            const SizedBox(width: 6),
            Text(
              adult ? '18+' : 'SAFE',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              // Fixed-height pill: clamp the device font scale the same
              // way the grid-card titles do, so a 2.0x system font
              // cannot blow the pill out of its bounds.
              textScaler:
                  MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.15),
              style: const TextStyle(
                fontWeight: FontWeight.w800,
                fontSize: 13,
                letterSpacing: 1.5,
                color: Colors.white,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _XcomixAppState extends State<XcomixApp> {
  /// Minimum-stay gate for the launch splash (v1.7.5 — see
  /// splash_gate.dart). The gate notifies on its timer / ready
  /// transitions; this state just rebuilds on those.
  final _splashGate = SplashGate();

  @override
  void initState() {
    super.initState();
    _splashGate.addListener(_onSplashGateChanged);
  }

  void _onSplashGateChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _splashGate.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider(
      create: (_) => AppStore()..init(),
      child: Consumer<AppStore>(
        builder: (context, store, _) {
          if (store.ready) {
            // Deferred: markReady notifies the gate, which notifies
            // this state — never notify during build.
            WidgetsBinding.instance
                .addPostFrameCallback((_) => _splashGate.markReady());
          }
          // Launch splash (v1.7.4; timing v1.7.5, v1.8.8): the
          // #4 logo animation is 1.5s and the old 1.5s minimum
          // dismissed the instant the letters settled — the user
          // never saw it whole. Minimum stay is now 2.3s (full
          // animation + a settled hold), hard cap 4.5s, and the
          // splash fades into Home/onboarding instead of swapping
          // abruptly (one MaterialApp + AnimatedSwitcher).
          if (_splashGate.showSplash) {
            WidgetsBinding.instance
                .addPostFrameCallback((_) => _splashGate.markShown());
          }
          final Widget home = _splashGate.showSplash
              ? SplashScreen(key: const ValueKey('splash'), adult: store.adult)
              : !store.onboardingSeen
                  ? OnboardingScreen(
                      key: const ValueKey('onboarding'),
                      whatsNew: store.onboardingWhatsNew)
                  : const MainShell(key: ValueKey('shell'));
          return MaterialApp(
            navigatorKey: XcomixApp.navigatorKey,
            title: 'Omvera — Every story One app',
            debugShowCheckedModeBanner: false,
            // STRICT TWO-MODE: the ThemeData follows the mode, and
            // MaterialApp animates the change (AnimatedTheme), so the
            // whole app cross-fades between the safe and adult looks.
            theme: XcomixTheme.themeFor(store.adult),
            home: AnimatedSwitcher(
              duration: const Duration(milliseconds: 450),
              switchInCurve: Curves.easeOutCubic,
              switchOutCurve: Curves.easeInCubic,
              transitionBuilder: (child, animation) => FadeTransition(
                opacity: animation,
                child: child,
              ),
              child: home,
            ),
          );
        },
      ),
    );
  }
}

class MainShell extends StatefulWidget {
  const MainShell({super.key});

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> with WidgetsBindingObserver {
  int _index = 0;
  bool _randomLoading = false;
  late final SocialApi _social;
  int _notifUnread = 0;
  int _msgUnread = 0;
  bool _wasLoggedIn = false;

  /// Bumped by the offline banner's Retry so the current tab rebuilds
  /// from scratch (screens fetch in initState).
  int _reloadNonce = 0;

  /// Re-checks connectivity every 30s so the offline banner clears
  /// itself when the device comes back online.
  Timer? _connectivityTimer;
  AppStore? _store;

  // Home, Browse, Social, Library, You. Search lives behind the
  // AppBar search icon (all tabs) and Notifications behind the bell
  // — both one tap away from everywhere, with an unread badge on the bell.
  // Social is ONE tab (v1.4.8): the Community / Leaderboard /
  // Messages hub — three separate tabs felt cramped (user 2026-11-10).

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _store = context.read<AppStore>();
    _store!.notificationsChanged.addListener(_refreshBadges);
    _social =
        SocialApi(tokenProvider: context.read<AppStore>().api.tokenProvider);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _refreshBadges();
      // New-chapter notifications (v1.7.5): the toggle defaults ON
      // and the background work is scheduled at startup, but on
      // Android 13+ the OS silently drops every notification until
      // the runtime permission is granted — and nothing ever asked
      // for it. Ask once, here, after the first frame, so the prompt
      // never blocks startup.
      unawaited(NewChapterNotifications().requestPermissionIfNeeded());
      // Foreground catch-up (v1.8.5): OEM battery savers can delay
      // or kill the periodic worker for days; opening the app runs
      // a throttled check so new chapters still surface.
      unawaited(NewChapterNotifications().runForegroundCheckIfDue());
      // App update check (v1.4.0): once per launch, fire-and-forget,
      // never blocks the UI.
      unawaited(
          AppUpdateChecker.checkOnce(context, context.read<AppStore>().api));
    });
    _connectivityTimer = Timer.periodic(const Duration(seconds: 30), (_) async {
      if (!mounted) return;
      final store = context.read<AppStore>();
      final wasOffline = store.offline;
      await store.checkConnectivity();
      if (!mounted) return;
      // Recovery (v1.4.1 offline fix): connectivity came back — rebuild
      // the current tab so its screen refetches instead of only
      // clearing the banner over a stale error state.
      if (wasOffline && !store.offline) {
        setState(() => _reloadNonce++);
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // View events (v1.4.0): flush the queued batch when the app goes
    // to the background.
    if (state == AppLifecycleState.paused) {
      unawaited(context.read<AppStore>().viewEvents.flush());
    }
    // Recovery (v1.4.1 offline fix): the device may have come back
    // online while the app was backgrounded — re-probe on resume and
    // rebuild the current tab when connectivity returned, same as the
    // 30s timer above.
    if (state == AppLifecycleState.resumed) {
      unawaited(NewChapterNotifications().runForegroundCheckIfDue());
      _refreshBadges();
      final store = context.read<AppStore>();
      final wasOffline = store.offline;
      unawaited(store.checkConnectivity().then((_) {
        if (mounted && wasOffline && !store.offline) {
          setState(() => _reloadNonce++);
        }
      }));
    }
  }

  @override
  void dispose() {
    // Never context.read in dispose: the element is deactivated and
    // the lookup throws, which previously also prevented the
    // connectivity timer below from being cancelled.
    _store?.notificationsChanged.removeListener(_refreshBadges);
    WidgetsBinding.instance.removeObserver(this);
    _connectivityTimer?.cancel();
    super.dispose();
  }

  /// Unread counts for the bell badge and the Social tab badge
  /// (unread direct messages, which live in the hub).
  /// Best-effort and silent: a backend that doesn't serve these endpoints
  /// yet simply leaves the badges at zero — never an error, never a crash.
  Future<void> _refreshBadges() async {
    if (!mounted) return;
    final store = _store ?? context.read<AppStore>();
    if (!store.loggedIn) {
      if (_notifUnread != 0 || _msgUnread != 0) {
        setState(() {
          _notifUnread = 0;
          _msgUnread = 0;
        });
      }
      return;
    }
    // Independent fetches (v1.8.2): one failing must not discard
    // the other's count, and results from a previous account must
    // never land after a switch.
    final accountId = store.user?['id'];
    int? notif;
    int? unreadMsgs;
    try {
      notif = await _social.fetchUnreadNotificationCount();
    } catch (e) {
      debugPrint('ignored error: $e');
    }
    try {
      final convs = await _social.fetchConversations();
      unreadMsgs = convs.fold<int>(0, (sum, c) => sum + c.unread);
    } catch (e) {
      debugPrint('ignored error: $e');
    }
    if (!mounted) return;
    if (!store.loggedIn || store.user?['id'] != accountId) return;
    final nextNotif = notif ?? _notifUnread;
    final nextMsgs = unreadMsgs ?? _msgUnread;
    if (nextNotif != _notifUnread || nextMsgs != _msgUnread) {
      setState(() {
        _notifUnread = nextNotif;
        _msgUnread = nextMsgs;
      });
    }
  }

  Future<void> _goRandom() async {
    if (_randomLoading) return;
    setState(() => _randomLoading = true);
    try {
      final store = context.read<AppStore>();
      final manga = await store.catalog
          .random(adult: store.adult)
          // v1.7.4: the random pick had NO deadline — the catalog's
          // stacked fallback chain can run for minutes, and the
          // button sat on its loading spinner with no way back.
          // 60s, like search: the catch below shows the friendly
          // SnackBar and resets the button, so the user can tap
          // again. (userFacingError nulls a TimeoutException, so
          // the fallback text shows, never the raw exception.)
          .timeout(const Duration(seconds: 60));
      if (!mounted) return;
      setState(() => _randomLoading = false);
      // Mode flipped during the fetch: never push the other
      // partition's title (v1.8.2).
      if (manga.isAdult != store.adult) return;
      Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => DetailScreen(manga: manga)),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _randomLoading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(userFacingError(e) ??
                'Could not load a random title. Please try again.')),
      );
    }
  }

  void _onTab(int i) {
    // v1.8.7 (user): re-tapping the current tab's icon scrolls that
    // tab back to the top when scrolled deep; near the top (top
    // section still visible) it does nothing. See TabScrollTop.
    if (i == _index) {
      TabScrollTop.request(i);
      return;
    }
    setState(() => _index = i);
    if (i == 2) _refreshBadges(); // Social tab: refresh its Messages badge
  }

  Future<void> _openNotifications() async {
    await pushNotifications(context, context.read<AppStore>().adult);
    _refreshBadges();
  }

  void _openSearch() {
    final store = context.read<AppStore>();
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => store.isAnime
            ? const AnimeSearchScreen()
            : store.isMovies
                ? const MoviesSearchScreen()
                : store.isDrama
                    ? const DramaSearchScreen()
                    : const SearchScreen(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AppStore>();
    final adult = store.adult;
    if (store.loggedIn && !_wasLoggedIn) {
      _wasLoggedIn = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _refreshBadges());
    } else if (!store.loggedIn) {
      _wasLoggedIn = false;
      // Previous account's badges must not linger (v1.8.2).
      if (_notifUnread != 0 || _msgUnread != 0) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            setState(() {
              _notifUnread = 0;
              _msgUnread = 0;
            });
          }
        });
      }
    }
    // Account identity in tab keys (v1.8.2): switching accounts
    // remounts tabs so liked-state/drafts/lists from the previous
    // account cannot persist into the new session.
    final accountKey = store.accountKey;
    // Anime and Movie library storage are per-account: rebind when
    // the signed-in identity changes so accounts never share them.
    if (AnimeLibrary.instance.account != accountKey) {
      WidgetsBinding.instance.addPostFrameCallback(
          (_) => AnimeLibrary.instance.bindAccount(accountKey));
    }
    if (MovieLibrary.instance.account != accountKey) {
      WidgetsBinding.instance.addPostFrameCallback(
          (_) => MovieLibrary.instance.bindAccount(accountKey));
    }
    if (DramaLibrary.instance.account != accountKey) {
      WidgetsBinding.instance.addPostFrameCallback(
          (_) => DramaLibrary.instance.bindAccount(accountKey));
    }
    // Media in tab keys (v1.9.0): Anime<->Movies<->Drama<->Manga<->Novels remounts
    // tabs the same way Safe<->Adult does.
    final mediaKey = store.media.name;
    final screens = [
      KeyedSubtree(
        key: ValueKey('tab-home-$mediaKey-$adult-$accountKey-$_reloadNonce'),
        child: store.isAnime
            ? AnimeHomeScreen(onGoBrowse: () => setState(() => _index = 1))
            : store.isMovies
                ? MoviesHomeScreen(onGoBrowse: () => setState(() => _index = 1))
                : store.isDrama
                    ? DramaHomeScreen(
                        onGoBrowse: () => setState(() => _index = 1))
                    : HomeScreen(onGoBrowse: () => setState(() => _index = 1)),
      ),
      KeyedSubtree(
        key: ValueKey('tab-browse-$mediaKey-$adult-$accountKey-$_reloadNonce'),
        child: store.isAnime
            ? const AnimeBrowseScreen()
            : store.isMovies
                ? const MoviesBrowseScreen()
                : store.isDrama
                    ? const DramaBrowseScreen()
                    : const BrowseScreen(),
      ),
      KeyedSubtree(
        key: ValueKey('tab-social-$mediaKey-$adult-$accountKey-$_reloadNonce'),
        child: SocialScreen(
          showAppBar: false,
          msgUnread: _msgUnread,
          // Opening the hub's Messages section refreshes the badge
          // counts, as tapping the old Messages tab used to.
          onSectionChanged: (s) {
            if (s == 2) _refreshBadges();
          },
        ),
      ),
      KeyedSubtree(
        key: ValueKey('tab-library-$mediaKey-$adult-$accountKey-$_reloadNonce'),
        child: store.isAnime
            ? AnimeLibraryScreen(onGoBrowse: () => setState(() => _index = 1))
            : store.isMovies
                ? MoviesLibraryScreen(
                    onGoBrowse: () => setState(() => _index = 1))
                : store.isDrama
                    ? DramaLibraryScreen(
                        onGoBrowse: () => setState(() => _index = 1))
                    : LibraryScreen(
                        onGoBrowse: () => setState(() => _index = 1)),
      ),
      KeyedSubtree(
        key: ValueKey('tab-you-$mediaKey-$adult-$accountKey-$_reloadNonce'),
        // v1.4.9, item 11: the profile's Library entry switches to
        // the Library TAB instead of pushing a second LibraryScreen.
        child: YouScreen(
          onGoLibrary: () => setState(() => _index = 3),
          // Social entry switches to the Social tab (the one hub)
          // instead of pushing a second SocialScreen copy.
          onGoSocial: () => setState(() => _index = 2),
        ),
      ),
    ];
    // Double-back-to-exit (v1.7.4): a single back press on the root
    // screen must NOT close the app — the first press shows a hint,
    // the second within 2 s exits. Pushed routes (detail, reader,
    // search) pop normally; this only guards the root route.
    return DoubleBackToExit(
      child: Scaffold(
        // v1.8.9 (user video): without extendBody the body stopped
        // above the bottomNavigationBar slot, so the slot painted
        // the solid scaffold background as a black box around the
        // floating glass nav and scrolling content was cut off
        // above it. extendBody + extendBodyBehindAppBar let the
        // aurora and content run full-screen behind nav and header;
        // tab scrollables carry kFloatingNavClearance bottom
        // padding so last items are never trapped under the nav.
        extendBody: true,
        extendBodyBehindAppBar: true,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          elevation: 0,
          // v1.8.7 (user): the header name stays XCOMIX on every
          // tab — it does not swap to the screen name ("user
          // already know since they tapped it"). Animation #4
          // "X spin + slide": plays on open, rests, repeats every
          // ~3 minutes, replays on tab/mode switch.
          title: AnimatedLogo(
            adult: adult,
            logoSize: 24,
            fontSize: 17,
            letterSpacing: 1.2,
            replayEvery: const Duration(minutes: 3),
            replayTrigger: _index,
          ),
          actions: [
            // Random title (site "Random" nav) — on the Home tab.
            if (_index == 0 &&
                !store.isAnime &&
                !store.isMovies &&
                !store.isDrama)
              _randomLoading
                  ? const Padding(
                      padding: EdgeInsets.all(14),
                      child: ShimmerBox(width: 20, height: 20, radius: 10),
                    )
                  : IconButton(
                      tooltip: 'Random',
                      icon: const Icon(Icons.shuffle),
                      onPressed: _goRandom,
                    ),
            // Search — every tab (replaces the old Search bottom tab).
            IconButton(
              tooltip: 'Search',
              icon: const Icon(Icons.search_outlined),
              onPressed: _openSearch,
            ),
            // Notifications bell with unread badge — every tab.
            // The badge gets its own reserved space: the slot is
            // 52 wide (48 button + 4 for the badge overhang) so the
            // badge sits at the bell's top-right shoulder without
            // covering the glyph or spilling onto the mode pill
            // beside it. IgnorePointer keeps the whole button
            // tappable, badge included.
            SizedBox(
              width: 52,
              height: 48,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Positioned(
                    left: 0,
                    top: 0,
                    child: IconButton(
                      tooltip: 'Notifications',
                      icon: const Icon(Icons.notifications_outlined),
                      onPressed: _openNotifications,
                    ),
                  ),
                  if (_notifUnread > 0)
                    Positioned(
                      right: 0,
                      top: 2,
                      child: IgnorePointer(
                        child: TweenAnimationBuilder<double>(
                          // Badge count change pops, like the nav badge.
                          key: ValueKey('bell-badge-$_notifUnread'),
                          tween: Tween(begin: 0.6, end: 1.0),
                          duration: const Duration(milliseconds: 260),
                          curve: Curves.easeOutBack,
                          builder: (context, scale, child) =>
                              Transform.scale(scale: scale, child: child),
                          child: Container(
                            key: const Key('notifications-bell-badge'),
                            constraints: const BoxConstraints(
                              minWidth: 18,
                              minHeight: 18,
                            ),
                            padding: const EdgeInsets.symmetric(
                                horizontal: 5, vertical: 2),
                            decoration: BoxDecoration(
                              color: XcomixTheme.crimson,
                              borderRadius: BorderRadius.circular(999),
                              // Ring in the scaffold colour separates
                              // the badge from the bell/aurora behind
                              // it instead of blending into either.
                              border: Border.all(
                                color: adult
                                    ? XcomixTheme.adultBackground
                                    : XcomixTheme.background,
                                width: 2,
                              ),
                            ),
                            child: Text(
                              _notifUnread > 9 ? '9+' : '$_notifUnread',
                              textAlign: TextAlign.center,
                              textScaler: MediaQuery.textScalerOf(context)
                                  .clamp(maxScaleFactor: 1.15),
                              style: const TextStyle(
                                fontSize: 10,
                                height: 1,
                                fontWeight: FontWeight.w800,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            // STRICT TWO-MODE switch — one tap, in the app bar on every
            // tab (never buried in Settings). The pill shows the CURRENT
            // mode: 'SAFE' in safe mode, '18+' in adult mode. Tapping
            // it flips the whole app: catalog, theme, history and
            // bookmarks all follow the mode.
            // v1.7.6: a dedicated _ModePill, not the generic NeonPill —
            // the old pill was dim glass in Safe mode (it read as plain
            // and unfinished) and crimson when selected, with no link
            // to the mode's own colours. This one is solid mode fill
            // in BOTH states (cyan / ember) with a mode icon and a
            // letterspaced label, so both states look equally finished.
            // Only Manga has 18+ mode: hide the SAFE/18+ toggle pill in
            // Anime, Movies & TV, Drama, and Novels.
            if (store.media == MediaMode.manga)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: Tooltip(
                  message: store.adult
                      ? 'Adult mode — tap for Safe mode'
                      : 'Safe mode — tap for 18+ mode',
                  child: _ModePill(
                    adult: store.adult,
                    onTap: () => _confirmAdultToggle(store),
                  ),
                ),
              ),
          ],
        ),
        // Offline banner (v1.3.2): persistent at the top of the shell on
        // every tab while the device is offline. Retry reloads the
        // current tab (key bump); Downloads opens the downloads screen.
        body: AuroraBackground(
          child: Padding(
            // Content starts below the transparent header exactly
            // as before; only the aurora now extends behind it.
            padding: EdgeInsets.only(
                top: kToolbarHeight + MediaQuery.paddingOf(context).top),
            child: Column(
              children: [
                OfflineBanner(onRetry: () {
                  setState(() => _reloadNonce++);
                }),
                Expanded(
                  // v1.8.5: hidden tabs get TickerMode off so their
                  // animations/shimmers cannot tick (and repaint)
                  // behind the visible tab while it scrolls.
                  child: IndexedStack(
                    index: _index,
                    children: [
                      for (var i = 0; i < screens.length; i++)
                        TickerMode(
                          enabled: i == _index,
                          // Tab transition (v1.8.7): fade + 8px rise
                          // when a tab becomes active; transform/
                          // opacity only, state kept by IndexedStack.
                          child: TweenAnimationBuilder<double>(
                            key: ValueKey(
                                'tab-fade-$i-$mediaKey-$adult-${i == _index}'),
                            tween: Tween(begin: 0.0, end: 1.0),
                            duration: const Duration(milliseconds: 280),
                            curve: Curves.easeOutCubic,
                            builder: (context, t, child) => Opacity(
                              opacity: t,
                              child: Transform.translate(
                                offset: Offset(0, 8 * (1 - t)),
                                child: child,
                              ),
                            ),
                            child: screens[i],
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        // ONE nav implementation: fx.dart's GlassNavBar (5 tabs,
        // mode-aware accent, Messages unread badge on Social).
        bottomNavigationBar: GlassNavBar(
          index: _index,
          msgUnread: _msgUnread,
          onTap: _onTab,
        ),
      ),
    );
  }

  // v1.7.5: the 18+ confirm is the ONE shared dialog
  // (adult_confirm_dialog.dart) — the same dialog the profile and
  // Settings switches show. Turning off needs no confirmation.
  Future<void> _confirmAdultToggle(AppStore store) async {
    if (store.adult) {
      // v1.7.4: instant switch — the v1.7.3 loading screen was
      // removed; the target mode's Home sections warm up silently in
      // the background.
      unawaited(switchModeInstantly(store, ContentMode.safe));
      return;
    }
    final ok = await showAdultConfirmDialog(context);
    if (ok) {
      unawaited(switchModeInstantly(store, ContentMode.adult));
    }
  }
}

/// v1.8.2: the translation feature was removed. Delete its leftover
/// cache directories and preference keys from earlier installs so
/// they do not sit on the device forever. Best-effort, runs once
/// per launch until nothing is left (then it is a no-op scan).
Future<void> _removeTranslationLeftovers() async {
  try {
    final prefs = await SharedPreferences.getInstance();
    for (final key in prefs.getKeys().toList()) {
      if (key.startsWith('xcomix_translate')) await prefs.remove(key);
    }
  } catch (e) {
    debugPrint('ignored error: $e');
  }
  for (final dirOf in [
    getApplicationDocumentsDirectory,
    getApplicationSupportDirectory
  ]) {
    try {
      final root = await dirOf();
      await for (final e in root.list(followLinks: false)) {
        final name = e.path.split('/').last;
        if (e is Directory && name.startsWith('translation_cache')) {
          await e.delete(recursive: true);
        }
      }
    } catch (e) {
      debugPrint('ignored error: $e');
    }
  }
}
