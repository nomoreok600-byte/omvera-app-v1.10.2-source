import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../fx.dart';
import '../store.dart';
import '../theme.dart';

/// Welcome guide (rebuilt v1.10.0): all five sections — Anime,
/// Movies & TV, Microdrama, Manga and Novels (canonical order
/// v1.10.2) — the media
/// switcher, unified search, library/history/continue,
/// downloads, comments, notifications and account sync.
/// Shown on fresh installs, and once as a what's-new for
/// existing users after the v1.10.0 update (versioned seen-flag
/// in the store). Always skippable. Re-viewable any time from
/// Settings ("View welcome guide"), reached from You.
class OnboardingScreen extends StatefulWidget {
  /// True on first run / what's-new: finishing marks the guide
  /// seen and the app rebuilds into the main shell. False when
  /// re-viewed from Settings: finishing just pops back.
  final bool firstRun;

  /// True when an existing user is seeing the updated guide after
  /// an app update (first page says what's new).
  final bool whatsNew;

  const OnboardingScreen(
      {super.key, this.firstRun = true, this.whatsNew = false});

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  final _page = PageController();
  int _index = 0;

  List<_OnboardingPage> get _pages => [
        _OnboardingPage(
          icon: Icons.auto_stories_outlined,
          accent: XcomixTheme.crimson,
          title: widget.whatsNew
              ? "What's new in Omvera"
              : 'Omvera — Every story. One app.',
          body: 'Anime, movies, microdramas, manga and novels — '
              'five worlds of stories in one beautiful app made '
              'for your phone. This quick tour shows you around.',
          chips: const ['Anime', 'Movies', 'Drama', 'Manga', 'Novels'],
        ),
        const _OnboardingPage(
          icon: Icons.swap_horiz,
          accent: XcomixTheme.violet,
          title: 'One switch changes everything',
          body: 'The switcher on your Profile changes the whole app '
              'instantly — home, browse, search, library and '
              'history follow the section you pick. In Manga, a '
              'separate pill switches the content mode.',
          chips: [
            'Anime | Movies | Drama',
            'Manga | Novels',
            'Mode switch in Manga'
          ],
        ),
        const _OnboardingPage(
          icon: Icons.play_circle_outline,
          accent: XcomixTheme.crimson,
          title: 'Watch: Anime, Movies & Drama',
          body: 'Watch anime episodes, movies and TV, and bite-size '
              'microdramas made for quick sessions. Continue '
              'watching picks up right where you left off, '
              'episode by episode.',
          chips: ['Anime', 'Movies & TV', 'Microdrama', 'Continue watching'],
        ),
        const _OnboardingPage(
          icon: Icons.menu_book_outlined,
          accent: Color(0xFF9A8CF5),
          title: 'Read: Manga & Novels',
          body: 'Follow manga and manhwa chapter by chapter, or sink '
              'into webnovels with a reader tuned for long '
              'sessions. Your place is saved automatically, down '
              'to the page.',
          chips: ['Manga & manhwa', 'Webnovels', 'Auto-saved place'],
        ),
        const _OnboardingPage(
          icon: Icons.search,
          accent: XcomixTheme.violet,
          title: 'One search for everything',
          body: 'Search looks the same in every section, with recent '
              'searches and trending suggestions. Switch section '
              'and search again — results always match where '
              'you are.',
          chips: ['Recent searches', 'Trending', 'Per-section results'],
        ),
        const _OnboardingPage(
          icon: Icons.bookmark_add_outlined,
          accent: Color(0xFF9A8CF5),
          title: 'Your library, your way',
          body: 'Every section has its own bookmarks and history. '
              'Set a status — Reading or Watching, Plan, '
              'Completed, Dropped — and continue reading or '
              'watching from exactly where you stopped.',
          chips: ['Bookmarks', 'Statuses', 'History', 'Continue'],
        ),
        const _OnboardingPage(
          icon: Icons.download_outlined,
          accent: XcomixTheme.cyan,
          title: 'Downloads & notifications',
          body: 'Where downloads are supported, save chapters and '
              'episodes for offline and manage storage in your '
              'library. Turn on notifications and Omvera tells '
              'you when new chapters and episodes land.',
          chips: ['Offline where supported', 'New chapter alerts', 'Episode alerts'],
        ),
        const _OnboardingPage(
          icon: Icons.cloud_done_outlined,
          accent: XcomixTheme.violet,
          title: 'Guest or account — your choice',
          body: 'Browse and build your library as a guest, or create '
              'a free account so your library, history and '
              'progress sync across devices. You can replay this '
              'guide any time from Settings.',
          chips: ['Guest mode', 'Free account', 'Sync everywhere'],
        ),
      ];

