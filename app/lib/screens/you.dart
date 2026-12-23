import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../adult_confirm_dialog.dart';
import '../anime/anime_library.dart';
import '../movies/movie_library.dart';
import '../drama/drama_library.dart';
import '../app_update.dart';
import '../fx.dart';
import '../novels/media_switcher.dart';
import '../reading_stats.dart';
import '../store.dart';
import '../theme.dart';
import '../widgets.dart';
import 'feedback.dart';
import 'home.dart';
import 'library.dart';
import 'notifications.dart';
import 'settings.dart';
import 'social.dart';

/// "You" tab: sign-in prompt when logged out, organized profile when logged in.
///
/// [onGoLibrary]: when the You tab lives inside MainShell, the Library
/// entry switches to the Library TAB instead of pushing a second
/// LibraryScreen (v1.4.9, item 11). The pushed copy was a different
/// route with no Scaffold — LibraryScreen has no Scaffold of its own,
/// so its InkWell tiles threw "No Material widget found" and the whole
/// grid rendered as error widgets on a white background, with no
/// AppBar, no title and no bottom nav, while the tab route was fine.
/// There is now ONE Library screen (the tab). When [onGoLibrary] is
/// null (YouScreen pushed as its own page, e.g. from a username tap —
/// the tab bar is unreachable there), the entry falls back to pushing
/// a Scaffold-wrapped LibraryScreen so the pushed route still has a
/// Material ancestor, a dark background and a back button.
class YouScreen extends StatefulWidget {
  final VoidCallback? onGoLibrary;

  /// Same pattern as [onGoLibrary]: inside MainShell the Social entry
  /// switches to the Social TAB (the one SocialScreen hub, with its
  /// Messages unread badge) instead of pushing a second copy of the
  /// hub. Null when YouScreen is pushed as its own page — then the
  /// entry pushes the same SocialScreen with its AppBar/back button.
  final VoidCallback? onGoSocial;

  const YouScreen({super.key, this.onGoLibrary, this.onGoSocial});

  @override
  State<YouScreen> createState() => _YouScreenState();
}

class _YouScreenState extends State<YouScreen> {
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    TabScrollTop.register(4, _scroll);
    AnimeLibrary.instance.ensureLoaded();
    MovieLibrary.instance.ensureLoaded();
    DramaLibrary.instance.ensureLoaded();
  }

  @override
  void dispose() {
    TabScrollTop.unregister(4, _scroll);
    _scroll.dispose();
    super.dispose();
  }

  /// Open the Library: switch to the Library tab when possible,
  /// otherwise push a Scaffold-wrapped copy (see class doc).
  void _openLibrary(BuildContext context) {
    final goLibrary = widget.onGoLibrary;
    if (goLibrary != null) {
      goLibrary();
      return;
    }
    Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => Scaffold(
              // No explicit background (v1.7.5 audit): the theme's
              // mode-aware scaffoldBackgroundColor applies.
              appBar: AppBar(
                backgroundColor: Colors.transparent,
                elevation: 0,
                iconTheme: IconThemeData(
                    color: XcomixTheme.modePrimary(
                        context.read<AppStore>().adult)),
                title: const Text('Library', style: XcomixTheme.titleMedium),
              ),
              body:
                  LibraryScreen(onGoBrowse: () => Navigator.of(context).pop()),
            )));
  }

  /// Open Social: switch to the Social tab when possible, otherwise
  /// push the same SocialScreen hub (see [YouScreen.onGoSocial]).
  void _openSocial(BuildContext context) {
    final goSocial = widget.onGoSocial;
    if (goSocial != null) {
      goSocial();
      return;
    }
    Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => const SocialScreen()));
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AppStore>();
    return ListenableBuilder(
      listenable:
          Listenable.merge([AnimeLibrary.instance, MovieLibrary.instance]),
      builder: (context, _) {
        if (!store.loggedIn) {
          return _SignedOut(
              onGoLibrary: _openLibrary,
              onGoSocial: _openSocial,
              scrollController: _scroll);
        }
        return _Profile(
            store: store,
            onGoLibrary: _openLibrary,
            onGoSocial: _openSocial,
            scrollController: _scroll);
      },
    );
  }
}

