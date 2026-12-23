import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../api.dart';
import '../fx.dart';
import '../models.dart';
import '../social_api.dart';
import '../store.dart';
import '../theme.dart';
import '../widgets.dart';
import 'messages.dart';
import 'settings.dart';

/// The profile model lives in lib/models.dart (Agent A, v1.4.6):
/// a single `PublicProfile` shared by SocialApi, this screen and the
/// tests. Stats are nullable there on purpose — a stat the backend
/// does not return is OMITTED by this screen, never shown as a
/// placeholder 0. (Reconciled by the v1.4.6 QA gate: B's local
/// PublicProfile + dynamic dispatch were deleted; see
/// V146-ASSEMBLY-NOTES.md.)

/// The profile operations this screen needs. Implemented by
/// [_SocialApiUserProfileService] in production; fakes implement it in
/// tests so no network is ever touched there.
abstract class UserProfileService {
  Future<PublicProfile> fetchPublicProfile(String username);
  Future<({bool following, int followers})> followUser(String username);
  Future<({bool following, int followers})> unfollowUser(String username);
}

/// Public profile screen: avatar/initial, username, public stats,
/// Follow / Unfollow + Message actions.
///
/// Guests can open it and see public stats; Follow / Message prompt
/// sign-in. When the username is the signed-in user's own, the screen
/// renders in own-profile mode: stats plus a Settings entry, no
/// Follow / Message buttons. No manga content, no email, no source
/// names anywhere on this screen.
class UserProfileScreen extends StatefulWidget {
  final String username;

  /// Injected in tests (fake service, no network). When null the
  /// screen builds the SocialApi-backed service from the app store.
  final UserProfileService? profileService;

  const UserProfileScreen({
    super.key,
    required this.username,
    this.profileService,
  });

  @override
  State<UserProfileScreen> createState() => _UserProfileScreenState();
}

class _UserProfileScreenState extends State<UserProfileScreen> {
  late final UserProfileService _service;
  PublicProfile? _profile;
  bool _loading = true;
  bool _failed = false;
  bool _notFound = false;
  String? _loadError;
  bool _followBusy = false;

  @override
  void initState() {
    super.initState();
    _service = widget.profileService ??
        _SocialApiUserProfileService(
          tokenProvider: context.read<AppStore>().api.tokenProvider,
        );
    _load();
  }

  bool get _loggedIn => context.read<AppStore>().loggedIn;

