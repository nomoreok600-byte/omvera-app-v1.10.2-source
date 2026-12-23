import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../api.dart';
import '../fx.dart';
import '../profile_nav.dart';
import '../social_api.dart';
import '../store.dart';
import '../theme.dart';
import '../widgets.dart';

/// One direct-message conversation (latest message per counterpart).
class Conversation {
  final String userId;
  final String username;
  final String avatarUrl;
  final String lastBody;
  final String lastAt;
  final bool lastFromMe;
  final int unread;

  Conversation({
    required this.userId,
    required this.username,
    required this.avatarUrl,
    required this.lastBody,
    required this.lastAt,
    required this.lastFromMe,
    required this.unread,
  });

  factory Conversation.fromJson(Map<String, dynamic> j) => Conversation(
        userId: '${j['user_id'] ?? ''}',
        username: '${j['username'] ?? 'deleted-user'}',
        avatarUrl: '${j['avatar_url'] ?? ''}',
        lastBody: '${j['last_body'] ?? ''}',
        lastAt: j['last_at'] != null ? '${j['last_at']}' : '',
        lastFromMe: j['last_from_me'] == true,
        unread: int.tryParse('${j['unread'] ?? 0}') ?? 0,
      );
}

/// One direct message inside a thread.
class MessageItem {
  final String id;
  final String senderId;
  final String recipientId;
  final String body;
  final bool read;
  final String? createdAt;

  MessageItem({
    required this.id,
    required this.senderId,
    required this.recipientId,
    required this.body,
    required this.read,
    this.createdAt,
  });

  factory MessageItem.fromJson(Map<String, dynamic> j) => MessageItem(
        id: '${j['id'] ?? ''}',
        senderId: '${j['sender_id'] ?? ''}',
        recipientId: '${j['recipient_id'] ?? ''}',
        body: '${j['body'] ?? ''}',
        read: j['is_read'] == true || j['read'] == true,
        createdAt: j['created_at'] != null ? '${j['created_at']}' : null,
      );
}

/// A thread: the other user + the messages with them.
class MessageThread {
  final String userId;
  final String username;
  final String avatarUrl;
  final List<MessageItem> messages;

  MessageThread({
    required this.userId,
    required this.username,
    required this.avatarUrl,
    required this.messages,
  });
}

/// Messages: conversation list. Tapping one opens the thread.
/// Login-gated: guests see a sign-in prompt, never fake conversations.
class MessagesScreen extends StatefulWidget {
  /// When false (bottom-nav tab inside MainShell, which has its own
  /// AppBar) the inner AppBar is omitted.
  final bool showAppBar;

  /// Test seam: when supplied, the screen loads from this instead of
  /// the live [SocialApi.fetchConversations] call. Production passes
  /// nothing and the real API call is used. (Same pattern as
  /// CommunityScreen.fetchPosts / LeaderboardScreen.fetchLeaders —
  /// the populated list previously had no seam at all, so it could
  /// never be rendered in a test.)
  final Future<List<Conversation>> Function()? fetchConversations;

  /// Bottom clearance for the compose FAB (v1.10.2). This screen
  /// is a nested Scaffold inside the Social hub inside MainShell,
  /// whose body extends full-height BEHIND the floating glass
  /// bottom nav (extendBody) — so a default-position FAB sits at
  /// the screen's bottom edge, hidden under the nav bar. The hub
  /// passes [kFloatingNavClearance] when it is itself a bottom-nav
  /// tab, and 0 when pushed (no nav below it). The FAB adds the
  /// system bottom inset on top of this.
  final double fabBottomClearance;

  const MessagesScreen({
    super.key,
    this.showAppBar = true,
    this.fetchConversations,
    this.fabBottomClearance = kFloatingNavClearance,
  });

  @override
  State<MessagesScreen> createState() => _MessagesScreenState();
}

class _MessagesScreenState extends State<MessagesScreen> {
  final _scroll = ScrollController();
  late final SocialApi _social;
  List<Conversation> _convs = [];
  bool _loading = true;
  bool _failed = false;
  String? _loadError;
  bool _wasLoggedIn = false;

