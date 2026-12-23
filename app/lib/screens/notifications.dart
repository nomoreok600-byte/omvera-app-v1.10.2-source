import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../api.dart';
import '../fx.dart';
import '../models.dart';
import '../offline_banner.dart';
import '../social_api.dart';
import '../store.dart';
import '../theme.dart';
import '../widgets.dart';
import 'detail.dart';
import 'messages.dart';
import 'social.dart';

/// One notification for the signed-in user.
///
/// Parsing is tolerant: the thin backend's exact shape is not final yet,
/// so title/body/read accept the flat and nested shapes the old website
/// used. The title is derived from `type` when the backend sends no
/// title — types are the live table's values ('new_chapter') plus the
/// ones this backend creates ('comment_reply', 'post_reply', 'post_like',
/// 'message').
///
/// [mangaKey]/[chapterKey] are the string keys the backend row carries
/// (manga_key/chapter_key, migration 003) — v1.5.2: they used to be
/// dropped at parse time, so a new-chapter row's tap could only mark
/// it read and never open the title. The legacy numeric manga_id/
/// chapter_id columns are deliberately NOT used here: they are old
/// site ids, not catalog keys, and cannot open a title.
class NotificationItem {
  final String id;
  final String type;
  final String title;
  final String body;
  final String? createdAt;
  final bool read;
  final String mangaKey;
  final String chapterKey;

  NotificationItem({
    required this.id,
    required this.type,
    required this.title,
    required this.body,
    this.createdAt,
    this.read = false,
    this.mangaKey = '',
    this.chapterKey = '',
  });

  factory NotificationItem.fromJson(Map<String, dynamic> j) {
    final type = '${j['type'] ?? ''}';
    final rawTitle = j['title'];
    final title = rawTitle != null && '$rawTitle'.isNotEmpty
        ? '$rawTitle'
        : switch (type) {
            'new_chapter' => 'New chapter',
            'comment_reply' => 'Reply to your comment',
            'post_reply' => 'Reply to your post',
            'post_like' => 'Post liked',
            'message' => 'New message',
            'follow' => 'New follower',
            _ => 'Notification',
          };
    return NotificationItem(
      id: '${j['id'] ?? ''}',
      type: type,
      title: title,
      body: '${j['body'] ?? j['message'] ?? ''}',
      createdAt: j['created_at'] != null ? '${j['created_at']}' : null,
      read: j['is_read'] == true || j['read'] == true,
      mangaKey: '${j['manga_key'] ?? ''}',
      chapterKey: '${j['chapter_key'] ?? ''}',
    );
  }

  NotificationItem copyWith({bool? read}) => NotificationItem(
        id: id,
        type: type,
        title: title,
        body: body,
        createdAt: createdAt,
        read: read ?? this.read,
        mangaKey: mangaKey,
        chapterKey: chapterKey,
      );
}

/// The title a notification row opens, or null when the row has no
/// title to open. Only 'new_chapter' rows carry one (via [mangaKey]):
/// message/follow/like rows carry no actor or title id in the server
/// row — only a human sentence ("alice sent you a message") — so
/// they cannot route anywhere without a backend change (see report).
/// The Manga carries the notification's message as its title: the
/// row has no other title text, and the detail screen replaces the
/// hero with the fetched title once it loads (its AppBar title is
/// the passed title, ellipsized to one line).
Manga? detailMangaForNotification(NotificationItem n) {
  if (n.type != 'new_chapter') return null;
  if (n.mangaKey.isEmpty) return null;
  return Manga(
    id: n.mangaKey,
    slug: '',
    title: n.body.isNotEmpty ? n.body : n.title,
    coverUrl: '',
    status: '',
    type: '',
    // Derive from the source key (v1.8.2): hardcoding false let
    // an adult row open (and bookmark) as safe.
    isAdult: historySourceKeyIsAdult(sourceKeyFromMangaId(n.mangaKey)),
  );
}

/// Notifications: the signed-in user's real activity (replies, likes,
/// messages, new chapters). Tapping a row marks it read; a new-chapter
/// row ALSO opens the title's detail screen (v1.5.2 — the tap used to
/// be a dead end that only cleared the dot). Other rows have no title
/// to open (see [detailMangaForNotification]). Shows a real empty
/// state only when the user genuinely has no notifications — never
/// fake rows.

