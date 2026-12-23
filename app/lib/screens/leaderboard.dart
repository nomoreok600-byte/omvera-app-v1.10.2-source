import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../api.dart';
import '../fx.dart';
import '../models.dart';
import '../profile_nav.dart';
import '../store.dart';
import '../theme.dart';
import '../widgets.dart';

/// "1 follower" / "2 followers": counts read with their noun, never
/// the bare plural ("1 followers" — audit part 2).
String _count(int n, String singular) => '$n $singular${n == 1 ? '' : 's'}';

/// Leaderboard: full top-50 ranking of members by activity
/// (comments, reviews, followers and library size).
///
/// Split out of the Community page (v1.4.5): the wall and the ranking
/// are separate destinations now. The data, ranking logic and
/// [XcomixApi.fetchLeaderboard] call are unchanged — only the
/// presentation/navigation moved. Shows REAL data; an empty state
/// appears only when the backend genuinely has nothing yet — never
/// fake data, never a "coming soon" placeholder.
class LeaderboardScreen extends StatefulWidget {
  /// When false (bottom-nav tab inside MainShell, which has its own
  /// AppBar) the inner AppBar is omitted.
  final bool showAppBar;

  /// Test seam: when supplied, the screen loads from this instead of
  /// the live [XcomixApi.fetchLeaderboard] call. Production passes
  /// nothing and the real API call is used.
  final Future<List<LeaderboardUser>> Function()? fetchLeaders;

  const LeaderboardScreen(
      {super.key, this.showAppBar = true, this.fetchLeaders});

  @override
  State<LeaderboardScreen> createState() => _LeaderboardScreenState();
}

class _LeaderboardScreenState extends State<LeaderboardScreen> {
  final _scroll = ScrollController();
  List<LeaderboardUser> _leaders = [];
  bool _loading = true;
  bool _leadersFailed = false;

  @override
  void initState() {
    super.initState();
    TabScrollTop.register(2, _scroll);
    _load();
  }

  @override
  void dispose() {
    TabScrollTop.unregister(2, _scroll);
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _leadersFailed = false;
    });
    List<LeaderboardUser> leaders = [];
    var leadersFailed = false;
    try {
      leaders = widget.fetchLeaders != null
          ? await widget.fetchLeaders!()
          : await context.read<AppStore>().api.fetchLeaderboard();
    } catch (_) {
      leadersFailed = true;
    }
    if (!mounted) return;
    setState(() {
      _leaders = leaders.take(50).toList();
      _leadersFailed = leadersFailed;
      _loading = false;
    });
    // Re-probe connectivity so the offline banner appears promptly
    // when the device is offline (v1.4.1 offline fix).
    if (leadersFailed) {
      context.read<AppStore>().noteLoadFailed();
    }
  }

  @override
  Widget build(BuildContext context) {
    // Mode-aware accents (v1.7.5 audit): watches the store so a mode
    // switch rebuilds the screen.
    final adult = context.watch<AppStore>().adult;
    final accent = XcomixTheme.modePrimary(adult);
    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: widget.showAppBar
          ? AppBar(
              backgroundColor: Colors.transparent,
              elevation: 0,
              title: const Text('Leaderboard', style: XcomixTheme.titleMedium),
            )
          : null,
      body: RefreshIndicator(
        onRefresh: _load,
        color: accent,
        backgroundColor: adult ? XcomixTheme.adultPanel : XcomixTheme.panel,
        child: ListView(
          controller: _scroll,
          padding:
              const EdgeInsets.fromLTRB(16, 8, 16, 32 + kFloatingNavClearance),
          children: [
            const Text('TOP MEMBERS', style: XcomixTheme.microLabel),
            const SizedBox(height: 6),
            const Text(
              'Leaderboard',
              style: XcomixTheme.displayMedium,
            ),
            const SizedBox(height: 4),
            const Text(
              'Ranked by comments, reviews, followers and library size.',
              style: TextStyle(fontSize: 13, color: XcomixTheme.dimText),
            ),
            const SizedBox(height: 14),
            if (_loading)
              for (var i = 0; i < 5; i++)
                const Padding(
                  padding: EdgeInsets.only(bottom: 10),
                  child: ShimmerBox(
                      width: double.infinity, height: 64, radius: 16),
                )
            else if (_leadersFailed || _leaders.isEmpty)
              EmptyState(
                icon: Icons.emoji_events_outlined,
                message: _leadersFailed
                    ? "The leaderboard isn't available right now"
                    : 'No members ranked yet.',
                detail: _leadersFailed
                    ? 'Check your connection and try again.'
                    : null,
                onRetry: _load,
                actionLabel: _leadersFailed ? 'Retry' : 'Refresh',
              )
            else
              GlassPanel(
                radius: 16,
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Column(
                  children: [
                    for (var i = 0; i < _leaders.length; i++) ...[
                      if (i > 0)
                        Divider(
                          height: 1,
                          color: Colors.white.withOpacity(0.06),
                          indent: 16,
                          endIndent: 16,
                        ),
                      Entrance(
                        delay: Duration(milliseconds: (i % 10) * 40),
                        child: _leaderboardRow(_leaders[i]),
                      ),
                    ],
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _leaderboardRow(LeaderboardUser u) {
    // The whole row opens the member's public profile. There is no
    // other action on a row, so nothing else competes with the tap.
    return InkWell(
      onTap: () => openUserProfile(context, u.username),
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: [
            SizedBox(
              width: 36,
              child: Text(
                '${u.rank}',
                style: XcomixTheme.titleMedium
                    .copyWith(fontSize: 18, color: XcomixTheme.crimson),
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    u.username,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: XcomixTheme.titleMedium.copyWith(fontSize: 15),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${_count(u.comments, 'comment')} · ${_count(u.reviews, 'review')} · ${_count(u.followers, 'follower')}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: XcomixTheme.dimText,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '${u.score} pts',
              style: TextStyle(
                color: XcomixTheme.modePrimary(context.read<AppStore>().adult),
                fontWeight: FontWeight.w700,
                fontSize: 13,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
