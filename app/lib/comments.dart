import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'api.dart';
import 'fx.dart';
import 'profile_nav.dart';
import 'social_api.dart';
import 'store.dart';
import 'theme.dart';
import 'widgets.dart';

/// A single comment (or review, when [rating] is set). [parentId] links
/// a reply to the comment it answers (NULL = top-level).
///
/// Parsing is tolerant: the thin backend's exact comment shape is not
/// final yet, so username/text/likes accept both the nested (`user: {}`)
/// and flat shapes the old website used.
class Comment {
  final String id;
  final String username;
  final String text;
  final int? rating;
  final String? createdAt;
  final int likes;
  final String? parentId;

  Comment({
    required this.id,
    required this.username,
    required this.text,
    this.rating,
    this.createdAt,
    this.likes = 0,
    this.parentId,
  });

  factory Comment.fromJson(Map<String, dynamic> j) {
    final user = j['user'] as Map?;
    final reactions = j['reactions'];
    return Comment(
      id: '${j['id'] ?? ''}',
      username: '${user?['username'] ?? j['username'] ?? 'deleted-user'}',
      text: '${j['body'] ?? j['text'] ?? ''}',
      rating: j['rating'] != null ? int.tryParse('${j['rating']}') : null,
      createdAt: j['created_at'] != null ? '${j['created_at']}' : null,
      likes: int.tryParse(
              '${j['likes'] ?? j['like_count'] ?? (reactions is List ? reactions.length : 0)}') ??
          0,
      parentId: j['parent_id'] != null ? '${j['parent_id']}' : null,
    );
  }
}

/// Self-contained comments list + composer for a title (and optionally one
/// chapter). Used by detail.dart and reader.dart. Replies nest under the
/// comment they answer; posting a reply notifies that comment's author.
///
/// Never shows fake data: while the backend doesn't serve /api/comments
/// yet, this shows a graceful "not available yet" empty state instead of
/// crashing or inventing comments.
class CommentsWidget extends StatefulWidget {
  final String mangaId;
  final String? chapterId;

  /// Human chapter label for the sheet header (v1.8.3), e.g.
  /// 'Chapter 12'. Null on the series comments section.
  final String? chapterLabel;

  /// True when hosted in the reader's bottom sheet (v1.8.3): the
  /// comment list scrolls between a pinned header and a pinned
  /// composer instead of overflowing the fixed-height sheet.
  final bool inSheet;

  /// Label overrides for non-manga scopes (v1.9.3 anime): e.g.
  /// scopeLabel 'EPISODE COMMENTS', emptyHint '...this episode.'.
  /// Null keeps the manga chapter/series wording.
  final String? scopeLabel;
  final String? emptyHint;
  final String? composerHint;

  /// Test seam only: when provided, this client is used instead of
  /// building one from the store (same pattern as [SocialApi]'s
  /// `client` parameter). Production call sites omit it.
  final SocialApi? socialApi;

  const CommentsWidget(
      {super.key,
      required this.mangaId,
      this.chapterId,
      this.chapterLabel,
      this.inSheet = false,
      this.scopeLabel,
      this.emptyHint,
      this.composerHint,
      this.socialApi});

  @override
  State<CommentsWidget> createState() => _CommentsWidgetState();
}

class _CommentsWidgetState extends State<CommentsWidget> {
  late final SocialApi _social;
  List<Comment> _comments = [];
  bool _loading = true;
  bool _unavailable = false;
  bool _posting = false;

  final _text = TextEditingController();
  final _replyFocus = FocusNode();
  Comment? _replyTo;
  int _rating = 0; // 0 = no rating; 1-5 = star rating (optional, for reviews)

  @override
  void initState() {
    super.initState();
    _social = widget.socialApi ??
        SocialApi(tokenProvider: context.read<AppStore>().api.tokenProvider);
    _load();
  }

  @override
  void dispose() {
    _text.dispose();
    _replyFocus.dispose();
    super.dispose();
  }

