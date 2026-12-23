import 'dart:async';
import 'dart:convert';

import 'package:cronet_http/cronet_http.dart';
import 'package:http/http.dart' as http;

import 'api.dart';
import 'comments.dart';
import 'models.dart';
import 'screens/community.dart';
import 'screens/messages.dart';
import 'screens/notifications.dart';

/// Social API client — ALL new social calls live here (comments, community
/// wall + likes, messages, notifications). lib/api.dart is untouched.
///
/// Same transport as XcomixApi (Cronet with a browser-like User-Agent,
/// 40s timeout, ApiException on any non-2xx) and the same Bearer token:
/// construct with the app store's token provider,
///   SocialApi(tokenProvider: store.api.tokenProvider)
/// so login state is shared with the rest of the app.
///
/// Endpoint map (thin backend on xcomix.top; see server/routes/):
///   GET  /api/comments?manga_key=&chapter_key=   (public)
///   POST /api/comments                           (auth)
///   GET  /api/community/posts                    (public)
///   POST /api/community/posts                    (auth)
///   POST /api/community/posts/:id/like           (auth)
///   DELETE /api/community/posts/:id/like         (auth)
///   GET  /api/messages/conversations             (auth)
///   GET  /api/messages/:userId                  (auth)
///   POST /api/messages                           (auth)
///   GET  /api/notifications                     (auth)
///   GET  /api/notifications/unread-count        (auth)
///   POST /api/notifications/read-all             (auth)
///   POST /api/notifications/clear-all            (auth)
///   POST /api/notifications/:id/read             (auth)
///   DELETE /api/notifications/:id                (auth)
///   GET  /api/users/:username                    (public, Bearer optional)
///   POST /api/users/:username/follow             (auth)
///   DELETE /api/users/:username/follow           (auth)
/// The leaderboard stays in api.dart (fetchLeaderboard) — it already
/// works live and its path is unchanged.
class SocialApi {
  final TokenProvider tokenProvider;
  late final http.Client _client;

  /// [client] is a test seam only (MockClient in api_follow_test.dart):
  /// production call sites omit it and get the Cronet client below.
  SocialApi({required this.tokenProvider, http.Client? client}) {
    _client = client ?? _buildClient();
  }

  static const _timeout = Duration(seconds: 40);

  Map<String, String> _qs(Map<String, dynamic> params) {
    final out = <String, String>{};
    params.forEach((k, v) {
      if (v == null) return;
      final s = '$v';
      if (s.isNotEmpty) out[k] = s;
    });
    return out;
  }

  Future<dynamic> _request(
    String path, {
    String method = 'GET',
    Map<String, dynamic>? query,
    Map<String, dynamic>? body,
    bool auth = false,
  }) async {
    final uri =
        Uri.parse('$apiBase$path').replace(queryParameters: _qs(query ?? {}));
    final headers = <String, String>{
      'Accept': 'application/json',
      'User-Agent': browserUserAgent,
    };
    if (body != null) headers['Content-Type'] = 'application/json';
    if (auth) {
      final t = await tokenProvider();
      if (t != null && t.isNotEmpty) {
        headers['Authorization'] = 'Bearer $t';
      }
    }
    http.Response res;
    try {
      if (method == 'POST') {
        res = await _client
            .post(uri,
                headers: headers, body: body != null ? jsonEncode(body) : null)
            .timeout(_timeout);
      } else if (method == 'DELETE') {
        res = await _client.delete(uri, headers: headers).timeout(_timeout);
      } else {
        res = await _client.get(uri, headers: headers).timeout(_timeout);
      }
    } on TimeoutException {
      // A stall is surfaced as a plain, retryable message — never a
      // silent hang, never raw Dart text ("Network error:
      // TimeoutException after 0:00:40..."). Matches XcomixApi's
      // auth-timeout handling in api.dart (v1.5.2).
      throw ApiException('Request timed out, please try again',
          code: 'TIMEOUT');
    } catch (e) {
      throw ApiException('Network error: $e');
    }
    dynamic data;
    try {
      data = jsonDecode(res.body);
    } catch (_) {
      data = <String, dynamic>{};
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      final msg = (data is Map && data['error'] != null)
          ? '${data['error']}'
          : 'Request failed (${res.statusCode})';
      final code =
          (data is Map && data['code'] != null) ? '${data['code']}' : null;
      throw ApiException(msg, status: res.statusCode, code: code);
    }
    return data;
  }

