import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../api.dart';
import '../fx.dart';
import '../profile_nav.dart';
import '../social_api.dart';
import '../store.dart';
import '../theme.dart';
import '../widgets.dart';

/// A community wall post.
///
/// Parsing is tolerant: the thin backend's exact post shape is not final
/// yet, so author/body/likes accept both nested (`user: {}`) and flat
/// shapes. `liked` is whether the signed-in user liked this post.
class CommunityPost {
  final String id;
  final String username;
  final String avatarUrl;
  final String body;
  final String imageUrl;
  final String? parentId;
  final String? createdAt;
  final int likes;
  final bool liked;

  CommunityPost({
    required this.id,
    required this.username,
    this.avatarUrl = '',
    required this.body,
    this.imageUrl = '',
    this.parentId,
    this.createdAt,
    this.likes = 0,
    this.liked = false,
  });

  factory CommunityPost.fromJson(Map<String, dynamic> j) {
    final user = j['user'] as Map?;
    return CommunityPost(
      id: '${j['id'] ?? ''}',
      username: '${user?['username'] ?? j['username'] ?? 'deleted-user'}',
      avatarUrl: '${user?['avatar_url'] ?? j['avatar_url'] ?? ''}',
      body: '${j['body'] ?? j['text'] ?? ''}',
      imageUrl: '${j['image_url'] ?? ''}',
      parentId: j['parent_id'] != null ? '${j['parent_id']}' : null,
      createdAt: j['created_at'] != null ? '${j['created_at']}' : null,
      likes: int.tryParse('${j['likes'] ?? j['like_count'] ?? 0}') ?? 0,
      liked: j['liked'] == true || j['liked'] == 1,
    );
  }

  CommunityPost copyWith({int? likes, bool? liked}) => CommunityPost(
        id: id,
        username: username,
        avatarUrl: avatarUrl,
        body: body,
        imageUrl: imageUrl,
        parentId: parentId,
        createdAt: createdAt,
        likes: likes ?? this.likes,
        liked: liked ?? this.liked,
      );
}

/// Community: wall posts with composer, likes and replies. Shows REAL
/// data; an empty state appears only when the backend genuinely has
/// nothing yet — never fake data, never a "coming soon" placeholder.
///
/// The leaderboard lives on its own screen now (see
/// screens/leaderboard.dart, reached from the bottom navigation) —
/// this page is the wall only.
class CommunityScreen extends StatefulWidget {
  /// When false (bottom-nav tab inside MainShell, which has its own
  /// AppBar) the inner AppBar is omitted. When pushed from the You
  /// screen it stays on so the back button shows.
  final bool showAppBar;

  /// Test seam: when supplied, the screen loads from this instead of
  /// the live [SocialApi.fetchCommunityPosts] call. Production passes
  /// nothing and the real API call is used. (Same pattern as
  /// LeaderboardScreen.fetchLeaders.)
  final Future<List<CommunityPost>> Function()? fetchPosts;

  const CommunityScreen({super.key, this.showAppBar = true, this.fetchPosts});

  @override
  State<CommunityScreen> createState() => _CommunityScreenState();
}

class _CommunityScreenState extends State<CommunityScreen> {
  late final SocialApi _social;
  List<CommunityPost> _posts = [];
  bool _loading = true;
  bool _postsFailed = false;
  String? _postsError;

  final _scroll = ScrollController();
  final _composer = TextEditingController();
  final _composerFocus = FocusNode();
  CommunityPost? _replyTo;
  bool _posting = false;
  final _liking = <String>{};

  @override
  void initState() {
    super.initState();
    TabScrollTop.register(2, _scroll);
    _social =
        SocialApi(tokenProvider: context.read<AppStore>().api.tokenProvider);
    _load();
  }