  @override
  void initState() {
    super.initState();
    TabScrollTop.register(2, _scroll);
    _social =
        SocialApi(tokenProvider: context.read<AppStore>().api.tokenProvider);
    // Seed auth state (v1.10.2, same fix as Notifications): an
    // unseeded false made the first build after load fire a
    // second load and flash the skeleton over the list/empty.
    _wasLoggedIn = context.read<AppStore>().loggedIn;
    _load();
  }

  @override
  void dispose() {
    TabScrollTop.unregister(2, _scroll);
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (!context.read<AppStore>().loggedIn) {
      setState(() => _loading = false);
      return;
    }
    setState(() {
      _loading = true;
      _failed = false;
      _loadError = null;
    });
    try {
      final convs = widget.fetchConversations != null
          ? await widget.fetchConversations!()
          : await _social.fetchConversations();
      if (!mounted) return;
      setState(() {
        _convs = convs;
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _failed = true;
        _loadError = userFacingError(e.message);
      });
      context.read<AppStore>().noteLoadFailed();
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
    );
  }

  Future<void> _openThread(Conversation c) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => MessageThreadScreen(
          userId: c.userId,
          username: c.username,
        ),
      ),
    );
    if (mounted) _load(); // unread counts changed (thread marks read)
  }

  Future<void> _newMessage() async {
    final sent = await showModalBottomSheet<bool>(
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
        child: _NewMessageSheet(social: _social),
      ),
    );
    if (sent == true && mounted) _load();
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AppStore>();
    if (store.loggedIn && !_wasLoggedIn && !_loading) {
      _wasLoggedIn = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _load();
      });
    } else if (!store.loggedIn) {
      _wasLoggedIn = false;
    }
    return Scaffold(
      // Opaque when pushed (v1.10.1): transparent let the previous
      // route show through; as a tab the shell background applies.
      backgroundColor: widget.showAppBar
          ? (store.adult
              ? XcomixTheme.adultBackground
              : XcomixTheme.background)
          : Colors.transparent,
      appBar: widget.showAppBar
          ? AppBar(
              backgroundColor: Colors.transparent,
              elevation: 0,
              title: const Text('Messages', style: XcomixTheme.titleMedium),
              actions: [
                if (store.loggedIn)
                  IconButton(
                    tooltip: 'New message',
                    icon: Icon(Icons.edit_outlined,
                        color: XcomixTheme.modePrimary(store.adult)),
                    onPressed: _newMessage,
                  ),
              ],
            )
          : null,
      // Compose FAB lifted clear of the floating bottom nav +
      // safe area (v1.10.2): default FAB placement put the pencil
      // under the nav glass, invisible/untappable. The list's
      // bottom padding (32 + kFloatingNavClearance) already lets
      // the last conversation scroll clear of the lifted FAB.
      floatingActionButton: !widget.showAppBar && store.loggedIn
          ? Padding(
              padding: EdgeInsets.only(
                bottom: widget.fabBottomClearance +
                    MediaQuery.paddingOf(context).bottom,
              ),
              child: FloatingActionButton(
                key: const Key('messages-compose-fab'),
                tooltip: 'New message',
                backgroundColor: XcomixTheme.modeSecondary(store.adult),
                onPressed: _newMessage,
                child: const Icon(Icons.edit_outlined, color: Colors.white),
              ),
            )
          : null,
      body: !store.loggedIn
          ? Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Entrance(
                      child: Icon(
                        Icons.mail_outlined,
                        size: 48,
                        color: XcomixTheme.dimText,
                      ),
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      'Sign in to see your messages.',
                      textAlign: TextAlign.center,
                      style:
                          TextStyle(fontSize: 14, color: XcomixTheme.dimText),
                    ),
                    const SizedBox(height: 20),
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
            )
          : RefreshIndicator(
              onRefresh: _load,
              color: XcomixTheme.modePrimary(store.adult),
              backgroundColor:
                  store.adult ? XcomixTheme.adultPanel : XcomixTheme.panel,
              child: _loading
                  ? ListView.builder(
                      padding: const EdgeInsets.fromLTRB(
                          16, 16, 16, 32 + kFloatingNavClearance),
                      itemCount: 6,
                      itemBuilder: (_, __) => const Padding(
                        padding: EdgeInsets.only(bottom: 10),
                        child: ShimmerBox(
                            width: double.infinity, height: 76, radius: 16),
                      ),
                    )
                  : _failed || _convs.isEmpty
                      ? ListView(
                          padding: const EdgeInsets.fromLTRB(
                              16, 16, 16, 16 + kFloatingNavClearance),
                          children: [
                            EmptyState(
                              message: _failed
                                  ? "Messages aren't available right now"
                                  : 'No messages yet — start a conversation with another member.',
                              detail: _failed ? _loadError : null,
                              onRetry: _failed ? _load : _newMessage,
                              actionLabel: _failed ? 'Retry' : 'New message',
                            ),
                          ],
                        )
                      : ListView.builder(
                          controller: _scroll,
                          padding: const EdgeInsets.fromLTRB(
                              16, 16, 16, 32 + kFloatingNavClearance),
                          itemCount: _convs.length,
                          itemBuilder: (_, i) => Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: Entrance(
                              delay: Duration(milliseconds: (i % 8) * 40),
                              child: _row(_convs[i]),
                            ),
                          ),
                        ),
            ),
    );
  }

  Widget _row(Conversation c) {
    final initial = c.username.isNotEmpty ? c.username[0].toUpperCase() : '?';
    // Mode-aware avatar background (v1.7.5 audit).
    final panel = context.read<AppStore>().adult
        ? XcomixTheme.adultPanel
        : XcomixTheme.panel;
    return GlassPanel(
      radius: 16,
      padding: const EdgeInsets.all(14),
      onTap: () => _openThread(c),
      child: Row(
        children: [
          CircleAvatar(
            radius: 22,
            backgroundColor: panel,
            child: Text(
              initial,
              style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                  color: XcomixTheme.crimson),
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
                      child: Text(
                        c.username,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontWeight:
                              c.unread > 0 ? FontWeight.w800 : FontWeight.w700,
                          fontSize: 15,
                          color: XcomixTheme.text,
                        ),
                      ),
                    ),
                    if (c.lastAt.isNotEmpty) ...[
                      // Gap between the (ellipsized) username and the
                      // time: without it a long username runs straight
                      // into the timestamp (audit part 2).
                      const SizedBox(width: 8),
                      Text(
                        timeAgo(c.lastAt),
                        style: const TextStyle(
                          fontSize: 12,
                          color: XcomixTheme.dimText,
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  c.lastFromMe ? 'You: ${c.lastBody}' : c.lastBody,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13,
                    color: XcomixTheme.dimText,
                  ),
                ),
              ],
            ),
          ),
          if (c.unread > 0) ...[
            const SizedBox(width: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: XcomixTheme.crimson,
                borderRadius: BorderRadius.circular(999),
                boxShadow: [
                  BoxShadow(
                    color: XcomixTheme.crimson.withOpacity(0.35),
                    blurRadius: 10,
                  ),
                ],
              ),
              child: Text(
                c.unread > 9 ? '9+' : '${c.unread}',
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  color: Colors.white,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// New-message sheet: recipient username + first message.
class _NewMessageSheet extends StatefulWidget {
  final SocialApi social;

  const _NewMessageSheet({required this.social});

  @override
  State<_NewMessageSheet> createState() => _NewMessageSheetState();
}

class _NewMessageSheetState extends State<_NewMessageSheet> {
  final _user = TextEditingController();
  final _body = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _user.dispose();
    _body.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final username = _user.text.trim();
    final body = _body.text.trim();
    if (username.isEmpty || body.isEmpty || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.social.sendMessage(username: username, body: body);
      if (!mounted) return;
      Navigator.pop(context, true);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = userFacingError(e.message));
    } catch (e) {
      if (mounted) setState(() => _error = userFacingError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: GlassPanel(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('New message', style: XcomixTheme.titleMedium),
            const SizedBox(height: 4),
            const Text(
              'Send a direct message to another member by username.',
              style: TextStyle(fontSize: 13, color: XcomixTheme.dimText),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _user,
              decoration: const InputDecoration(hintText: 'Username'),
              textCapitalization: TextCapitalization.none,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _body,
              minLines: 3,
              maxLines: 5,
              decoration: const InputDecoration(hintText: 'Write a message…'),
              textCapitalization: TextCapitalization.sentences,
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: const TextStyle(color: XcomixTheme.crimson)),
            ],
            const SizedBox(height: 16),
            NeonButton(
              label: 'Send',
              icon: Icons.send,
              onPressed: _busy ? null : _send,
              isLoading: _busy,
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }
}

/// Which recipient field POST /api/messages gets for a thread.
///
/// The server accepts a recipient EITHER as a numeric `recipient_id`
/// OR as a `username` — but the two are an if/else: a present
/// `recipient_id` that is not a positive integer is a 400 ("Invalid
/// recipient_id") and the username branch is never reached, and the
/// same holds for GET /api/messages/:userId ("Invalid user id").
/// So a thread opened with only a username (the profile screen's
/// first-message fallback, when there is no prior conversation to
/// resolve an id from) must send `username:` and NOT `recipient_id:`.
/// A numeric id sends `recipient_id:` as before.
({String? recipientId, String? username}) messageRecipient({
  required String userId,
  required String username,
}) {
  final id = int.tryParse(userId);
  if (id != null && id > 0) return (recipientId: userId, username: null);
  return (recipientId: null, username: username);
}

/// One conversation thread: message bubbles + send box.
/// Opening the thread marks incoming messages read (server-side).
class MessageThreadScreen extends StatefulWidget {
  final String userId;
  final String username;

  const MessageThreadScreen({
    super.key,
    required this.userId,
    required this.username,
  });

  @override
  State<MessageThreadScreen> createState() => _MessageThreadScreenState();
}

class _MessageThreadScreenState extends State<MessageThreadScreen> {
  late final SocialApi _social;
  List<MessageItem> _messages = [];
  bool _loading = true;
  bool _failed = false;
  String? _loadError;
  bool _sending = false;
  final _text = TextEditingController();
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _social =
        SocialApi(tokenProvider: context.read<AppStore>().api.tokenProvider);
    _load();
  }

  @override
  void dispose() {
    _text.dispose();
    _scroll.dispose();
    super.dispose();
  }

  String get _myId => '${context.read<AppStore>().user?['id'] ?? ''}';

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _failed = false;
      _loadError = null;
    });
    try {
      final thread = await _social.fetchThread(widget.userId);
      if (!mounted) return;
      setState(() {
        _messages = thread.messages;
        _loading = false;
      });
      _scrollToBottom();
    } on ApiException catch (e) {
      if (!mounted) return;
      // Thread opened by username only (profile screen's first-message
      // fallback): the server has no numeric id to load, which is not
      // an error — it is a brand-new conversation. Show the empty
      // thread so the first message can be sent (by username).
      if (e.status == 400 &&
          e.message.toLowerCase().contains('invalid user id')) {
        setState(() {
          _messages = [];
          _loading = false;
        });
        return;
      }
      setState(() {
        _loading = false;
        _failed = true;
        _loadError = userFacingError(e.message);
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _failed = true;
        _loadError = userFacingError(e);
      });
    }
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _scroll.hasClients) {
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
      }
    });
  }

  Future<void> _send() async {
    final body = _text.text.trim();
    if (body.isEmpty || _sending) return;
    setState(() => _sending = true);
    try {
      final recipient =
          messageRecipient(userId: widget.userId, username: widget.username);
      final sent = await _social.sendMessage(
        recipientId: recipient.recipientId,
        username: recipient.username,
        body: body,
      );
      if (!mounted) return;
      _text.clear();
      setState(() => _messages = [..._messages, sent]);
      _scrollToBottom();
    } on ApiException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(userFacingError(e.message) ??
                'Could not send message. Please try again.')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(userFacingError(e) ??
                'Could not send message. Please try again.')),
      );
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Mode-aware accents (v1.7.5 audit): watches the store so a mode
    // switch rebuilds the thread. No explicit Scaffold background:
    // the theme's mode-aware scaffoldBackgroundColor applies.
    final adult = context.watch<AppStore>().adult;
    final accent = XcomixTheme.modePrimary(adult);
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        iconTheme: IconThemeData(color: accent),
        // The other participant, tappable to open their public
        // profile. The refresh action and the send box are untouched.
        title: InkWell(
          onTap: () => openUserProfile(context, widget.username),
          borderRadius: BorderRadius.circular(20),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                CircleAvatar(
                  radius: 16,
                  backgroundColor:
                      adult ? XcomixTheme.adultPanel : XcomixTheme.panel,
                  child: Text(
                    widget.username.isNotEmpty
                        ? widget.username[0].toUpperCase()
                        : '?',
                    style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                        color: XcomixTheme.crimson),
                  ),
                ),
                const SizedBox(width: 10),
                Flexible(
                  child: Text(
                    widget.username,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: XcomixTheme.titleMedium,
                  ),
                ),
              ],
            ),
          ),
        ),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            icon: Icon(Icons.refresh, color: accent),
            onPressed: _load,
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: _loading
                ? ListView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                    itemCount: 6,
                    itemBuilder: (_, __) => const Padding(
                      padding: EdgeInsets.only(bottom: 10),
                      child: ShimmerBox(
                          width: double.infinity, height: 56, radius: 16),
                    ),
                  )
                : _failed
                    ? ListView(
                        padding: const EdgeInsets.all(16),
                        children: [
                          EmptyState(
                            message:
                                "This conversation isn't available right now",
                            detail: _loadError,
                            onRetry: _load,
                          ),
                        ],
                      )
                    : _messages.isEmpty
                        ? const Center(
                            child: Padding(
                              padding: EdgeInsets.all(32),
                              child: Text(
                                'No messages yet — say hello.',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                    fontSize: 14, color: XcomixTheme.dimText),
                              ),
                            ),
                          )
                        : ListView.builder(
                            controller: _scroll,
                            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                            itemCount: _messages.length,
                            itemBuilder: (_, i) => _bubble(_messages[i]),
                          ),
          ),
          Container(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
            decoration: BoxDecoration(
              // Mode-aware composer bar (v1.7.5 audit): adultPanel in
              // adult mode, background2 in safe mode.
              color: adult ? XcomixTheme.adultPanel : XcomixTheme.background2,
              border: Border(
                top: BorderSide(color: Colors.white.withOpacity(0.08)),
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _text,
                    minLines: 1,
                    maxLines: 4,
                    decoration: const InputDecoration(
                      hintText: 'Write a message…',
                    ),
                    textCapitalization: TextCapitalization.sentences,
                    onSubmitted: (_) => _send(),
                  ),
                ),
                const SizedBox(width: 10),
                SizedBox(
                  width: 52,
                  height: 52,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: XcomixTheme.crimson,
                      borderRadius: BorderRadius.circular(16),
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
                        onTap: _sending ? null : _send,
                        borderRadius: BorderRadius.circular(16),
                        child: const Center(
                          child:
                              Icon(Icons.send, size: 22, color: Colors.white),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _bubble(MessageItem m) {
    final mine = m.senderId == _myId && _myId.isNotEmpty;
    final bubble = Container(
      constraints: BoxConstraints(
        maxWidth: MediaQuery.of(context).size.width * 0.75,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: mine ? XcomixTheme.crimson : Colors.white.withOpacity(0.06),
        borderRadius: BorderRadius.only(
          topLeft: const Radius.circular(16),
          topRight: const Radius.circular(16),
          bottomLeft: Radius.circular(mine ? 16 : 4),
          bottomRight: Radius.circular(mine ? 4 : 16),
        ),
        border: mine ? null : Border.all(color: Colors.white.withOpacity(0.12)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            m.body,
            style: TextStyle(
              fontSize: 14,
              height: 1.4,
              color: mine ? Colors.white : XcomixTheme.text,
            ),
          ),
          if (m.createdAt != null && m.createdAt!.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              timeAgo(m.createdAt),
              style: TextStyle(
                fontSize: 11,
                color:
                    mine ? Colors.white.withOpacity(0.75) : XcomixTheme.dimText,
              ),
            ),
          ],
        ],
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        mainAxisAlignment:
            mine ? MainAxisAlignment.end : MainAxisAlignment.start,
        children: [bubble],
      ),
    );
  }
}