  Future<void> _finish() async {
    if (widget.firstRun) {
      await context.read<AppStore>().markOnboardingSeen();
      // The store notifies and the app rebuilds into the main shell;
      // nothing else to do here.
    } else if (mounted) {
      Navigator.of(context).maybePop();
    }
  }

  void _next() {
    if (_index == _pages.length - 1) {
      _finish();
    } else {
      _page.nextPage(
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOut,
      );
    }
  }

  @override
  void dispose() {
    _page.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pages = _pages;
    final last = _index == pages.length - 1;
    // No explicit Scaffold background: the theme's mode-aware
    // scaffoldBackgroundColor applies (matters when the guide is
    // re-viewed from Settings in adult mode).
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Row(
              children: [
                if (_index > 0)
                  TextButton.icon(
                    key: const Key('onboarding-back'),
                    onPressed: () => _page.previousPage(
                      duration: const Duration(milliseconds: 300),
                      curve: Curves.easeOut,
                    ),
                    icon: const Icon(Icons.arrow_back, size: 18),
                    label: const Text('Back'),
                    style: TextButton.styleFrom(
                      foregroundColor: XcomixTheme.dimText,
                      textStyle:
                          const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  )
                else
                  const SizedBox(width: 88),
                Expanded(
                  child: Text(
                    '${_index + 1} of ${pages.length}',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: XcomixTheme.dimText,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                TextButton(
                  key: const Key('onboarding-skip'),
                  onPressed: _finish,
                  child: const Text(
                    'Skip',
                    style: TextStyle(
                      color: XcomixTheme.dimText,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
            Expanded(
              child: PageView.builder(
                controller: _page,
                itemCount: pages.length,
                onPageChanged: (i) => setState(() => _index = i),
                itemBuilder: (_, i) => _buildPage(pages[i]),
              ),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: List.generate(
                pages.length,
                (i) => AnimatedContainer(
                  duration: const Duration(milliseconds: 250),
                  width: i == _index ? 24 : 8,
                  height: 8,
                  margin: const EdgeInsets.symmetric(horizontal: 4),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(4),
                    color: i == _index
                        ? pages[_index].accent
                        : Colors.white.withOpacity(0.2),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 24),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: SizedBox(
                width: double.infinity,
                child: NeonButton(
                  label: last ? 'Start exploring' : 'Next',
                  icon: last ? Icons.play_arrow : Icons.arrow_forward,
                  onPressed: _next,
                ),
              ),
            ),
            const SizedBox(height: 24),
          ],
        ),
      ),
    );
  }

  Widget _buildPage(_OnboardingPage page) {
    // Adult mode keeps its ember identity for the icon ring.
    final adult = context.read<AppStore>().adult;
    final accent = adult ? XcomixTheme.ember : page.accent;
    return SingleChildScrollView(
      padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 8),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          AnimatedLogo(
            adult: adult,
            logoSize: 48,
            fontSize: 24,
            letterSpacing: 3.0,
          ),
          const SizedBox(height: 36),
          TweenAnimationBuilder<double>(
            key: ValueKey('guide-icon-${page.title}'),
            tween: Tween(begin: 0.82, end: 1.0),
            duration: const Duration(milliseconds: 420),
            curve: Curves.easeOutBack,
            builder: (_, scale, child) =>
                Transform.scale(scale: scale, child: child),
            child: Container(
            width: 104,
            height: 104,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: RadialGradient(
                colors: [
                  accent.withOpacity(0.28),
                  accent.withOpacity(0.06),
                ],
              ),
              border: Border.all(color: accent.withOpacity(0.45), width: 1.6),
              boxShadow: [
                BoxShadow(color: accent.withOpacity(0.30), blurRadius: 28),
              ],
            ),
            child: Icon(page.icon, size: 46, color: accent),
            ),
          ),
          const SizedBox(height: 30),
          Text(
            page.title,
            textAlign: TextAlign.center,
            style: XcomixTheme.displayLarge.copyWith(fontSize: 26),
          ),
          const SizedBox(height: 14),
          Text(
            page.body,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: XcomixTheme.dimText,
              fontSize: 15,
              height: 1.6,
            ),
          ),
          const SizedBox(height: 22),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final chip in page.chips)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    color: accent.withOpacity(0.10),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: accent.withOpacity(0.35)),
                  ),
                  child: Text(chip,
                      style: TextStyle(
                          color: accent,
                          fontSize: 12,
                          fontWeight: FontWeight.w700)),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _OnboardingPage {
  final IconData icon;
  final Color accent;
  final String title;
  final String body;
  final List<String> chips;

  const _OnboardingPage({
    required this.icon,
    required this.accent,
    required this.title,
    required this.body,
    this.chips = const [],
  });
}