/// Push Notifications once, opaquely (v1.10.1, hardened v1.10.2).
/// Double-tapping the bell/tile during the transition used to
/// stack a second NotificationsScreen over the first — states
/// ghosted through each other and the title doubled. The guard
/// makes a second push impossible, and the route paints a
/// full-screen opaque fill behind the sliding page so the
/// previous route can never bleed in at the edges.
bool _notificationsRouteOpen = false;

Future<void> pushNotifications(BuildContext context, bool adult) async {
  if (_notificationsRouteOpen) return;
  _notificationsRouteOpen = true;
  final bg = adult ? XcomixTheme.adultBackground : XcomixTheme.background;
  try {
    await Navigator.of(context).push(
      PageRouteBuilder(
        opaque: true,
        barrierColor: bg,
        transitionDuration: const Duration(milliseconds: 280),
        reverseTransitionDuration: const Duration(milliseconds: 240),
        pageBuilder: (_, __, ___) => const NotificationsScreen(),
        transitionsBuilder: (_, animation, __, child) {
          final slide = Tween<Offset>(
            begin: const Offset(0.06, 0),
            end: Offset.zero,
          ).animate(CurvedAnimation(
            parent: animation,
            curve: Curves.easeOutCubic,
            reverseCurve: Curves.easeInCubic,
          ));
          return Stack(
            fit: StackFit.expand,
            children: [
              ColoredBox(color: bg),
              SlideTransition(position: slide, child: child),
            ],
          );
        },
      ),
    );
  } finally {
    _notificationsRouteOpen = false;
  }
}

class NotificationsScreen extends StatefulWidget {
  /// Test seam: when supplied, the screen loads from this instead of
  /// the live [SocialApi.fetchNotifications] call. Production passes
  /// nothing and the real API call is used. (Same pattern as
  /// CommunityScreen.fetchPosts / LeaderboardScreen.fetchLeaders.)
  final Future<List<NotificationItem>> Function()? fetchNotifications;

  /// Test seams for the mutating actions (same pattern as
  /// [fetchNotifications]); production uses SocialApi.
  final Future<int> Function()? clearAllNotifications;
  final Future<void> Function(String id)? deleteNotification;
  final Future<void> Function()? markAllRead;

  const NotificationsScreen({
    super.key,
    this.fetchNotifications,
    this.clearAllNotifications,
    this.deleteNotification,
    this.markAllRead,
  });

  @override
  State<NotificationsScreen> createState() => _NotificationsScreenState();
}

class _NotificationsScreenState extends State<NotificationsScreen> {
  late final SocialApi _social;
  List<NotificationItem> _items = [];
  bool _loading = true;
  // True after the first load settles (success OR failure). The
  // spinner is a COLD-load state only (v1.10.2): once anything
  // has loaded, a refresh keeps the current empty/error/list on
  // screen instead of swapping states back and forth.
  bool _hasLoaded = false;
  bool _failed = false;
  String? _loadError;
  bool _wasLoggedIn = false;
  // Load generation: a stale load finishing after a newer one must
  // never overwrite state (skeleton/empty/list layering bug).
  int _loadGen = 0;
  bool _openingTarget = false;

  @override
  void initState() {
    super.initState();
    _social =
        SocialApi(tokenProvider: context.read<AppStore>().api.tokenProvider);
    // Seed from the CURRENT auth state (v1.10.2 root-cause fix):
    // this used to start false even for a signed-in user, so the
    // first build after the initial load settled saw
    // "just signed in" and fired a SECOND load — flipping an
    // empty state back to the loading skeleton and then to empty
    // again, which read as states overlapping/ghosting.
    _wasLoggedIn = context.read<AppStore>().loggedIn;
    _load();
  }

  Future<void> _load() async {
    final gen = ++_loadGen;
    if (!context.read<AppStore>().loggedIn) {
      setState(() => _loading = false);
      return;
    }
    // Spinner only on a cold load (nothing has ever loaded). A
    // refresh keeps whatever is on screen — list, empty or
    // error — until the new result lands in one swap.
    if (!_hasLoaded && !_loading) {
      setState(() {
        _loading = true;
        _failed = false;
        _loadError = null;
      });
    }
    try {
      final items = widget.fetchNotifications != null
          ? await widget.fetchNotifications!()
          : await _social.fetchNotifications();
      if (!mounted || gen != _loadGen) return;
      setState(() {
        _items = items;
        _loading = false;
        _hasLoaded = true;
        _failed = false;
        _loadError = null;
      });
    } on ApiException catch (e) {
      if (!mounted || gen != _loadGen) return;
      setState(() {
        _loading = false;
        _hasLoaded = true;
        // Keep existing items on a failed refresh; error state is
        // only for a cold load with nothing to show.
        _failed = _items.isEmpty;
        _loadError = userFacingError(e.message);
      });
      context.read<AppStore>().noteLoadFailed();
    } catch (e) {
      if (!mounted || gen != _loadGen) return;
      setState(() {
        _loading = false;
        _hasLoaded = true;
        _failed = _items.isEmpty;
        _loadError = userFacingError(e);
      });
      context.read<AppStore>().noteLoadFailed();
    }
  }