  /// Top-level comments (newest last, as returned) with replies grouped.
  List<Comment> get _topLevel =>
      _comments.where((c) => c.parentId == null).toList();

  List<Comment> _repliesOf(String id) =>
      _comments.where((c) => c.parentId == id).toList()
        ..sort((a, b) => '${a.createdAt}'.compareTo('${b.createdAt}'));

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _unavailable = false;
    });
    try {
      final list = await _social.fetchComments(
        widget.mangaId,
        chapterKey: widget.chapterId,
      );
      if (!mounted) return;
      setState(() {
        _comments = list;
        _loading = false;
      });
    } on ApiException {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _unavailable = true;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _unavailable = true;
      });
    }
  }

  Future<void> _post() async {
    final text = _text.text.trim();
    if (text.isEmpty || _posting) return;
    setState(() => _posting = true);
    try {
      await _social.postComment(
        mangaKey: widget.mangaId,
        chapterKey: widget.chapterId,
        text: text,
        rating: widget.chapterId != null || _rating == 0 ? null : _rating,
        parentId: _replyTo?.id,
      );
      if (!mounted) return;
      _text.clear();
      setState(() {
        _rating = 0;
        _replyTo = null;
      });
      await _load();
    } on ApiException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(userFacingError(e.message) ??
                'Could not post comment. Please try again.')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(userFacingError(e) ??
                'Could not post comment. Please try again.')),
      );
    } finally {
      if (mounted) setState(() => _posting = false);
    }
  }

  void _startReply(Comment c) {
    if (!context.read<AppStore>().loggedIn) {
      _showAuthSheet();
      return;
    }
    setState(() => _replyTo = c);
    _replyFocus.requestFocus();
  }

  void _showAuthSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: XcomixTheme.background2,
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

  @override
  Widget build(BuildContext context) {
    final loggedIn = context.watch<AppStore>().loggedIn;
    final composer = _unavailable
        ? const SizedBox.shrink()
        : !loggedIn
            ? _signInPrompt()
            : _composer();
    if (widget.inSheet) {
      // Reader sheet (v1.8.3): header + composer pinned, list
      // scrolls — many comments or the keyboard can no longer
      // overflow the fixed-height sheet.
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _sectionHeader(),
          const SizedBox(height: 14),
          Expanded(
            child: SingleChildScrollView(child: _listSection()),
          ),
          const SizedBox(height: 12),
          composer,
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionHeader(),
        const SizedBox(height: 14),
        _listSection(),
        const SizedBox(height: 12),
        composer,
      ],
    );
  }

  Widget _listSection() {
    if (_loading) {
      return Column(
        children: [
          for (var i = 0; i < 3; i++)
            const Padding(
              padding: EdgeInsets.only(bottom: 10),
              child: ShimmerBox(width: double.infinity, height: 84, radius: 20),
            ),
        ],
      );
    }
    if (_unavailable) {
      return EmptyState(
        icon: Icons.chat_bubble_outline,
        message: "Comments aren't available right now",
        detail: 'Check your connection and try again.',
        onRetry: _load,
      );
    }
    if (_comments.isEmpty) return _emptyState();
    return Column(
      children: [
        for (var i = 0; i < _topLevel.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _commentRow(_topLevel[i]),
                if (_repliesOf(_topLevel[i].id).isNotEmpty)
                  Container(
                    margin: const EdgeInsets.only(left: 19, top: 10),
                    padding: const EdgeInsets.only(left: 14),
                    decoration: BoxDecoration(
                      border: Border(
                        left: BorderSide(
                          color: XcomixTheme.crimson.withOpacity(0.35),
                          width: 2,
                        ),
                      ),
                    ),
                    child: Column(
                      children: [
                        for (final r in _repliesOf(_topLevel[i].id))
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: _commentRow(r, isReply: true),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  /// Average of the ratings readers left, if any — purely derived
  /// from the comments already loaded, no extra request.
  double? get _averageRating {
    final rated =
        _comments.where((c) => c.rating != null).map((c) => c.rating!);
    if (rated.isEmpty) return null;
    return rated.reduce((a, b) => a + b) / rated.length;
  }

  /// Section header: SOLID crimson icon chip (was a faint 14% tint)
  /// and a SOLID crimson count pill (was a faint tint + crimson text),
  /// so the section reads as a headed section, not a grey label row.
  /// Plus an ember average-rating pill when anyone has rated the
  /// title. This is the ONLY header for the section — detail.dart
  /// used to render a second "COMMENTS / Comments" pair above this
  /// widget.
  Widget _sectionHeader() {
    final avg = _averageRating;
    return Row(
      children: [
        Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: XcomixTheme.crimson,
            borderRadius: BorderRadius.circular(14),
            boxShadow: [
              BoxShadow(
                color: XcomixTheme.crimson.withOpacity(0.35),
                blurRadius: 14,
              ),
            ],
          ),
          child: const Icon(
            Icons.forum,
            size: 22,
            color: Colors.white,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                  widget.scopeLabel ??
                      (widget.chapterId != null
                          ? 'CHAPTER COMMENTS'
                          : 'COMMENTS'),
                  style: XcomixTheme.microLabel),
              const SizedBox(height: 3),
              Text(
                widget.chapterLabel ?? 'Comments',
                style: const TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.w800,
                  color: XcomixTheme.text,
                ),
              ),
            ],
          ),
        ),
        if (avg != null &&
            widget.chapterId == null &&
            !_loading &&
            !_unavailable) ...[
          _ratingPill(avg),
          const SizedBox(width: 8),
        ],
        if (!_loading && !_unavailable) _countPill(_comments.length),
      ],
    );
  }

  Widget _countPill(int count) {
    final filled = count > 0;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: filled ? XcomixTheme.crimson : Colors.white.withOpacity(0.06),
        borderRadius: BorderRadius.circular(999),
        border:
            filled ? null : Border.all(color: Colors.white.withOpacity(0.12)),
        boxShadow: filled
            ? [
                BoxShadow(
                  color: XcomixTheme.crimson.withOpacity(0.30),
                  blurRadius: 10,
                ),
              ]
            : null,
      ),
      child: Text(
        '$count',
        style: TextStyle(
          color: filled ? Colors.white : XcomixTheme.dimText,
          fontWeight: FontWeight.w800,
          fontSize: 13,
        ),
      ),
    );
  }

  Widget _ratingPill(double avg) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: XcomixTheme.ember.withOpacity(0.16),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: XcomixTheme.ember.withOpacity(0.40)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.star, size: 13, color: XcomixTheme.ember),
          const SizedBox(width: 3),
          Text(
            avg.toStringAsFixed(1),
            style: const TextStyle(
              color: XcomixTheme.ember,
              fontWeight: FontWeight.w800,
              fontSize: 13,
            ),
          ),
        ],
      ),
    );
  }

  /// Empty state: a COMPACT horizontal strip (~72px tall), not a
  /// big empty box. v1.4.8's 64px icon + 28px padding panel was
  /// ~230px of nothing and dominated the whole section for zero
  /// content — that was the user's main complaint. Same strings,
  /// same invitation, a fraction of the height: crimson accent bar
  /// + small chat mark + two lines of text.
  Widget _emptyState() {
    return GlassPanel(
      radius: 18,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
      child: Row(
        children: [
          Container(
            width: 4,
            height: 40,
            decoration: BoxDecoration(
              color: XcomixTheme.crimson,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: 12),
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: XcomixTheme.crimson.withOpacity(0.14),
              border: Border.all(color: XcomixTheme.crimson.withOpacity(0.35)),
            ),
            child: const Icon(
              Icons.chat_bubble_outline,
              size: 22,
              color: XcomixTheme.crimson,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'No comments yet',
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 15,
                    color: XcomixTheme.text,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  widget.emptyHint ??
                      (widget.chapterId != null
                          ? 'Be the first to share your thoughts on this chapter.'
                          : 'Be the first to share your thoughts on this title.'),
                  style: const TextStyle(
                    fontSize: 13,
                    height: 1.4,
                    color: XcomixTheme.dimText,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _signInPrompt() {
    return GlassPanel(
      radius: 18,
      padding: const EdgeInsets.all(14),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: XcomixTheme.crimson.withOpacity(0.14),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: XcomixTheme.crimson.withOpacity(0.30)),
            ),
            child: const Icon(
              Icons.login,
              size: 19,
              color: XcomixTheme.crimson,
            ),
          ),
          const SizedBox(width: 12),
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Join the discussion',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                    color: XcomixTheme.text,
                  ),
                ),
                SizedBox(height: 2),
                Text(
                  'Sign in to post a comment.',
                  style: TextStyle(color: XcomixTheme.dimText, fontSize: 13),
                ),
              ],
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
    );
  }

  Widget _commentRow(Comment c, {bool isReply = false}) {
    final initial = c.username.isNotEmpty ? c.username[0].toUpperCase() : '?';
    // Replies read as a level down: smaller avatar, tighter padding.
    final avatarSize = isReply ? 36.0 : 44.0;
    return GlassPanel(
      radius: 18,
      padding: EdgeInsets.all(isReply ? 14 : 16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            onTap: () => openUserProfile(context, c.username),
            borderRadius: BorderRadius.circular(22),
            child: Container(
              width: avatarSize,
              height: avatarSize,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: XcomixTheme.crimson.withOpacity(0.16),
                border:
                    Border.all(color: XcomixTheme.crimson.withOpacity(0.40)),
              ),
              alignment: Alignment.center,
              child: Text(
                initial,
                style: TextStyle(
                    fontSize: isReply ? 15 : 17,
                    fontWeight: FontWeight.w800,
                    color: XcomixTheme.crimson),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: InkWell(
                        onTap: () => openUserProfile(context, c.username),
                        borderRadius: BorderRadius.circular(4),
                        child: Text(
                          c.username,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 15,
                            color: XcomixTheme.text,
                          ),
                        ),
                      ),
                    ),
                    if (c.createdAt != null && c.createdAt!.isNotEmpty)
                      Text(
                        timeAgo(c.createdAt),
                        style: const TextStyle(
                          fontSize: 12,
                          color: XcomixTheme.dimText,
                        ),
                      ),
                  ],
                ),
                if (c.rating != null) ...[
                  const SizedBox(height: 5),
                  _stars(c.rating!, size: 15),
                ],
                const SizedBox(height: 5),
                Text(
                  c.text,
                  style: const TextStyle(
                    fontSize: 14,
                    color: XcomixTheme.text,
                    height: 1.55,
                  ),
                ),
                if (c.likes > 0 || !isReply) ...[
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      if (c.likes > 0)
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 9, vertical: 4),
                          decoration: BoxDecoration(
                            color: Colors.white.withOpacity(0.06),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                                color: Colors.white.withOpacity(0.10)),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.thumb_up_outlined,
                                size: 13,
                                color: XcomixTheme.dimText,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                '${c.likes}',
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: XcomixTheme.dimText,
                                ),
                              ),
                            ],
                          ),
                        ),
                      if (c.likes > 0 && !isReply) const SizedBox(width: 8),
                      if (!isReply)
                        InkWell(
                          onTap: () => _startReply(c),
                          borderRadius: BorderRadius.circular(999),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 6),
                            decoration: BoxDecoration(
                              color: XcomixTheme.crimson.withOpacity(0.14),
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(
                                  color: XcomixTheme.crimson.withOpacity(0.40)),
                            ),
                            child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.reply,
                                    size: 14, color: XcomixTheme.crimson),
                                SizedBox(width: 4),
                                Text(
                                  'Reply',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    color: XcomixTheme.crimson,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Rating stars are ember (amber reads as "rating"; cyan read as
  /// generic UI chrome). Same icons and counts as before. Unfilled
  /// stars are bright enough to read as tappable (v1.4.8's dimText
  /// outlines looked disabled).
  Widget _stars(int filled, {double size = 16}) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 1; i <= 5; i++)
          Icon(
            i <= filled ? Icons.star : Icons.star_border,
            size: size,
            color: i <= filled
                ? XcomixTheme.ember
                : Colors.white.withOpacity(0.45),
          ),
      ],
    );
  }

  static const _ratingWords = <int, String>{
    1: "Didn't like it",
    2: 'It was OK',
    3: 'Liked it',
    4: 'Really liked it',
    5: 'Loved it',
  };

  /// Composer, redesigned v1.4.9. v1.4.8's version read as a form:
  /// a grey micro-label row, five small outline stars floating in a
  /// big empty panel, a hairline divider, a plain box, and a small
  /// Post pill in the corner. The new one is one clear action card:
  /// the stars sit on their own ember-tinted strip so they read as a
  /// control (30px, 40px targets), the field is roomier, and Post is
  /// a FULL-WIDTH crimson button. Behaviour is unchanged: same
  /// toggle-off rating, same words, same post/reply flow — only the
  /// layout, sizes and fills moved.
  Widget _composer() {
    return GlassPanel(
      radius: 20,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_replyTo != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: XcomixTheme.crimson.withOpacity(0.12),
                  borderRadius: BorderRadius.circular(999),
                  border:
                      Border.all(color: XcomixTheme.crimson.withOpacity(0.30)),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.reply,
                        size: 14, color: XcomixTheme.crimson),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'Replying to ${_replyTo!.username}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: XcomixTheme.crimson,
                          fontWeight: FontWeight.w700,
                          fontSize: 13,
                        ),
                      ),
                    ),
                    InkWell(
                      onTap: () => setState(() => _replyTo = null),
                      borderRadius: BorderRadius.circular(12),
                      child: const Icon(Icons.close,
                          size: 16, color: XcomixTheme.dimText),
                    ),
                  ],
                ),
              ),
            ),
          if (widget.chapterId == null) ...[
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'RATE THIS TITLE (OPTIONAL)',
                    style: XcomixTheme.microLabel,
                  ),
                ),
                if (_rating > 0)
                  Text(
                    '$_rating / 5 · ${_ratingWords[_rating]}',
                    style: const TextStyle(
                      color: XcomixTheme.ember,
                      fontWeight: FontWeight.w800,
                      fontSize: 13,
                    ),
                  )
                else
                  const Text(
                    'Tap a star to rate',
                    style: TextStyle(color: XcomixTheme.dimText, fontSize: 12),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            Container(
              decoration: BoxDecoration(
                color: XcomixTheme.ember.withOpacity(0.07),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: XcomixTheme.ember.withOpacity(0.18)),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  for (var i = 1; i <= 5; i++)
                    IconButton(
                      padding: EdgeInsets.zero,
                      constraints:
                          const BoxConstraints(minWidth: 40, minHeight: 44),
                      icon: Icon(
                        i <= _rating ? Icons.star : Icons.star_border,
                        size: 30,
                        color: i <= _rating
                            ? XcomixTheme.ember
                            : Colors.white.withOpacity(0.45),
                      ),
                      onPressed: () =>
                          setState(() => _rating = _rating == i ? 0 : i),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 14),
          ],
          TextField(
            controller: _text,
            focusNode: _replyFocus,
            minLines: 3,
            maxLines: 5,
            textCapitalization: TextCapitalization.sentences,
            decoration: InputDecoration(
              hintText: widget.composerHint ??
                  (widget.chapterId != null
                      ? 'Write a comment on this chapter…'
                      : 'Write a comment…'),
              hintStyle: const TextStyle(color: XcomixTheme.dimText),
              filled: true,
              fillColor: Colors.white.withOpacity(0.08),
              contentPadding: const EdgeInsets.all(14),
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
                borderSide:
                    const BorderSide(color: XcomixTheme.crimson, width: 1.5),
              ),
            ),
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: NeonButton(
              label: 'Post',
              icon: Icons.send,
              onPressed: _posting ? null : _post,
              isLoading: _posting,
            ),
          ),
        ],
      ),
    );
  }
}