  // ---- Comments ----

  /// GET /api/comments?manga_key=...&chapter_key=... (chapter omitted
  /// when null → manga-level comments only). Public.
  Future<List<Comment>> fetchComments(String mangaKey,
      {String? chapterKey}) async {
    final d = await _request('/api/comments', query: {
      'manga_key': mangaKey,
      if (chapterKey != null) 'chapter_key': chapterKey,
    });
    final list = (d is Map ? d['data'] : d) as List? ?? [];
    return list
        .map((e) => Comment.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// POST /api/comments. Returns the created comment when the backend
  /// echoes it, null otherwise (callers refetch either way).
  Future<Comment?> postComment({
    required String mangaKey,
    String? chapterKey,
    required String text,
    int? rating,
    String? parentId,
  }) async {
    final d =
        await _request('/api/comments', method: 'POST', auth: true, body: {
      'manga_key': mangaKey,
      if (chapterKey != null) 'chapter_key': chapterKey,
      'body': text,
      if (rating != null) 'rating': rating,
      if (parentId != null) 'parent_id': parentId,
    });
    final raw = d is Map ? (d['data'] ?? d['comment'] ?? d) : null;
    if (raw is Map<String, dynamic> && raw['id'] != null) {
      try {
        return Comment.fromJson(raw);
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  // ---- Community wall ----

  /// GET /api/community/posts (public).
  Future<List<CommunityPost>> fetchCommunityPosts({int limit = 50}) async {
    // Auth when signed in (v1.8.2) so the server can return the
    // viewer's liked state; guests send no token.
    final d = await _request('/api/community/posts',
        query: {'limit': limit}, auth: true);
    final list = (d is Map ? d['data'] : d) as List? ?? [];
    return list
        .map((e) => CommunityPost.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// POST /api/community/posts. Returns the created post when echoed.
  Future<CommunityPost?> createCommunityPost(String text,
      {String? parentId}) async {
    final d = await _request('/api/community/posts',
        method: 'POST',
        auth: true,
        body: {
          'body': text,
          if (parentId != null) 'parent_id': parentId,
        });
    final raw = d is Map ? (d['data'] ?? d['post'] ?? d) : null;
    if (raw is Map<String, dynamic> && raw['id'] != null) {
      try {
        return CommunityPost.fromJson(raw);
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  /// POST /api/community/posts/:id/like → (liked, likes).
  Future<({bool liked, int likes})> likeCommunityPost(String id) async {
    final d = await _request('/api/community/posts/$id/like',
        method: 'POST', auth: true);
    return (
      liked: d['liked'] == true,
      likes: int.tryParse('${d['likes'] ?? 0}') ?? 0,
    );
  }

  /// DELETE /api/community/posts/:id/like → (liked, likes).
  Future<({bool liked, int likes})> unlikeCommunityPost(String id) async {
    final d = await _request('/api/community/posts/$id/like',
        method: 'DELETE', auth: true);
    return (
      liked: d['liked'] == true,
      likes: int.tryParse('${d['likes'] ?? 0}') ?? 0,
    );
  }

  // ---- Messages ----

  /// GET /api/messages/conversations.
  Future<List<Conversation>> fetchConversations() async {
    final d = await _request('/api/messages/conversations', auth: true);
    final list = (d is Map ? d['data'] : d) as List? ?? [];
    return list
        .map((e) => Conversation.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// GET /api/messages/:userId — opening the thread marks incoming
  /// messages read server-side.
  Future<MessageThread> fetchThread(String userId) async {
    final d = await _request('/api/messages/$userId', auth: true);
    final user = (d is Map ? d['user'] : null) as Map? ?? {};
    final list = (d is Map ? d['data'] : d) as List? ?? [];
    return MessageThread(
      userId: '${user['id'] ?? userId}',
      username: '${user['username'] ?? 'deleted-user'}',
      avatarUrl: '${user['avatar_url'] ?? ''}',
      messages: list
          .map((e) => MessageItem.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }

  /// POST /api/messages — recipient by id or by username.
  Future<MessageItem> sendMessage({
    String? recipientId,
    String? username,
    required String body,
  }) async {
    final d =
        await _request('/api/messages', method: 'POST', auth: true, body: {
      if (recipientId != null) 'recipient_id': recipientId,
      if (username != null) 'username': username,
      'body': body,
    });
    final raw = d is Map ? (d['data'] ?? d['message'] ?? d) : null;
    if (raw is Map<String, dynamic>) {
      return MessageItem.fromJson(raw);
    }
    throw ApiException('Message was not accepted');
  }

  // ---- Notifications ----

  /// GET /api/notifications.
  Future<List<NotificationItem>> fetchNotifications() async {
    final d = await _request('/api/notifications', auth: true);
    final list = (d is Map ? d['data'] : d) as List? ?? [];
    return list
        .map((e) => NotificationItem.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// GET /api/notifications/unread-count.
  Future<int> fetchUnreadNotificationCount() async {
    final d = await _request('/api/notifications/unread-count', auth: true);
    return int.tryParse('${d is Map ? d['unread'] ?? 0 : 0}') ?? 0;
  }

  /// POST /api/notifications/:id/read.
  Future<void> markNotificationRead(String id) async {
    await _request('/api/notifications/$id/read', method: 'POST', auth: true);
  }

  /// POST /api/notifications/read-all.
  Future<void> markAllNotificationsRead() async {
    await _request('/api/notifications/read-all', method: 'POST', auth: true);
  }

  /// POST /api/notifications/clear-all (v1.8.5): deletes every
  /// notification server-side. Returns how many were cleared.
  Future<int> clearAllNotifications() async {
    final d = await _request('/api/notifications/clear-all',
        method: 'POST', auth: true);
    return int.tryParse('${d is Map ? d['cleared'] ?? 0 : 0}') ?? 0;
  }

  /// DELETE /api/notifications/:id (v1.8.5): swipe-to-delete one.
  Future<void> deleteNotification(String id) async {
    await _request('/api/notifications/$id', method: 'DELETE', auth: true);
  }

  // ---- Public profiles + follows (v1.4.6) ----

  /// GET /api/users/:username — public; pass auth: true so a logged-in
  /// caller gets the real [PublicProfile.isFollowing] (anonymous loads
  /// get false — [_request] only adds the header when a token exists).
  /// Throws [ApiException] (404) for an unknown username.
  Future<PublicProfile> fetchPublicProfile(String username) async {
    final d = await _request('/api/users/${Uri.encodeComponent(username)}',
        auth: true);
    final raw = d is Map ? (d['data'] ?? d) : null;
    if (raw is Map<String, dynamic>) {
      return PublicProfile.fromJson(raw);
    }
    throw ApiException('Profile was not returned');
  }

  /// POST /api/users/:username/follow → (following, followers).
  /// Idempotent server-side: following twice succeeds and does not
  /// duplicate the row. Throws [ApiException] (400) on self-follow.
  Future<({bool following, int followers})> followUser(String username) async {
    final d = await _request(
        '/api/users/${Uri.encodeComponent(username)}/follow',
        method: 'POST',
        auth: true);
    return (
      following: d['following'] == true,
      followers: int.tryParse('${d['followers'] ?? 0}') ?? 0,
    );
  }

  /// DELETE /api/users/:username/follow → (following, followers).
  /// Idempotent server-side: unfollowing when not following still
  /// succeeds with following false.
  Future<({bool following, int followers})> unfollowUser(
      String username) async {
    final d = await _request(
        '/api/users/${Uri.encodeComponent(username)}/follow',
        method: 'DELETE',
        auth: true);
    return (
      following: d['following'] == true,
      followers: int.tryParse('${d['followers'] ?? 0}') ?? 0,
    );
  }
}

/// Builds an http.Client backed by Cronet (Chromium's network stack) so the
/// TLS fingerprint looks like Chrome to ISP middleboxes. Falls back to the
/// plain dart:io client if Cronet can't initialize.
/// (Same as XcomixApi's client in api.dart; duplicated here because that
/// helper is private to api.dart and this file must not edit api.dart.)
http.Client _buildClient() {
  try {
    final engine = CronetEngine.build(
      cacheMode: CacheMode.memory,
      cacheMaxSize: 2 * 1024 * 1024,
      userAgent: browserUserAgent,
      enableBrotli: true,
    );
    return CronetClient.fromCronetEngine(engine, closeEngine: true);
  } catch (_) {
    return http.Client();
  }
}