class _SignedOut extends StatelessWidget {
  final void Function(BuildContext context) onGoLibrary;
  final void Function(BuildContext context) onGoSocial;
  final ScrollController scrollController;

  const _SignedOut(
      {required this.onGoLibrary,
      required this.onGoSocial,
      required this.scrollController});

  Widget _signedOutRow(
    BuildContext context, {
    required IconData icon,
    required String label,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: [
            Icon(icon, size: 20, color: XcomixTheme.dimText),
            const SizedBox(width: 16),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: XcomixTheme.text),
              ),
            ),
            const Icon(Icons.chevron_right,
                size: 18, color: XcomixTheme.dimText),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Mode-aware accents (v1.7.5 audit): the parent YouScreen build
    // watches the store, so a mode switch rebuilds this screen.
    final adult = context.read<AppStore>().adult;
    final accent = XcomixTheme.modePrimary(adult);
    return Center(
      child: SingleChildScrollView(
        controller: scrollController,
        padding:
            const EdgeInsets.fromLTRB(32, 32, 32, 32 + kFloatingNavClearance),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Entrance(
              child: Container(
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: XcomixTheme.crimson,
                  boxShadow: [
                    BoxShadow(
                      color: XcomixTheme.crimson.withOpacity(0.35),
                      blurRadius: 24,
                      spreadRadius: 2,
                    ),
                  ],
                ),
                child: CircleAvatar(
                  radius: 44,
                  backgroundColor:
                      adult ? XcomixTheme.adultPanel : XcomixTheme.panel,
                  child: Icon(Icons.person_outline, size: 44, color: accent),
                ),
              ),
            ),
            const SizedBox(height: 20),
            // The tab IS the user's profile — say so up front so it is
            // recognisable even before signing in.
            const Entrance(
              delay: Duration(milliseconds: 40),
              child: Text('YOUR PROFILE', style: XcomixTheme.microLabel),
            ),
            const SizedBox(height: 12),
            const Entrance(
              delay: Duration(milliseconds: 80),
              child: Text(
                'Welcome to Omvera',
                style: XcomixTheme.displayLarge,
              ),
            ),
            const SizedBox(height: 8),
            const Entrance(
              delay: Duration(milliseconds: 140),
              child: Text(
                'Every story One app. Sign in with your Omvera account to sync bookmarks and reading history across devices.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 14, color: XcomixTheme.dimText),
              ),
            ),
            const SizedBox(height: 24),
            Entrance(
              delay: const Duration(milliseconds: 200),
              child: SizedBox(
                width: double.infinity,
                child: NeonButton(
                  label: 'Sign in / Register',
                  icon: Icons.login,
                  onPressed: () => showModalBottomSheet(
                    context: context,
                    isScrollControlled: true,
                    // Mode-aware sheet (v1.7.5 audit): adultPanel in
                    // adult mode, background2 in safe mode.
                    backgroundColor: adult
                        ? XcomixTheme.adultPanel
                        : XcomixTheme.background2,
                    shape: const RoundedRectangleBorder(
                      borderRadius:
                          BorderRadius.vertical(top: Radius.circular(24)),
                    ),
                    // No viewInsets Padding here: the old wrapper read
                    // the insets from the OUTER context, so it was
                    // frozen at 0 when the sheet opened and never
                    // updated when the keyboard appeared. AuthForm
                    // pads itself from its own context's viewInsets,
                    // which rebuilds live with the keyboard.
                    builder: (_) => const AuthForm(),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 20),
            const Entrance(
              delay: Duration(milliseconds: 230),
              child: MediaSwitcher(),
            ),
            const SizedBox(height: 16),
            // Grouped menu rows (v1.8.5 organization): one panel,
            // aligned icon/label/chevron rows instead of three
            // floating centered text buttons.
            Entrance(
              delay: const Duration(milliseconds: 260),
              child: GlassPanel(
                radius: 18,
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Column(
                  children: [
                    _signedOutRow(
                      context,
                      icon: Icons.bookmark_outline,
                      label: 'Library',
                      onTap: () => onGoLibrary(context),
                    ),
                    const Divider(height: 1, indent: 52),
                    _signedOutRow(
                      context,
                      icon: Icons.groups,
                      label: 'Social',
                      onTap: () => onGoSocial(context),
                    ),
                    const Divider(height: 1, indent: 52),
                    _signedOutRow(
                      context,
                      icon: Icons.settings_outlined,
                      label: 'Settings',
                      onTap: () => Navigator.of(context).push(MaterialPageRoute(
                          builder: (_) => const SettingsScreen())),
                    ),
                    const Divider(height: 1, indent: 52),
                    _signedOutRow(
                      context,
                      icon: Icons.feedback_outlined,
                      label: 'Report a bug / Request a feature',
                      onTap: () => Navigator.of(context).push(MaterialPageRoute(
                          builder: (_) => const FeedbackScreen())),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 20),
            if (!context.watch<AppStore>().isAnime &&
                !context.watch<AppStore>().isMovies &&
                !context.watch<AppStore>().isDrama)
              _ReadingStatsSection(
                key: const ValueKey('guest'),
                store: context.read<AppStore>(),
              ),
          ],
        ),
      ),
    );
  }
}

class _Profile extends StatelessWidget {
  final AppStore store;
  final void Function(BuildContext context) onGoLibrary;
  final void Function(BuildContext context) onGoSocial;
  final ScrollController scrollController;

  const _Profile(
      {required this.store,
      required this.onGoLibrary,
      required this.onGoSocial,
      required this.scrollController});

  @override
  Widget build(BuildContext context) {
    final username =
        '${store.user?['username'] ?? store.user?['email'] ?? 'Account'}';
    final email = '${store.user?['email'] ?? ''}';
    final initial = username.isNotEmpty ? username[0].toUpperCase() : '?';
    // Stats from THE SAME source of truth as the Library screen
    // (v1.4.9, Issue 1): AppStore.libraryBookmarkCount /
    // libraryHistoryCount — the cached server lists when logged in,
    // the local guest lists when logged out, mode-filtered either
    // way. The old code counted only the local guest lists here, so
    // a signed-in user saw "0 Library" while the Library screen
    // showed their real server bookmarks. History is a ROW count,
    // matching the Library screen's History tab (not de-duplicated
    // continue-reading titles).
    // While the first server fetch is still in flight and no cache
    // exists, the counts are unknown — show an em dash, never a
    // lying 0, and never "No saved titles yet".
    final countsReady = store.libraryCountsReady;
    final bookmarkCount = store.isDrama
        ? DramaLibrary.instance.stats.bookmarks
        : store.isMovies
            ? MovieLibrary.instance.entries.where((e) => !e.item.isAdult).length
            : store.isAnime
            ? AnimeLibrary.instance.entries
                .where((e) => !e.title.isAdult)
                .length
            : store.libraryBookmarkCount;
    final historyCount = store.isDrama
        ? DramaLibrary.instance.stats.historySeries
        : store.isMovies
            ? MovieLibrary.instance.history.where((h) => !h.item.isAdult).length
            : store.isAnime
            ? AnimeLibrary.instance.history
                .where((h) => !h.title.isAdult)
                .length
            : store.libraryHistoryCount;
    if (store.loggedIn && !countsReady && !store.serverLibraryLoading) {
      WidgetsBinding.instance
          .addPostFrameCallback((_) => store.refreshServerLibrary());
    }

    return ListView(
      controller: scrollController,
      padding:
          const EdgeInsets.fromLTRB(16, 16, 16, 32 + kFloatingNavClearance),
      children: [
        // The tab is the user's profile — say so up front.
        const Padding(
          padding: EdgeInsets.only(left: 4, bottom: 12),
          child: Text('YOUR PROFILE', style: XcomixTheme.microLabel),
        ),
        // ---- Identity card ----
        Entrance(
          // Solid hairline frame (v1.4.1: the gradient border was the
          // same rainbow chrome as the buttons).
          child: Container(
            decoration: BoxDecoration(
              border: Border.all(color: Colors.white.withOpacity(0.12)),
              borderRadius: BorderRadius.circular(20),
            ),
            child: GlassPanel(
              padding: const EdgeInsets.all(20),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(3),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: XcomixTheme.crimson,
                      boxShadow: [
                        BoxShadow(
                          color: XcomixTheme.crimson.withOpacity(0.35),
                          blurRadius: 18,
                          spreadRadius: 1,
                        ),
                      ],
                    ),
                    child: CircleAvatar(
                      radius: 34,
                      backgroundColor: store.adult
                          ? XcomixTheme.adultPanel
                          : XcomixTheme.panel,
                      child: Text(
                        initial,
                        style: const TextStyle(
                            fontSize: 30,
                            fontWeight: FontWeight.w800,
                            color: XcomixTheme.crimson),
                      ),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          username,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 19,
                              color: XcomixTheme.titleText),
                        ),
                        if (email.isNotEmpty && email != username) ...[
                          const SizedBox(height: 2),
                          Text(email,
                              style: const TextStyle(
                                  fontSize: 12, color: XcomixTheme.dimText),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis),
                        ],
                        const SizedBox(height: 8),
                        const NeonPill(
                          label: 'Member',
                          icon: Icons.verified,
                          selected: true,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 16),
        // ---- Stats ----
        Entrance(
          delay: const Duration(milliseconds: 80),
          child: Row(
            children: [
              _statCard(context, Icons.bookmark_outline,
                  countsReady ? '$bookmarkCount' : '–', 'Library'),
              const SizedBox(width: 10),
              _statCard(context, Icons.history,
                  countsReady ? '$historyCount' : '–', 'History'),
              const SizedBox(width: 10),
              _statCard(
                  context,
                  // Canonical mode order: Anime, Movies, Drama,
                  // Manga (Safe/18+), Novels.
                  switch (store.media) {
                    MediaMode.anime => Icons.play_circle_outline,
                    MediaMode.movies => Icons.movie_outlined,
                    MediaMode.drama => Icons.smart_display_outlined,
                    MediaMode.manga => Icons.shield_outlined,
                    MediaMode.novels => Icons.menu_book,
                  },
                  switch (store.media) {
                    MediaMode.anime => 'Anime',
                    MediaMode.movies => 'Movies',
                    MediaMode.drama => 'Drama',
                    MediaMode.manga => store.adult ? '18+' : 'Safe',
                    MediaMode.novels => 'Novels',
                  },
                  switch (store.media) {
                    MediaMode.anime ||
                    MediaMode.movies ||
                    MediaMode.drama =>
                      'Watching',
                    MediaMode.manga => 'Content',
                    MediaMode.novels => 'Reading',
                  }),
            ],
          ),
        ),
        const SizedBox(height: 16),
        const Entrance(
          delay: Duration(milliseconds: 110),
          child: MediaSwitcher(),
        ),
        const SizedBox(height: 20),
        // ---- Reading stats (v1.8.3) ----
        if (!store.isAnime && !store.isMovies && !store.isDrama) ...[
          _ReadingStatsSection(
            key: ValueKey(
                ReadingStatsStore.accountKey(store.user, store.loggedIn)),
            store: store,
          ),
          const SizedBox(height: 20),
        ],
        // ---- Content mode section (Manga only; hidden on Novels, Anime, Movies) ----
        if (store.media == MediaMode.manga) ...[
          _sectionTitle(context, 'Reading'),
          _groupCard(context, [
            _tile(
              context,
              icon: Icons.shield_outlined,
              title: 'Content mode',
              subtitle: store.adult
                  ? '18+ — adult titles visible'
                  : 'Safe — adult titles hidden',
              trailing: Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(20),
                  boxShadow: store.adult
                      ? [
                          BoxShadow(
                            color: XcomixTheme.modePrimary(store.adult)
                                .withOpacity(0.45),
                            blurRadius: 12,
                            spreadRadius: 1,
                          ),
                        ]
                      : null,
                ),
                child: Switch(
                  value: store.adult,
                  activeColor: XcomixTheme.modePrimary(store.adult),
                  activeTrackColor:
                      XcomixTheme.modeSecondary(store.adult).withOpacity(0.45),
                  inactiveThumbColor: XcomixTheme.dimText,
                  inactiveTrackColor: Colors.white.withOpacity(0.12),
                  onChanged: (v) => _onContentModeChanged(context, v),
                ),
              ),
            ),
          ]),
          const SizedBox(height: 16),
        ],
        // ---- More ----
        _sectionTitle(context, 'More'),
        _groupCard(context, [
          _tile(
            context,
            icon: Icons.bookmark_outline,
            title: 'Library',
            subtitle: !countsReady
                ? 'Loading your library…'
                : bookmarkCount == 0
                    ? 'No saved titles yet'
                    : '$bookmarkCount saved ${bookmarkCount == 1 ? 'title' : 'titles'}',
            trailing:
                const Icon(Icons.chevron_right, color: XcomixTheme.dimText),
            onTap: () => onGoLibrary(context),
          ),
          _divider(context),
          _tile(
            context,
            icon: Icons.settings,
            title: 'Settings',
            subtitle: 'Reader, downloads, content and account',
            trailing:
                const Icon(Icons.chevron_right, color: XcomixTheme.dimText),
            onTap: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const SettingsScreen())),
          ),
          _divider(context),
          // Social is ONE place (v1.4.8, user 2026-11-10): a single
          // entry that opens the Social hub, where Community,
          // Messages and Leaderboard live as sections. They are
          // NOT three separate tiles here — the 7-tab bottom nav
          // felt cramped, and this list matches the 5-tab nav.
          // Same label/icon as the bottom-nav Social tab
          // (GlassNavBar: groups_outlined/groups, 'Social'), and the
          // same destination: inside MainShell this switches to the
          // Social tab instead of pushing a second hub copy.
          _tile(
            context,
            icon: Icons.groups,
            title: 'Social',
            subtitle: 'Community, messages and leaderboard',
            trailing:
                const Icon(Icons.chevron_right, color: XcomixTheme.dimText),
            onTap: () => onGoSocial(context),
          ),
          _divider(context),
          _tile(
            context,
            icon: Icons.feedback_outlined,
            title: 'Report a bug / Request a feature',
            subtitle: 'Tell us what broke or what you would like to see',
            trailing:
                const Icon(Icons.chevron_right, color: XcomixTheme.dimText),
            onTap: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const FeedbackScreen())),
          ),
          _divider(context),
          _tile(
            context,
            icon: Icons.notifications,
            title: 'Notifications',
            subtitle: 'Community activity and new chapters',
            trailing:
                const Icon(Icons.chevron_right, color: XcomixTheme.dimText),
            onTap: () =>
                pushNotifications(context, context.read<AppStore>().adult),
          ),
        ]),
        const SizedBox(height: 16),
        // ---- Account section ----
        _sectionTitle(context, 'Account'),
        _groupCard(context, [
          _tile(
            context,
            icon: Icons.sync,
            title: 'Library & history sync',
            subtitle: 'Bookmarks and history sync automatically',
          ),
        ]),
        const SizedBox(height: 12),
        NeonButton(
          label: 'Sign out',
          icon: Icons.logout,
          onPressed: () => _confirmSignOut(context),
        ),
        const SizedBox(height: 16),
        // ---- About section ----
        _sectionTitle(context, 'About'),
        _groupCard(context, [
          FutureBuilder<String>(
            future: currentAppVersionName(),
            builder: (context, snap) => _tile(
              context,
              icon: Icons.info_outline,
              title: 'Omvera',
              subtitle: snap.data != null && snap.data!.isNotEmpty
                  ? 'Every story One app · Version ${snap.data!}'
                  : 'Every story One app · Version unknown',
            ),
          ),
          _divider(context),
          _tile(
            context,
            icon: Icons.public,
            title: 'Website',
            subtitle: 'xcomix.top',
            trailing:
                const Icon(Icons.chevron_right, color: XcomixTheme.dimText),
            // The tile used to have no tap handler at all (v1.5.2) —
            // it looked tappable and did nothing.
            onTap: () => _openWebsite(context),
          ),
        ]),
      ],
    );
  }

  Future<void> _onContentModeChanged(BuildContext context, bool toAdult) async {
    if (toAdult) {
      // v1.7.5: the ONE shared 18+ dialog — same as the mode switch.
      final ok = await showAdultConfirmDialog(context);
      if (ok == true) {
        // v1.7.4: the confirm still runs first; the switch itself
        // is instant (loading screen removed).
        if (!context.mounted) return;
        await switchModeInstantly(store, ContentMode.adult);
      }
    } else {
      await switchModeInstantly(store, ContentMode.safe);
    }
  }

  /// Opens the website in the browser (see the Website tile).
  Future<void> _openWebsite(BuildContext context) async {
    final uri = Uri.parse('https://xcomix.top');
    try {
      final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!ok && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not open the website. Please try again.'),
          ),
        );
      }
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not open the website. Please try again.'),
          ),
        );
      }
    }
  }

  Future<void> _confirmSignOut(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title:
            const Text('Sign out?', style: TextStyle(color: XcomixTheme.text)),
        content: const Text(
            'Your bookmarks stay on this device as local copies.',
            style: TextStyle(color: XcomixTheme.dimText)),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Sign out')),
        ],
      ),
    );
    if (ok == true) {
      await store.logout();
    }
  }

  Widget _statCard(
      BuildContext context, IconData icon, String value, String label) {
    return Expanded(
      child: GlassPanel(
        radius: 16,
        padding: const EdgeInsets.symmetric(vertical: 14),
        child: Column(
          children: [
            Icon(icon, size: 20, color: XcomixTheme.modePrimary(store.adult)),
            const SizedBox(height: 6),
            Text(value,
                style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 16,
                    color: XcomixTheme.text)),
            const SizedBox(height: 2),
            Text(label,
                textAlign: TextAlign.center, style: XcomixTheme.microLabel),
          ],
        ),
      ),
    );
  }

  Widget _sectionTitle(BuildContext context, String title) {
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 8),
      child: Text(title.toUpperCase(), style: XcomixTheme.microLabel),
    );
  }

  Widget _groupCard(BuildContext context, List<Widget> children) {
    return GlassPanel(
      radius: 16,
      padding: EdgeInsets.zero,
      child: Column(children: children),
    );
  }

  Widget _divider(BuildContext context) {
    return Container(
      height: 1,
      margin: const EdgeInsets.only(left: 56),
      color: Colors.white.withOpacity(0.08),
    );
  }

  Widget _tile(
    BuildContext context, {
    required IconData icon,
    required String title,
    String? subtitle,
    Widget? trailing,
    VoidCallback? onTap,
    Color? iconColor,
    Color? titleColor,
  }) {
    // Mode-aware tile accent (v1.7.5 audit): cyan in safe mode,
    // ember in adult mode.
    final accent = iconColor ?? XcomixTheme.modePrimary(store.adult);
    return ListTile(
      leading: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: accent.withOpacity(0.12),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: accent.withOpacity(0.25)),
        ),
        child: Icon(icon, size: 20, color: accent),
      ),
      title: Text(title,
          style: TextStyle(
              fontWeight: FontWeight.w600,
              color: titleColor ?? XcomixTheme.text)),
      subtitle: subtitle != null
          ? Text(subtitle, style: const TextStyle(color: XcomixTheme.dimText))
          : null,
      trailing: trailing,
      onTap: onTap,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    );
  }
}