  /// Explicit Retry/Refresh tap from the empty/error state: show
  /// the cold spinner (one state swap), unlike pull-to-refresh
  /// which keeps the current state under its own indicator.
  void _retry() {
    setState(() {
      _hasLoaded = false;
      _failed = false;
      _loadError = null;
      _loading = true;
    });
    _load();
  }

  Future<void> _markRead(NotificationItem n) async {
    if (!n.read) {
      setState(() {
        _items = _items
            .map((x) => x.id == n.id ? x.copyWith(read: true) : x)
            .toList();
      });
      // Fire-and-forget: the row already looks read, and routing
      // must not wait on the network (on a slow connection the
      // mark-read round-trip would stall the tap by seconds).
      final store = context.read<AppStore>();
      unawaited(_social
          .markNotificationRead(n.id)
          .then((_) => store.bumpNotificationsChanged())
          .catchError((_) {}));
    }
    _openTarget(n);
  }

  /// Tap routing (v1.8.5): every type opens its logical place.
  /// new_chapter -> series detail; message -> Messages;
  /// post_like/post_reply -> Community; comment_reply -> Community
  /// (the row carries no manga key for comments); follow -> Social;
  /// announcement/other -> mark read only.
  void _openTarget(NotificationItem n) {
    if (!mounted || _openingTarget) return;
    _openingTarget = true;
    // Release after the push transition so a double-tap cannot
    // stack two copies of Messages/Social/detail.
    Future.delayed(const Duration(milliseconds: 600), () {
      if (mounted) _openingTarget = false;
    });
    switch (n.type) {
      case 'new_chapter':
        _openDetail(n);
      case 'message':
        Navigator.of(context).push(
          MaterialPageRoute(
              builder: (_) => const MessagesScreen(showAppBar: true)),
        );
      case 'post_like':
      case 'post_reply':
      case 'comment_reply':
        Navigator.of(context).push(
          MaterialPageRoute(
              builder: (_) =>
                  const SocialScreen(showAppBar: true, initialSection: 0)),
        );
      case 'follow':
        Navigator.of(context).push(
          MaterialPageRoute(
              builder: (_) =>
                  const SocialScreen(showAppBar: true, initialSection: 1)),
        );
      default:
        break;
    }
  }

