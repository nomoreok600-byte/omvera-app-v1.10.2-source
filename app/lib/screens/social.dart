import 'package:flutter/material.dart';

import '../fx.dart';
import '../models.dart';
import '../theme.dart';
import 'community.dart';
import 'leaderboard.dart';
import 'messages.dart';

/// Social hub (v1.4.8, user 2026-11-10: "Make them in one place so
/// the bottom don't feel cramped").
///
/// Community, Messages and Leaderboard live in ONE bottom-nav tab
/// ("Social") instead of three — the nav is 5 tabs now (Home,
/// Browse, Social, Library, You), not 7. This screen is the one
/// place: a TabBar with the three sections, each one the existing
/// screen with its content and behaviour intact (the wall, the
/// ranking, the conversation list — nothing reimplemented here, the
/// sections are just hosted).
///
/// Sections keep the old nav order: Community, Leaderboard,
/// Messages. The Messages tab carries the unread badge ([msgUnread],
/// fed by MainShell, which also badges the Social nav tab itself).
/// [onSectionChanged] fires when the user switches section; MainShell
/// uses it to refresh the badge counts when the Messages section is
/// opened (the old nav refreshed them when the Messages tab was
/// tapped).
class SocialScreen extends StatefulWidget {
  /// When false (bottom-nav tab inside MainShell, which has its own
  /// AppBar) the inner AppBar is omitted. When pushed from the You
  /// screen it stays on so the back button shows. Same pattern as
  /// CommunityScreen / LeaderboardScreen / MessagesScreen.
  final bool showAppBar;

  /// Unread direct-message count, shown on the Messages section tab.
  final int msgUnread;

  /// Section to open on (0 Community, 1 Leaderboard, 2 Messages).
  final int initialSection;

  /// Called with the new section index whenever the user switches
  /// section. Null when the caller does not need it.
  final ValueChanged<int>? onSectionChanged;

  /// Test seams, forwarded to the sections (same pattern as
  /// CommunityScreen.fetchPosts / LeaderboardScreen.fetchLeaders):
  /// when supplied, the section loads from these instead of the live
  /// API call. Production passes nothing and the real calls are used.
  final Future<List<CommunityPost>> Function()? fetchPosts;
  final Future<List<LeaderboardUser>> Function()? fetchLeaders;
  final Future<List<Conversation>> Function()? fetchConversations;

  const SocialScreen({
    super.key,
    this.showAppBar = true,
    this.msgUnread = 0,
    this.initialSection = 0,
    this.onSectionChanged,
    this.fetchPosts,
    this.fetchLeaders,
    this.fetchConversations,
  });

  @override
  State<SocialScreen> createState() => _SocialScreenState();
}

class _SocialScreenState extends State<SocialScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;

  static const _labels = ['Community', 'Leaderboard', 'Messages'];

  @override
  void initState() {
    super.initState();
    _tabs = TabController(
      length: _labels.length,
      vsync: this,
      initialIndex: widget.initialSection.clamp(0, _labels.length - 1),
    );
    _tabs.addListener(() {
      // indexIsChanging is true while the tab animates after a tap;
      // index settles on the new section — report once, settled.
      if (!_tabs.indexIsChanging) {
        widget.onSectionChanged?.call(_tabs.index);
      }
    });
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: widget.showAppBar
          ? Theme.of(context).scaffoldBackgroundColor
          : Colors.transparent,
      appBar: widget.showAppBar
          ? AppBar(
              backgroundColor: Colors.transparent,
              elevation: 0,
              title: const Text('Social', style: XcomixTheme.titleMedium),
            )
          : null,
      body: Column(
        children: [
          TabBar(
            controller: _tabs,
            // Three short labels share the width; the Messages label
            // carries its unread badge inline.
            tabs: [
              for (var i = 0; i < _labels.length; i++)
                Tab(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          _labels[i],
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (i == 2 && widget.msgUnread > 0) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: XcomixTheme.crimson,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            widget.msgUnread > 9
                                ? '9+'
                                : '${widget.msgUnread}',
                            textScaler: MediaQuery.textScalerOf(context)
                                .clamp(maxScaleFactor: 1.15),
                            style: const TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w800,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
            ],
          ),
          Expanded(
            child: TabBarView(
              controller: _tabs,
              children: [
                CommunityScreen(
                    showAppBar: false, fetchPosts: widget.fetchPosts),
                LeaderboardScreen(
                    showAppBar: false, fetchLeaders: widget.fetchLeaders),
                MessagesScreen(
                  showAppBar: false,
                  fetchConversations: widget.fetchConversations,
                  // Pushed hub: no bottom nav below, no lift needed.
                  // Tab hub: lift the compose FAB above the
                  // floating nav (v1.10.2).
                  fabBottomClearance:
                      widget.showAppBar ? 0 : kFloatingNavClearance,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