/// Reading stats (v1.8.3): reading time, day streak, chapters
/// opened and completed series. Time/streak/chapters are tracked
/// locally from this version forward (no fake backfill) and stored
/// per account; the widget is keyed by account so switching
/// accounts reloads instead of showing the previous user's numbers.
/// Completed comes from the same mode-filtered library lists the
/// Library screen uses.
class _ReadingStatsSection extends StatefulWidget {
  final AppStore store;
  const _ReadingStatsSection({super.key, required this.store});

  @override
  State<_ReadingStatsSection> createState() => _ReadingStatsSectionState();
}

class _ReadingStatsSectionState extends State<_ReadingStatsSection> {
  ReadingStats? _stats;

  @override
  void initState() {
    super.initState();
    final key =
        ReadingStatsStore.accountKey(widget.store.user, widget.store.loggedIn);
    ReadingStatsStore.load(key).then((stats) {
      if (mounted) setState(() => _stats = stats);
    });
  }

  int get _completedCount {
    final store = widget.store;
    if (store.loggedIn) {
      return store
          .serverLibraryEntries()
          .where((e) =>
              store.libraryStatusFor(e.manga.id, serverStatus: e.status) ==
              'complete')
          .length;
    }
    return store
        .guestBookmarkEntries()
        .where((e) => e.status == 'complete')
        .length;
  }