  @override
  void dispose() {
    TabScrollTop.unregister(2, _scroll);
    _scroll.dispose();
    _composer.dispose();
    _composerFocus.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _postsFailed = false;
      _postsError = null;
    });
    List<CommunityPost> posts = [];
    var postsFailed = false;
    String? postsError;
    try {
      posts = widget.fetchPosts != null
          ? await widget.fetchPosts!()
          : await _social.fetchCommunityPosts();
    } on ApiException catch (e) {
      postsFailed = true;
      postsError = userFacingError(e.message);
    } catch (e) {
      postsFailed = true;
      postsError = userFacingError(e);
    }
    if (!mounted) return;
    setState(() {
      _posts = posts;
      _postsFailed = postsFailed;
      _postsError = postsError;
      _loading = false;
    });
    // Re-probe connectivity so the offline banner appears promptly
    // when the device is offline (v1.4.1 offline fix).
    if (postsFailed) {
      context.read<AppStore>().noteLoadFailed();
    }
  }

  Future<void> _post() async {
    final text = _composer.text.trim();
    if (text.isEmpty || _posting) return;
    setState(() => _posting = true);
    try {
      await _social.createCommunityPost(text, parentId: _replyTo?.id);
      if (!mounted) return;
      _composer.clear();
      setState(() => _replyTo = null);
      await _load();
    } on ApiException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(userFacingError(e.message) ??
                'Could not post. Please try again.')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(
                userFacingError(e) ?? 'Could not post. Please try again.')),
      );
    } finally {
      if (mounted) setState(() => _posting = false);
    }
  }

  Future<void> _toggleLike(CommunityPost p) async {
    if (_liking.contains(p.id)) return;
    setState(() => _liking.add(p.id));
    try {
      final r = p.liked
          ? await _social.unlikeCommunityPost(p.id)
          : await _social.likeCommunityPost(p.id);
      if (!mounted) return;
      setState(() {
        _posts = _posts
            .map((x) =>
                x.id == p.id ? x.copyWith(likes: r.likes, liked: r.liked) : x)
            .toList();
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(userFacingError(e.message) ??
                'Could not like this post. Please try again.')),
      );
    } catch (e) {
      // Same as _post: any non-API failure (a broken like response,
      // a client error) must show the friendly message, never crash
      // the tap handler and never leak raw exception text.
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(userFacingError(e) ??
                'Could not like this post. Please try again.')),
      );
    } finally {
      if (mounted) setState(() => _liking.remove(p.id));
    }
  }

  void _startReply(CommunityPost p) {
    setState(() => _replyTo = p);
    _composerFocus.requestFocus();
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

  /// Top-level posts (newest first) with their replies grouped beneath.
  List<CommunityPost> get _topLevel =>
      _posts.where((p) => p.parentId == null).toList();

  /// Replies grouped by parent id, oldest first within each parent.
  /// Built fresh per build from [_posts] so a refetch never leaves a
  /// stale grouping behind.
  Map<String, List<CommunityPost>> get _childrenByParent {
    final map = <String, List<CommunityPost>>{};
    for (final p in _posts) {
      final parent = p.parentId;
      if (parent == null) continue;
      (map[parent] ??= []).add(p);
    }
    for (final list in map.values) {
      list.sort((a, b) => '${a.createdAt}'.compareTo('${b.createdAt}'));
    }
    return map;
  }

  /// A post's reply subtree, rendered recursively: a reply to a reply
  /// used to vanish (only direct children of a top-level post were
  /// rendered, so legacy nested replies never appeared), and replies
  /// had no Reply button, so nesting could never be created from the
  /// app either. Indent grows one step per level, capped at two steps
  /// so a deep thread never slides off the screen.
  List<Widget> _replyWidgets(
    CommunityPost parent,
    Map<String, List<CommunityPost>> children, [
    int depth = 1,
  ]) {
    final out = <Widget>[];
    for (final r in children[parent.id] ?? const <CommunityPost>[]) {
      out.add(
        // One 28dp step per level, capped at two steps (56dp total):
        // deeper replies keep rendering at the same indent instead
        // of sliding off the screen.
        Padding(
          padding: EdgeInsets.only(left: depth <= 2 ? 28 : 0, top: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _postCard(r),
              ..._replyWidgets(r, children, depth + 1),
            ],
          ),
        ),
      );
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AppStore>();
    final loggedIn = store.loggedIn;
    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: widget.showAppBar
          ? AppBar(
              backgroundColor: Colors.transparent,
              elevation: 0,
              title: const Text('Community', style: XcomixTheme.titleMedium),
            )
          : null,
      body: RefreshIndicator(
        onRefresh: _load,
        color: XcomixTheme.modePrimary(store.adult),
        backgroundColor:
            store.adult ? XcomixTheme.adultPanel : XcomixTheme.panel,
        child: ListView(
          controller: _scroll,
          padding:
              const EdgeInsets.fromLTRB(16, 8, 16, 32 + kFloatingNavClearance),
          children: [
            const Text('COMMUNITY WALL', style: XcomixTheme.microLabel),
            const SizedBox(height: 6),
            const Text(
              'Posts',
              style: XcomixTheme.displayMedium,
            ),
            const SizedBox(height: 14),
            if (!loggedIn)
              GlassPanel(
                padding: const EdgeInsets.all(16),
                child: Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Sign in to post, like and reply.',
                        style:
                            TextStyle(color: XcomixTheme.dimText, fontSize: 14),
                      ),
                    ),
                    const SizedBox(width: 12),
                    SizedBox(
                      width: 110,
                      child: NeonButton(
                        label: 'Sign in',
                        icon: Icons.login,
                        onPressed: _showAuthSheet,
                      ),
                    ),
                  ],
                ),
              )
            else if (!_postsFailed)
              _composerBox(),
            const SizedBox(height: 14),
            if (_loading)
              for (var i = 0; i < 3; i++)
                const Padding(
                  padding: EdgeInsets.only(bottom: 10),
                  child: ShimmerBox(
                      width: double.infinity, height: 92, radius: 16),
                )
            else if (_postsFailed)
              EmptyState(
                icon: Icons.forum_outlined,
                message: "Community posts aren't available right now",
                detail: _postsError,
                onRetry: _load,
              )
            else if (_posts.isEmpty)
              const EmptyState(
                icon: Icons.forum_outlined,
                message: 'No community posts yet — be the first to post.',
              )
            else
              for (var i = 0; i < _topLevel.length; i++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Entrance(
                    delay: Duration(milliseconds: (i % 8) * 40),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _postCard(_topLevel[i]),
                        ..._replyWidgets(_topLevel[i], _childrenByParent),
                      ],
                    ),
                  ),
                ),
          ],
        ),
      ),
    );
  }

  Widget _composerBox() {
    // Mode-aware "Replying to" label (v1.7.5 audit).
    final accent = XcomixTheme.modePrimary(context.read<AppStore>().adult);
    return GlassPanel(
      radius: 16,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_replyTo != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Replying to ${_replyTo!.username}',
                      style: TextStyle(
                        color: accent,
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                      ),
                    ),
                  ),
                  InkWell(
                    onTap: () => setState(() => _replyTo = null),
                    child: const Icon(Icons.close,
                        size: 18, color: XcomixTheme.dimText),
                  ),
                ],
              ),
            ),
          TextField(
            controller: _composer,
            focusNode: _composerFocus,
            minLines: 2,
            maxLines: 5,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(
              hintText: 'Share something with the community…',
              border: OutlineInputBorder(
                borderRadius: BorderRadius.all(Radius.circular(16)),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerRight,
            child: SizedBox(
              width: 120,
              height: 44,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: XcomixTheme.crimson,
                  borderRadius: BorderRadius.circular(12),
                  boxShadow: [
                    BoxShadow(
                      color: XcomixTheme.crimson.withOpacity(0.28),
                      blurRadius: 16,
                    ),
                  ],
                ),
                child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    onTap: _posting ? null : _post,
                    borderRadius: BorderRadius.circular(12),
                    child: Center(
                      child: _posting
                          ? const ShimmerBox(width: 20, height: 20, radius: 10)
                          : Text(
                              _replyTo != null ? 'Reply' : 'Post',
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 15,
                                color: Colors.white,
                              ),
                            ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _postCard(CommunityPost p) {
    final initial = p.username.isNotEmpty ? p.username[0].toUpperCase() : '?';
    final loggedIn = context.read<AppStore>().loggedIn;
    // Mode-aware accents (v1.7.5 audit): like icon/count in ember
    // in adult mode, cyan in safe mode; avatar on the mode panel.
    final accent = XcomixTheme.modePrimary(context.read<AppStore>().adult);
    final panel = context.read<AppStore>().adult
        ? XcomixTheme.adultPanel
        : XcomixTheme.panel;
    return GlassPanel(
      radius: 16,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              InkWell(
                onTap: () => openUserProfile(context, p.username),
                borderRadius: BorderRadius.circular(16),
                child: CircleAvatar(
                  radius: 16,
                  backgroundColor: panel,
                  child: Text(
                    initial,
                    style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                        color: XcomixTheme.crimson),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: InkWell(
                  onTap: () => openUserProfile(context, p.username),
                  borderRadius: BorderRadius.circular(4),
                  child: Text(
                    p.username,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 14,
                      color: XcomixTheme.text,
                    ),
                  ),
                ),
              ),
              if (p.createdAt != null && p.createdAt!.isNotEmpty) ...[
                // Gap between the (ellipsized) username and the time:
                // without it a long username runs straight into the
                // timestamp (audit part 2).
                const SizedBox(width: 8),
                Text(
                  timeAgo(p.createdAt),
                  style: const TextStyle(
                    fontSize: 12,
                    color: XcomixTheme.dimText,
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 10),
          Text(
            p.body,
            style: const TextStyle(
              fontSize: 14,
              color: XcomixTheme.text,
              height: 1.4,
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              InkWell(
                onTap: loggedIn ? () => _toggleLike(p) : _showAuthSheet,
                borderRadius: BorderRadius.circular(8),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                  child: Row(
                    children: [
                      Icon(
                        p.liked ? Icons.thumb_up : Icons.thumb_up_outlined,
                        size: 16,
                        color: p.liked ? accent : XcomixTheme.dimText,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        '${p.likes}',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight:
                              p.liked ? FontWeight.w700 : FontWeight.w400,
                          color: p.liked ? accent : XcomixTheme.dimText,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 16),
              // Replies can be replied to as well (v1.5.2): the old
              // `if (!isReply)` gate hid the button on every reply,
              // so a nested thread could never be started from the
              // app — and legacy nested replies had nowhere to go.
              InkWell(
                onTap: loggedIn ? () => _startReply(p) : _showAuthSheet,
                borderRadius: BorderRadius.circular(8),
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                  child: Row(
                    children: [
                      Icon(Icons.reply, size: 16, color: XcomixTheme.dimText),
                      SizedBox(width: 5),
                      Text(
                        'Reply',
                        style: TextStyle(
                          fontSize: 13,
                          color: XcomixTheme.dimText,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