  bool get _isOwnProfile {
    final me =
        '${context.read<AppStore>().user?['username'] ?? ''}'.trim();
    return me.isNotEmpty &&
        me.toLowerCase() == widget.username.trim().toLowerCase();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _failed = false;
      _notFound = false;
      _loadError = null;
    });
    try {
      final profile = await _service.fetchPublicProfile(widget.username);
      if (!mounted) return;
      setState(() {
        _profile = profile;
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      final msg = e.message.toLowerCase();
      final notFound = e.status == 404 ||
          msg.contains('not found') ||
          msg.contains('no such user');
      setState(() {
        _loading = false;
        _notFound = notFound;
        _failed = !notFound;
        _loadError = userFacingError(e.message);
      });
      if (!notFound) context.read<AppStore>().noteLoadFailed();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _failed = true;
        _loadError = userFacingError(e);
      });
      context.read<AppStore>().noteLoadFailed();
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
    ).then((_) {
      // A guest may have signed in from the sheet: reload so the
      // follow state (and the buttons) reflect the signed-in user.
      if (mounted && _loggedIn) _load();
    });
  }

  Future<void> _toggleFollow() async {
    final profile = _profile;
    if (profile == null || _followBusy) return;
    if (!_loggedIn) {
      _showAuthSheet();
      return;
    }
    setState(() => _followBusy = true);
    try {
      final result = profile.isFollowing
          ? await _service.unfollowUser(profile.username)
          : await _service.followUser(profile.username);
      if (!mounted) return;
      setState(() {
        _profile = profile.copyWith(
          isFollowing: result.following,
          followers: result.followers,
        );
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(userFacingError(e.message) ??
                'Could not update follow. Please try again.')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(userFacingError(e) ??
                'Could not update follow. Please try again.')),
      );
    } finally {
      if (mounted) setState(() => _followBusy = false);
    }
  }

  /// Opens the thread with this user. The thread screen itself is the
  /// "new thread" flow: opening it with no prior messages shows an
  /// empty thread, and sending the first message there creates the
  /// conversation server-side (existing send path — no new endpoint).
  /// When the profile carries no user id, an existing conversation
  /// with this username is looked up first so the thread opens on
  /// the right id; otherwise the username is used as the id.
  Future<void> _openMessage() async {
    final profile = _profile;
    if (profile == null) return;
    if (!_loggedIn) {
      _showAuthSheet();
      return;
    }
    var userId = profile.id;
    if (userId.isEmpty) {
      userId = await _resolveUserId(profile.username) ?? profile.username;
    }
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => MessageThreadScreen(
          userId: userId,
          username: profile.username,
        ),
      ),
    );
  }

  Future<String?> _resolveUserId(String username) async {
    try {
      final social = SocialApi(
          tokenProvider: context.read<AppStore>().api.tokenProvider);
      final convs = await social.fetchConversations();
      for (final c in convs) {
        if (c.username.toLowerCase() == username.toLowerCase()) {
          return c.userId;
        }
      }
    } catch (_) {
      // Best effort only: the caller falls back to the username.
    }
    return null;
  }

  void _openSettings() {
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const SettingsScreen()),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Watch login state so signing in from the auth sheet swaps the
    // guest buttons for the real Follow / Message actions. Also
    // mode-aware (v1.7.5 audit): a mode switch rebuilds the screen.
    final store = context.watch<AppStore>();
    final adult = store.adult;
    final accent = XcomixTheme.modePrimary(adult);
    final own = _isOwnProfile;
    // No explicit Scaffold background (v1.7.5 audit): the theme's
    // mode-aware scaffoldBackgroundColor applies.
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        iconTheme: IconThemeData(color: accent),
        title: Text(widget.username, style: XcomixTheme.titleMedium),
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        color: accent,
        backgroundColor:
            adult ? XcomixTheme.adultPanel : XcomixTheme.panel,
        child: _loading
            ? ListView(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
                children: const [
                  ShimmerBox(width: 96, height: 96, radius: 48),
                  SizedBox(height: 16),
                  ShimmerBox(width: 180, height: 22, radius: 8),
                  SizedBox(height: 16),
                  ShimmerBox(width: double.infinity, height: 64, radius: 16),
                  SizedBox(height: 12),
                  ShimmerBox(width: double.infinity, height: 52, radius: 16),
                ],
              )
            : _notFound
                ? ListView(
                    padding: const EdgeInsets.all(16),
                    children: [
                      EmptyState(
                        message: 'User not found',
                        detail:
                            'No member with the username "${widget.username}" exists.',
                        onRetry: _load,
                      ),
                    ],
                  )
                : _failed || _profile == null
                    ? ListView(
                        padding: const EdgeInsets.all(16),
                        children: [
                          EmptyState(
                            message: "This profile isn't available right now",
                            detail: _loadError,
                            onRetry: _load,
                          ),
                        ],
                      )
                    : ListView(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                        children: [
                          const Text('PROFILE',
                              style: XcomixTheme.microLabel),
                          const SizedBox(height: 14),
                          Entrance(child: _header(_profile!)),
                          const SizedBox(height: 12),
                          if (own) _settingsButton() else _actions(_profile!),
                        ],
                      ),
      ),
    );
  }

  Widget _header(PublicProfile p) {
    final initial =
        p.username.isNotEmpty ? p.username[0].toUpperCase() : '?';
    final stats = <Widget>[
      if (p.followers != null) _stat('${p.followers}', 'Followers'),
      if (p.following != null) _stat('${p.following}', 'Following'),
      if (p.score != null) _stat('${p.score}', 'Score'),
      if (p.rank != null) _stat('#${p.rank}', 'Rank'),
    ];
    // Second row (v1.5.2): comments / reviews / library were
    // returned by GET /api/users/:username all along but never
    // shown — the screen rendered only the four stats above.
    final activityStats = <Widget>[
      if (p.comments != null) _stat('${p.comments}', 'Comments'),
      if (p.reviews != null) _stat('${p.reviews}', 'Reviews'),
      if (p.library != null) _stat('${p.library}', 'Library'),
    ];
    return GlassPanel(
      radius: 16,
      padding: const EdgeInsets.all(20),
      child: Column(
        children: [
          CircleAvatar(
            radius: 40,
            backgroundColor: context.read<AppStore>().adult
                ? XcomixTheme.adultPanel
                : XcomixTheme.panel,
            child: Text(
              initial,
              style: const TextStyle(
                  fontSize: 32,
                  fontWeight: FontWeight.w800,
                  color: XcomixTheme.crimson),
            ),
          ),
          const SizedBox(height: 14),
          Text(
            p.username,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w800,
              color: XcomixTheme.text,
            ),
          ),
          // Bio (v1.5.2): returned by the backend but dropped by the
          // screen — a profile with a bio showed none of it.
          if (p.bio.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              p.bio,
              textAlign: TextAlign.center,
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 14,
                color: XcomixTheme.dimText,
                height: 1.4,
              ),
            ),
          ],
          if (stats.isNotEmpty) ...[
            const SizedBox(height: 18),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: stats.map((s) => Expanded(child: s)).toList(),
            ),
          ],
          if (activityStats.isNotEmpty) ...[
            const SizedBox(height: 14),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children:
                  activityStats.map((s) => Expanded(child: s)).toList(),
            ),
          ],
        ],
      ),
    );
  }

  Widget _stat(String value, String label) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          value,
          style: const TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w800,
            color: XcomixTheme.text,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          label,
          style: const TextStyle(fontSize: 12, color: XcomixTheme.dimText),
        ),
      ],
    );
  }

  Widget _actions(PublicProfile p) {
    final following = p.isFollowing;
    return Row(
      children: [
        Expanded(
          child: following
              ? _outlineButton(
                  label: 'Unfollow',
                  icon: Icons.person_remove_outlined,
                  onPressed: _followBusy ? null : _toggleFollow,
                )
              : NeonButton(
                  label: 'Follow',
                  icon: Icons.person_add_outlined,
                  onPressed: _followBusy ? null : _toggleFollow,
                  isLoading: _followBusy,
                ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: _outlineButton(
            label: 'Message',
            icon: Icons.mail_outlined,
            onPressed: _openMessage,
          ),
        ),
      ],
    );
  }

  Widget _outlineButton({
    required String label,
    required IconData icon,
    required VoidCallback? onPressed,
  }) {
    final enabled = onPressed != null;
    return SizedBox(
      height: 52,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: Colors.white.withOpacity(0.06),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: XcomixTheme.crimson.withOpacity(0.6)),
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onPressed,
            borderRadius: BorderRadius.circular(16),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon,
                    size: 20,
                    color: enabled ? XcomixTheme.text : XcomixTheme.dimText),
                const SizedBox(width: 8),
                Text(
                  label,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                    color: enabled ? XcomixTheme.text : XcomixTheme.dimText,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _settingsButton() {
    return SizedBox(
      width: double.infinity,
      child: _outlineButton(
        label: 'Settings',
        icon: Icons.settings_outlined,
        onPressed: _openSettings,
      ),
    );
  }
}

/// Production [UserProfileService]: delegates to `SocialApi`
/// with direct typed calls (no dynamic dispatch — the methods exist
/// on SocialApi since v1.4.6, Agent A).
class _SocialApiUserProfileService implements UserProfileService {
  final SocialApi _social;

  _SocialApiUserProfileService({required TokenProvider tokenProvider})
      : _social = SocialApi(tokenProvider: tokenProvider);

  @override
  Future<PublicProfile> fetchPublicProfile(String username) =>
      _social.fetchPublicProfile(username);

  @override
  Future<({bool following, int followers})> followUser(String username) =>
      _social.followUser(username);

  @override
  Future<({bool following, int followers})> unfollowUser(
          String username) =>
      _social.unfollowUser(username);
}