  @override
  Widget build(BuildContext context) {
    final store = widget.store;
    final accent = XcomixTheme.modePrimary(store.adult);
    final stats = _stats;
    final streak = stats?.streak() ?? 0;
    Widget card(IconData icon, String value, String label) {
      return Expanded(
        child: GlassPanel(
          radius: 16,
          padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 8),
          child: Column(
            children: [
              Icon(icon, size: 20, color: accent),
              const SizedBox(height: 6),
              Text(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 16,
                    color: XcomixTheme.text),
              ),
              const SizedBox(height: 2),
              Text(label,
                  textAlign: TextAlign.center, style: XcomixTheme.microLabel),
            ],
          ),
        ),
      );
    }

    return Entrance(
      delay: const Duration(milliseconds: 120),
      child: Column(
        key: const Key('reading-stats-section'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 8),
            child: Row(
              children: [
                const Text('READING STATS', style: XcomixTheme.microLabel),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Tracked from this version onward',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 11,
                        color: XcomixTheme.dimText.withOpacity(0.85)),
                  ),
                ),
              ],
            ),
          ),
          Row(
            children: [
              card(
                Icons.schedule,
                stats == null
                    ? '–'
                    : ReadingStats.formatTotal(stats.totalSeconds),
                'Reading time',
              ),
              const SizedBox(width: 10),
              card(
                Icons.local_fire_department_outlined,
                stats == null ? '–' : '$streak ${streak == 1 ? 'day' : 'days'}',
                'Day streak',
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              card(
                Icons.menu_book_outlined,
                stats == null ? '–' : '${stats.chaptersTracked}',
                'Chapters opened',
              ),
              const SizedBox(width: 10),
              card(
                Icons.task_alt,
                store.loggedIn && !store.libraryCountsReady
                    ? '–'
                    : '$_completedCount',
                'Completed',
              ),
            ],
          ),
          if (stats != null && stats.totalSeconds == 0)
            const Padding(
              padding: EdgeInsets.only(left: 4, top: 8),
              child: Text(
                'Open a chapter and your reading time and streak will start counting here.',
                style: TextStyle(fontSize: 12, color: XcomixTheme.dimText),
              ),
            ),
        ],
      ),
    );
  }
}