  /// Opens the title's detail screen for a new-chapter row; a no-op
  /// for every other row type (no title id to open — see
  /// [detailMangaForNotification]).
  void _openDetail(NotificationItem n) {
    final manga = detailMangaForNotification(n);
    if (manga == null || !mounted) return;
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => DetailScreen(manga: manga)),
    );
  }

  Future<void> _markAllRead() async {
    if (!_items.any((n) => !n.read)) return;
    setState(() {
      _items = _items.map((n) => n.copyWith(read: true)).toList();
    });
    try {
      if (widget.markAllRead != null) {
        await widget.markAllRead!();
      } else {
        await _social.markAllNotificationsRead();
      }
      if (mounted) context.read<AppStore>().bumpNotificationsChanged();
    } catch (_) {
      // Best-effort; a reload restores truth.
    }
  }

  /// Clear ALL notifications for real (v1.8.5): server delete +
  /// local list + badge to zero. Optimistic with restore on
  /// failure so the user never sees a fake empty list.
  Future<void> _clearAll() async {
    if (_items.isEmpty) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        icon: Container(
          width: 52,
          height: 52,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: XcomixTheme.crimson.withOpacity(0.14),
            border: Border.all(color: XcomixTheme.crimson.withOpacity(0.35)),
          ),
          child: const Icon(
            Icons.delete_sweep_outlined,
            size: 26,
            color: XcomixTheme.crimson,
          ),
        ),
        title: const Text('Clear all notifications?',
            textAlign: TextAlign.center, style: XcomixTheme.titleMedium),
        content: const Text(
          'Every notification will be deleted. This cannot be undone.',
          textAlign: TextAlign.center,
          style: TextStyle(color: XcomixTheme.dimText),
        ),
        actionsAlignment: MainAxisAlignment.center,
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('notifications-clear-confirm'),
            onPressed: () => Navigator.of(ctx).pop(true),
            style: FilledButton.styleFrom(
              backgroundColor: XcomixTheme.crimson,
              foregroundColor: Colors.white,
            ),
            child: const Text('Clear all'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final previous = _items;
    setState(() => _items = []);
    try {
      if (widget.clearAllNotifications != null) {
        await widget.clearAllNotifications!();
      } else {
        await _social.clearAllNotifications();
      }
      if (mounted) context.read<AppStore>().bumpNotificationsChanged();
    } catch (_) {
      if (!mounted) return;
      setState(() => _items = previous);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not clear notifications. Please try again.'),
        ),
      );
    }
  }

  Future<void> _deleteOne(NotificationItem n) async {
    final previous = _items;
    setState(() => _items = _items.where((x) => x.id != n.id).toList());
    try {
      if (widget.deleteNotification != null) {
        await widget.deleteNotification!(n.id);
      } else {
        await _social.deleteNotification(n.id);
      }
      if (mounted) context.read<AppStore>().bumpNotificationsChanged();
    } catch (_) {
      if (!mounted) return;
      setState(() => _items = previous);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not delete that notification.'),
        ),
      );
    }
  }

  void _showAuthSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      // Mode-aware sheet (v1.7.5 audit): adultPanel in adult mode,
      // background2 in safe mode.
      backgroundColor: context.read<AppStore>().adult
          ? XcomixTheme.adultPanel
          : XcomixTheme.background2,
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

  /// Text scale clamp for fixed-size chrome (AppBar, pills, meta
  /// rows): body/title text still scales with the system font and
  /// wraps, but one-line labels cannot blow their containers out at
  /// a 2.0x system font (same 1.15-1.3 clamps as NeonPill/NeonButton).
  TextScaler _clamp(BuildContext context, double max) =>
      MediaQuery.textScalerOf(context).clamp(maxScaleFactor: max);

  static const _groupOrder = ['Today', 'Yesterday', 'This week', 'Earlier'];

  /// Items bucketed by calendar day, server order kept inside each
  /// bucket. A missing/unparseable [NotificationItem.createdAt] (and
  /// anything older than six days) lands in 'Earlier' — never dropped
  /// and never guessed into 'Today'. Day math is done on UTC
  /// date-only values so a DST shift cannot turn yesterday into a
  /// 23-hour "today".
  Map<String, List<NotificationItem>> _grouped() {
    final now = DateTime.now();
    final today = DateTime.utc(now.year, now.month, now.day);
    final groups = <String, List<NotificationItem>>{
      for (final label in _groupOrder) label: [],
    };
    for (final n in _items) {
      final parsed = DateTime.tryParse(n.createdAt ?? '')?.toLocal();
      final String label;
      if (parsed == null) {
        label = 'Earlier';
      } else {
        final day = DateTime.utc(parsed.year, parsed.month, parsed.day);
        final diff = today.difference(day).inDays;
        label = diff <= 0
            ? 'Today'
            : diff == 1
                ? 'Yesterday'
                : diff <= 6
                    ? 'This week'
                    : 'Earlier';
      }
      groups[label]!.add(n);
    }
    groups.removeWhere((_, items) => items.isEmpty);
    return groups;
  }

  IconData _typeIcon(String type) => switch (type) {
        'new_chapter' => Icons.auto_stories_outlined,
        'message' => Icons.chat_bubble_outline_rounded,
        'post_like' => Icons.favorite_border_rounded,
        'comment_reply' || 'post_reply' => Icons.reply_rounded,
        'follow' => Icons.person_add_alt_1_outlined,
        'announcement' => Icons.campaign_outlined,
        _ => Icons.notifications_outlined,
      };

  String _typeLabel(String type) => switch (type) {
        'new_chapter' => 'New chapter',
        'message' => 'Message',
        'post_like' => 'Like',
        'comment_reply' || 'post_reply' => 'Reply',
        'follow' => 'Follower',
        'announcement' => 'Announcement',
        _ => 'Notification',
      };

  /// Per-type avatar tint, kept inside the app palette: violet in
  /// safe mode / crimson in adult mode ([XcomixTheme.modeSecondary])
  /// carries most types, crimson/magenta mark likes, and the mode
  /// primary (cyan / ember) marks messages.
  Color _typeColor(String type, bool adult) => switch (type) {
        'message' => XcomixTheme.modePrimary(adult),
        'post_like' => XcomixTheme.crimson,
        'follow' => adult ? XcomixTheme.ember : XcomixTheme.violet,
        _ => XcomixTheme.modeSecondary(adult),
      };

  /// Whether tapping the row goes somewhere (mirrors [_openTarget]);
  /// drives the trailing chevron so a dead-end row never promises a
  /// destination it does not have.
  bool _isRoutable(NotificationItem n) => switch (n.type) {
        'new_chapter' => n.mangaKey.isNotEmpty,
        'message' ||
        'post_like' ||
        'post_reply' ||
        'comment_reply' ||
        'follow' =>
          true,
        _ => false,
      };

  /// Compact glass-circle AppBar action. Icon + tooltip only — the
  /// old "Mark all read" / "Clear all" text buttons crowded the
  /// title off narrow screens; the labelled mark-all action lives
  /// in the summary header below instead.
  Widget _appBarAction({
    Key? key,
    required IconData icon,
    required String tooltip,
    required Color color,
    required VoidCallback onPressed,
  }) {
    return Padding(
      padding: const EdgeInsets.only(left: 4),
      child: IconButton(
        key: key,
        tooltip: tooltip,
        onPressed: onPressed,
        icon: Icon(icon, size: 21),
        color: color,
        style: IconButton.styleFrom(
          backgroundColor: Colors.white.withOpacity(0.07),
          side: BorderSide(color: Colors.white.withOpacity(0.12)),
          fixedSize: const Size(42, 42),
          padding: EdgeInsets.zero,
        ),
      ),
    );
  }

  /// The ONE state this screen is in (v1.10.2). Derived in one
  /// place and rendered with a single switch — there is no
  /// AnimatedSwitcher, crossfade or stacked state anywhere in
  /// this screen, so two states can never paint at once.
  _NotifState _stateFor(bool loggedIn) {
    if (!loggedIn) return _NotifState.signIn;
    if (_loading && !_hasLoaded) return _NotifState.loading;
    if (_failed && _items.isEmpty) return _NotifState.error;
    if (_items.isEmpty) return _NotifState.empty;
    return _NotifState.list;
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AppStore>();
    // If the user signs in from this screen's prompt, load now.
    // _wasLoggedIn is seeded in initState, so this only fires on
    // a real signed-out -> signed-in transition, never after the
    // initial load (the old double-load ghosting bug).
    if (store.loggedIn && !_wasLoggedIn) {
      _wasLoggedIn = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _load();
      });
    } else if (!store.loggedIn) {
      _wasLoggedIn = false;
    }
    final adult = store.adult;
    final unread = _items.where((n) => !n.read).length;
    final hasUnread = unread > 0;
    final bg = adult ? XcomixTheme.adultBackground : XcomixTheme.background;
    final state = _stateFor(store.loggedIn);
    // Single opaque Scaffold (v1.10.2): solid background, solid
    // AppBar, body BELOW the bar. No extendBodyBehindAppBar and
    // no BackdropFilter — the old frosted bar sampled whatever
    // was behind the route (the home header) during the push
    // transition, which bled through as a doubled title/edges.
    return Scaffold(
      backgroundColor: bg,
      appBar: AppBar(
        backgroundColor: bg,
        elevation: 0,
        scrolledUnderElevation: 0,
        iconTheme: IconThemeData(color: XcomixTheme.modePrimary(adult)),
        title: Text(
          'Notifications',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textScaler: _clamp(context, 1.3),
          style: XcomixTheme.titleMedium,
        ),
        actions: [
          if (store.loggedIn && hasUnread)
            _appBarAction(
              icon: Icons.done_all_rounded,
              tooltip: 'Mark all read',
              color: XcomixTheme.modePrimary(adult),
              onPressed: _markAllRead,
            ),
          if (store.loggedIn && _items.isNotEmpty)
            _appBarAction(
              key: const Key('notifications-clear-all'),
              icon: Icons.delete_sweep_outlined,
              tooltip: 'Clear all',
              color: XcomixTheme.crimson,
              onPressed: _clearAll,
            ),
          const SizedBox(width: 8),
        ],
      ),
      body: AuroraBackground(
        child: Column(
          children: [
            // Offline banner (v1.3.2) above the notifications content.
            OfflineBanner(onRetry: _load),
            Expanded(
              child: switch (state) {
                _NotifState.signIn => KeyedSubtree(
                    key: const Key('notifications-state-sign-in'),
                    child: _signInState(adult),
                  ),
                _NotifState.loading => KeyedSubtree(
                    key: const Key('notifications-state-loading'),
                    child: Center(
                      child: CircularProgressIndicator(
                        color: XcomixTheme.modePrimary(adult),
                      ),
                    ),
                  ),
                _NotifState.error => _refreshable(
                    adult,
                    KeyedSubtree(
                      key: const Key('notifications-state-error'),
                      child: _errorState(),
                    ),
                  ),
                _NotifState.empty => _refreshable(
                    adult,
                    KeyedSubtree(
                      key: const Key('notifications-state-empty'),
                      child: _emptyState(),
                    ),
                  ),
                _NotifState.list => _refreshable(
                    adult,
                    KeyedSubtree(
                      key: const Key('notifications-state-list'),
                      child: _groupedList(adult, unread),
                    ),
                  ),
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _refreshable(bool adult, Widget child) {
    return RefreshIndicator(
      onRefresh: _load,
      color: XcomixTheme.modePrimary(adult),
      backgroundColor: adult ? XcomixTheme.adultPanel : XcomixTheme.panel,
      child: child,
    );
  }

  Widget _signInState(bool adult) {
    final accent = XcomixTheme.modeSecondary(adult);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: GlassPanel(
            radius: 24,
            padding: const EdgeInsets.all(28),
            glowColor: accent,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Entrance(
                  child: Container(
                    width: 64,
                    height: 64,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: accent.withOpacity(0.14),
                      border: Border.all(color: accent.withOpacity(0.35)),
                    ),
                    child: Icon(
                      Icons.notifications_outlined,
                      size: 30,
                      color: accent,
                    ),
                  ),
                ),
                const SizedBox(height: 18),
                Text(
                  'Stay in the loop',
                  textAlign: TextAlign.center,
                  textScaler: _clamp(context, 1.3),
                  style: const TextStyle(
                    fontSize: 19,
                    fontWeight: FontWeight.w800,
                    color: XcomixTheme.text,
                  ),
                ),
                const SizedBox(height: 8),
                const Text(
                  'Sign in to see your notifications.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 14, color: XcomixTheme.dimText),
                ),
                const SizedBox(height: 6),
                const Text(
                  'Replies, likes, messages and new chapters '
                  'will appear here.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.4,
                    color: XcomixTheme.dimText,
                  ),
                ),
                const SizedBox(height: 22),
                SizedBox(
                  width: double.infinity,
                  child: NeonButton(
                    label: 'Sign in',
                    icon: Icons.login,
                    onPressed: _showAuthSheet,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // No skeleton anywhere in this screen (v1.10.2, user: the
  // skeleton cards ghosted over the empty state). Cold load is a
  // plain spinner; empty and error are their own single states.
  Widget _emptyState() {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 48, 16, 32),
      children: [
        EmptyState(
          icon: Icons.notifications_none_outlined,
          message:
              'No notifications yet — community activity will appear here',
          onRetry: _retry,
          actionLabel: 'Refresh',
        ),
      ],
    );
  }

  Widget _errorState() {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 48, 16, 32),
      children: [
        EmptyState(
          icon: Icons.cloud_off_outlined,
          message: "Notifications aren't available right now",
          detail: _loadError,
          onRetry: _retry,
          actionLabel: 'Retry',
        ),
      ],
    );
  }

  Widget _groupedList(bool adult, int unread) {
    final entries = <_Entry>[
      (kind: _EntryKind.summary, label: '', count: 0, item: null),
      for (final group in _grouped().entries) ...[
        (
          kind: _EntryKind.header,
          label: group.key,
          count: group.value.length,
          item: null
        ),
        for (final n in group.value)
          (kind: _EntryKind.item, label: '', count: 0, item: n),
      ],
    ];
    return ListView.builder(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
      itemCount: entries.length,
      itemBuilder: (_, i) {
        final entry = entries[i];
        return switch (entry.kind) {
          _EntryKind.summary => _summaryHeader(adult, unread),
          _EntryKind.header => _groupHeader(
              entry.label,
              entry.count,
              adult,
              // First header sits closer to the summary card.
              top: i == 1 ? 20 : 24,
            ),
          _EntryKind.item => Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: _dismissibleRow(entry.item!, adult),
            ),
        };
      },
    );
  }

  /// Unread summary + the labelled mark-all-read action (the AppBar
  /// carries the same action as an icon; this is the discoverable,
  /// readable one that used to crowd the title).
  Widget _summaryHeader(bool adult, int unread) {
    final accent = XcomixTheme.modeSecondary(adult);
    final hasUnread = unread > 0;
    return GlassPanel(
      radius: 22,
      padding: const EdgeInsets.all(16),
      glowColor: hasUnread ? accent : null,
      fillColor: accent.withOpacity(hasUnread ? 0.10 : 0.05),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(15),
                  color: accent.withOpacity(0.16),
                  border: Border.all(color: accent.withOpacity(0.35)),
                ),
                child: Icon(
                  hasUnread
                      ? Icons.notifications_active_outlined
                      : Icons.notifications_none_outlined,
                  size: 23,
                  color: accent,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      hasUnread ? '$unread unread' : 'All caught up',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textScaler: _clamp(context, 1.3),
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                        color: XcomixTheme.text,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      hasUnread
                          ? '${_items.length} total · newest first'
                          : '${_items.length} total · '
                              'nothing needs your attention',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textScaler: _clamp(context, 1.3),
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: XcomixTheme.dimText,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (hasUnread) ...[
            const SizedBox(height: 14),
            SizedBox(
              height: 42,
              child: FilledButton.icon(
                onPressed: _markAllRead,
                icon: const Icon(Icons.done_all_rounded, size: 18),
                label: Text(
                  'Mark all read',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textScaler: _clamp(context, 1.3),
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                style: FilledButton.styleFrom(
                  backgroundColor: accent,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _groupHeader(String label, int count, bool adult,
      {required double top}) {
    final accent = XcomixTheme.modeSecondary(adult);
    return Padding(
      padding: EdgeInsets.fromLTRB(4, top, 4, 10),
      child: Row(
        children: [
          Container(
            width: 3,
            height: 14,
            decoration: BoxDecoration(
              color: accent,
              borderRadius: BorderRadius.circular(999),
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textScaler: _clamp(context, 1.3),
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w800,
                letterSpacing: 1.4,
                color: XcomixTheme.text,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
            decoration: BoxDecoration(
              color: Colors.white.withOpacity(0.07),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: Colors.white.withOpacity(0.10)),
            ),
            child: Text(
              '$count',
              textScaler: _clamp(context, 1.15),
              style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: XcomixTheme.dimText,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Container(height: 1, color: Colors.white.withOpacity(0.08)),
          ),
        ],
      ),
    );
  }

  Widget _dismissibleRow(NotificationItem n, bool adult) {
    return Dismissible(
      key: ValueKey('notif-${n.id}'),
      direction: DismissDirection.endToStart,
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 18),
        decoration: BoxDecoration(
          color: XcomixTheme.crimson.withOpacity(0.9),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.delete_outline_rounded, color: Colors.white),
            const SizedBox(width: 6),
            Text(
              'Delete',
              maxLines: 1,
              textScaler: _clamp(context, 1.3),
              style: const TextStyle(
                fontWeight: FontWeight.w700,
                color: Colors.white,
              ),
            ),
          ],
        ),
      ),
      onDismissed: (_) => _deleteOne(n),
      child: _row(n, adult),
    );
  }

  Widget _row(NotificationItem n, bool adult) {
    final accent = XcomixTheme.modeSecondary(adult);
    final typeColor = _typeColor(n.type, adult);
    final time = timeAgo(n.createdAt);
    final routable = _isRoutable(n);
    return Semantics(
      button: true,
      label: '${n.title}${n.read ? '' : ', unread'}'
          '${time.isEmpty ? '' : ', $time'}',
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(20),
          boxShadow: n.read
              ? null
              : [
                  BoxShadow(
                    color: accent.withOpacity(0.18),
                    blurRadius: 18,
                    offset: const Offset(0, 6),
                  ),
                ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(20),
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: () => _markRead(n),
              borderRadius: BorderRadius.circular(20),
              child: Ink(
                decoration: BoxDecoration(
                  // Unread rows carry an accent-tinted glass fill +
                  // accent border; read rows settle back to plain
                  // glass so the eye lands on what is new.
                  color: n.read
                      ? Colors.white.withOpacity(0.055)
                      : accent.withOpacity(0.10),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: n.read
                        ? Colors.white.withOpacity(0.10)
                        : accent.withOpacity(0.45),
                    width: n.read ? 1 : 1.2,
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(10, 14, 14, 14),
                  child: IntrinsicHeight(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // Unread accent bar in its own reserved slot
                        // (transparent when read, so rows never shift
                        // or paint over text).
                        Container(
                          width: 4,
                          margin: const EdgeInsets.symmetric(vertical: 2),
                          decoration: BoxDecoration(
                            color: n.read ? Colors.transparent : accent,
                            borderRadius: BorderRadius.circular(999),
                          ),
                        ),
                        const SizedBox(width: 10),
                        // Type icon in a colored glass avatar; read
                        // rows desaturate to dim glass.
                        Align(
                          alignment: Alignment.topCenter,
                          child: Container(
                            width: 44,
                            height: 44,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(14),
                              color: n.read
                                  ? Colors.white.withOpacity(0.06)
                                  : typeColor.withOpacity(0.16),
                              border: Border.all(
                                color: n.read
                                    ? Colors.white.withOpacity(0.10)
                                    : typeColor.withOpacity(0.35),
                              ),
                            ),
                            child: Icon(
                              _typeIcon(n.type),
                              size: 21,
                              color: n.read ? XcomixTheme.dimText : typeColor,
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(
                                    child: Text(
                                      n.title,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontWeight: n.read
                                            ? FontWeight.w600
                                            : FontWeight.w800,
                                        fontSize: 14.5,
                                        height: 1.25,
                                        color: n.read
                                            ? XcomixTheme.text.withOpacity(0.82)
                                            : XcomixTheme.text,
                                      ),
                                    ),
                                  ),
                                  // Unread dot in a reserved slot —
                                  // time lives in the meta row below,
                                  // so title/time/dot can never
                                  // overlap at 360px or large fonts.
                                  const SizedBox(width: 8),
                                  Container(
                                    width: 8,
                                    height: 8,
                                    margin: const EdgeInsets.only(top: 5),
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color:
                                          n.read ? Colors.transparent : accent,
                                      boxShadow: n.read
                                          ? null
                                          : [
                                              BoxShadow(
                                                color: accent.withOpacity(0.7),
                                                blurRadius: 8,
                                              ),
                                            ],
                                    ),
                                  ),
                                ],
                              ),
                              if (n.body.isNotEmpty) ...[
                                const SizedBox(height: 4),
                                Text(
                                  n.body,
                                  maxLines: 3,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13,
                                    height: 1.4,
                                    color: n.read
                                        ? XcomixTheme.dimText.withOpacity(0.8)
                                        : XcomixTheme.dimText,
                                  ),
                                ),
                              ],
                              const SizedBox(height: 8),
                              Row(
                                children: [
                                  Flexible(
                                    child: Text.rich(
                                      TextSpan(
                                        children: [
                                          TextSpan(
                                            text: _typeLabel(n.type),
                                            style: TextStyle(
                                              fontWeight: FontWeight.w700,
                                              color: n.read
                                                  ? XcomixTheme.dimText
                                                  : typeColor,
                                            ),
                                          ),
                                          if (time.isNotEmpty)
                                            TextSpan(
                                              text: ' · $time',
                                              style: const TextStyle(
                                                color: XcomixTheme.dimText,
                                              ),
                                            ),
                                        ],
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      textScaler: _clamp(context, 1.3),
                                      style: const TextStyle(fontSize: 11.5),
                                    ),
                                  ),
                                  if (routable) ...[
                                    const SizedBox(width: 4),
                                    Icon(
                                      Icons.chevron_right_rounded,
                                      size: 18,
                                      color:
                                          XcomixTheme.dimText.withOpacity(0.6),
                                    ),
                                  ],
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The single render state of the notifications screen.
enum _NotifState { signIn, loading, error, empty, list }

/// One row of the grouped notifications list: the summary header, a
/// date-group header, or a notification itself.
enum _EntryKind { summary, header, item }

typedef _Entry = ({
  _EntryKind kind,
  String label,
  int count,
  NotificationItem? item,
});
