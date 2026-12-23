import 'dart:async';
import 'dart:convert';

import 'package:cronet_http/cronet_http.dart';
import 'package:http/http.dart' as http;

import 'comments.dart';
import 'models.dart';
import 'screens/community.dart';
import 'screens/notifications.dart';

/// XCOMIX accounts + library/history sync client (thin backend on xcomix.top).
///
/// The old catalog backend at https://www.a3555bet.com is DEAD (deleted
/// 2026-11-08). This client serves accounts and sync ONLY. All manga
/// catalog/detail/chapter data now comes directly from source sites via
/// CatalogService (lib/catalog.dart) — nothing in this file fetches catalog
/// data anymore.
///
/// The thin backend on https://xcomix.top is LIVE (2026-11-08, /api/health
/// {"ok":true,"db":"up"}). Every method here throws an ApiException when
/// the backend is unreachable (network error / non-2xx); screens fall back
/// to local guest data, so the app keeps working logged-out.
///
/// Community leaderboard: top members ranked by activity
/// (comments x2, reviews x3, followers x5, library x1).
/// Served by the thin xcomix.top backend at /api/community/leaderboard;
/// returns an empty list (and the section stays hidden) until the backend
/// serves it. The backend accepts the same aggregates the old site used.

/// Thin accounts/sync backend base URL, baked in at build time via
/// --dart-define=API_BASE=...
const String apiBase =
    String.fromEnvironment('API_BASE', defaultValue: 'https://xcomix.top');

/// Browser-like User-Agent so ISP middleboxes treat us like Chrome, not a bot.
const String browserUserAgent =
    'Mozilla/5.0 (Linux; Android 15; V2338A) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36';

class ApiException implements Exception {
  final String message;
  final int status;
  final String? code; // e.g. ADULT_REQUIRED

  ApiException(this.message, {this.status = 0, this.code});

  @override
  String toString() => message;
}

typedef TokenProvider = Future<String?> Function();

/// Builds an http.Client backed by Cronet (Chromium's network stack) so the
/// TLS fingerprint looks like Chrome to ISP middleboxes. Falls back to the
/// plain dart:io client if Cronet can't initialize.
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

class XcomixApi {
  final TokenProvider tokenProvider;
  late final http.Client _client;

  XcomixApi({required this.tokenProvider}) {
    _client = _buildClient();
  }

  static const _timeout = Duration(seconds: 40);

  /// Auth calls (login/register/forgot/reset) get a SHORTER timeout: the
  /// live server once hung ~20s on a login, leaving the app spinning with
  /// no error. 15s is generous (a healthy login answers in ~2s) and turns
  /// a stall into a clear, retryable "Login timed out" instead of a silent
  /// hang. Other calls keep the 40s default (library sync can be slow).
  static const _authTimeout = Duration(seconds: 15);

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
    Duration? timeout,
    String? timeoutMessage,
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
    final effectiveTimeout = timeout ?? _timeout;
    http.Response res;
    try {
      if (method == 'POST') {
        res = await _client
            .post(uri,
                headers: headers, body: body != null ? jsonEncode(body) : null)
            .timeout(effectiveTimeout);
      } else if (method == 'DELETE') {
        res = await _client
            .delete(uri, headers: headers)
            .timeout(effectiveTimeout);
      } else {
        res =
            await _client.get(uri, headers: headers).timeout(effectiveTimeout);
      }
    } on TimeoutException {
      // A stall is surfaced as a plain, retryable message — never a silent
      // hang, never a raw "TimeoutException after 0:00:15.000000".
      throw ApiException(
        timeoutMessage ?? 'Request timed out, please try again',
        code: 'TIMEOUT',
      );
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

  // ---- Auth ----

  Future<({String token, Map<String, dynamic> user})> login(
      String identifier, String password) async {
    final d = await _request('/api/auth/login',
        method: 'POST',
        body: {'email': identifier, 'password': password},
        timeout: _authTimeout,
        timeoutMessage: 'Login timed out, please try again');
    return (
      token: '${d['token'] ?? ''}',
      user: (d['user'] as Map?)?.cast<String, dynamic>() ?? {},
    );
  }

  Future<({String token, Map<String, dynamic> user})> register(
      String username, String email, String password) async {
    final d = await _request('/api/auth/register',
        method: 'POST',
        body: {
          'username': username,
          'email': email,
          'password': password,
        },
        timeout: _authTimeout,
        timeoutMessage: 'Register timed out, please try again');
    return (
      token: '${d['token'] ?? ''}',
      user: (d['user'] as Map?)?.cast<String, dynamic>() ?? {},
    );
  }

  /// POST /api/auth/forgot — asks the server to create a reset code for
  /// the account. The server ALWAYS answers the same generic success
  /// (never reveals whether the account exists, never returns the code);
  /// returns the server's message for the "request sent" state.
  Future<String> requestPasswordReset(String identifier) async {
    final d = await _request('/api/auth/forgot',
        method: 'POST',
        body: {'email': identifier},
        timeout: _authTimeout,
        timeoutMessage: 'Request timed out, please try again');
    return '${d['message'] ?? 'If an account exists, a reset code has been created. Ask a site admin for your code.'}';
  }

  /// POST /api/auth/reset — completes a reset with the admin-issued code.
  Future<String> resetPassword(String code, String newPassword) async {
    final d = await _request('/api/auth/reset',
        method: 'POST',
        body: {'code': code, 'new_password': newPassword},
        timeout: _authTimeout,
        timeoutMessage: 'Request timed out, please try again');
    return '${d['message'] ?? 'Password reset. You can now sign in.'}';
  }

  /// GET /api/auth/reset-requests — admin-only list of pending reset codes
  /// (code, username, email, created/expires at). Throws ApiException 403
  /// for non-admins; the screen that calls this is admin-only by design.
  Future<List<Map<String, dynamic>>> fetchResetRequests() async {
    final d = await _request('/api/auth/reset-requests', auth: true);
    return ((d['data'] as List?) ?? [])
        .map((e) => (e as Map).cast<String, dynamic>())
        .toList();
  }

  Future<Map<String, dynamic>> fetchMe() async {
    final d = await _request('/api/auth/me', auth: true);
    return (d['user'] as Map?)?.cast<String, dynamic>() ?? {};
  }

  // ---- Library ----

  Future<List<LibraryEntry>> fetchLibrary() async {
    final d = await _request('/api/library', auth: true);
    return ((d['data'] as List?) ?? [])
        .map((e) => LibraryEntry.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<({bool inLibrary, Map<String, dynamic>? entry})> libraryStatus(
      String mangaId) async {
    final d = await _request(
        '/api/library/status/${Uri.encodeComponent(mangaId)}',
        auth: true);
    return (
      inLibrary: d['in_library'] == true,
      entry: (d['entry'] as Map?)?.cast<String, dynamic>(),
    );
  }

  Future<void> addToLibrary(String mangaId,
      {String status = 'reading',
      String? title,
      String? slug,
      String? coverUrl,
      String? type,
      String? mangaStatus,
      bool? isAdult,
      String? sourceUrl}) async {
    await _request('/api/library',
        method: 'POST',
        body: {
          'manga_id': mangaId,
          'status': status,
          if (title != null) 'title': title,
          if (slug != null) 'slug': slug,
          if (coverUrl != null) 'cover_url': coverUrl,
          if (type != null) 'type': type,
          if (mangaStatus != null) 'manga_status': mangaStatus,
          if (isAdult != null) 'is_18_plus': isAdult,
          // SOURCE_URL PERSISTENCE (v1.5.2, app side): the detail
          // page URL is sent when the caller has one, so the server
          // can store it once the column exists (migration 010, see
          // report). The current server ignores unknown fields, so
          // sending it now is safe; only http(s) URLs are sent, so
          // a relative or empty value can never 400 the call.
          if (sourceUrl != null && sourceUrl.startsWith('http'))
            'source_url': sourceUrl,
        },
        auth: true);
  }

  Future<void> removeFromLibrary(String mangaId) async {
    await _request('/api/library/${Uri.encodeComponent(mangaId)}',
        method: 'DELETE', auth: true);
  }

  Future<List<HistoryEntry>> fetchHistory() async {
    final d = await _request('/api/library/history', auth: true);
    return ((d['data'] as List?) ?? [])
        .map((e) => HistoryEntry.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// Remove one title from reading history (v1.8.6).
  Future<void> removeHistory(String mangaId) async {
    await _request('/api/library/history/${Uri.encodeComponent(mangaId)}',
        method: 'DELETE', auth: true);
  }

  Future<void> pushHistory(String mangaId, String? chapterId,
      {String? title,
      String? slug,
      String? coverUrl,
      bool? isAdult,
      String? sourceUrl}) async {
    await _request('/api/library/history', method: 'POST', auth: true, body: {
      'manga_id': mangaId,
      if (chapterId != null) 'chapter_id': chapterId,
      if (title != null) 'title': title,
      if (slug != null) 'slug': slug,
      if (coverUrl != null) 'cover_url': coverUrl,
      // STRICT TWO-MODE: the snapshot must carry the mode flag so
      // history can be filtered per mode (addToLibrary already sends
      // it). The reader call site passes it (v1.3.1 assembly), and
      // the server stores it (migration 004 adds is_18_plus to
      // reading_history) — server history can now actually split.
      if (isAdult != null) 'is_18_plus': isAdult,
      // SOURCE_URL PERSISTENCE (v1.5.2, app side): same as
      // addToLibrary — sent when the caller has one, ignored by the
      // current server, stored once migration 010 lands (see report).
      if (sourceUrl != null && sourceUrl.startsWith('http'))
        'source_url': sourceUrl,
    });
  }

  /// Community leaderboard: top members ranked by activity
  /// (comments x2, reviews x3, followers x5, library x1).
  /// Served by the thin xcomix.top backend; empty list until it exists.
  Future<List<LeaderboardUser>> fetchLeaderboard() async {
    final d = await _request('/api/community/leaderboard');
    return ((d['data'] as List?) ?? [])
        .map((e) => LeaderboardUser.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  // ---- Feedback (v1.4.0) ----

  /// POST /api/feedback — bug reports and feature requests. Works for
  /// guests too: [installId] is always sent; the Bearer token is added
  /// only when logged in ([_request] with auth: true adds the header
  /// only when a token exists). Returns the created feedback id.
  Future<String> submitFeedback({
    required String type,
    required String title,
    required String body,
    String? installId,
  }) async {
    final d = await _request('/api/feedback',
        method: 'POST',
        auth: true,
        body: {
          'type': type,
          'title': title,
          'body': body,
          if (installId != null && installId.isNotEmpty)
            'install_id': installId,
        },
        timeout: _authTimeout,
        timeoutMessage: 'Request timed out, please try again');
    return '${(d is Map ? (d['id'] ?? '') : '')}';
  }

  // ---- App version / update check (v1.4.0) ----

  /// GET /api/app/version (public). Returns null when the backend
  /// publishes no version ({version: null}) or the call fails — the
  /// caller then does nothing (no prompt, no error).
  Future<AppVersionInfo?> fetchAppVersion() async {
    try {
      final d = await _request('/api/app/version');
      if (d is! Map) return null;
      final raw = d['version'];
      if (raw == null && !d.containsKey('version_name')) return null;
      final v = raw is Map<String, dynamic>
          ? raw
          : raw is Map
              ? raw.cast<String, dynamic>()
              : d.cast<String, dynamic>();
      if (v['version_name'] == null && v['version_code'] == null) {
        return null;
      }
      return AppVersionInfo(
        versionName: '${v['version_name'] ?? ''}',
        versionCode: int.tryParse('${v['version_code'] ?? 0}') ?? 0,
        apkUrl: '${v['apk_url'] ?? ''}',
        changelog: '${v['changelog'] ?? ''}',
        mandatory: v['mandatory'] == true,
      );
    } catch (_) {
      return null;
    }
  }

  // ---- View events (v1.4.0) ----

  /// POST /api/views — batched detail/chapter view events. Best
  /// effort: failures are swallowed here (the reporter decides
  /// retry/drop), never thrown to the reader.
  Future<void> postViewEvents(List<Map<String, dynamic>> events,
      {String? installId}) async {
    final withId = events
        .map((e) => {
              ...e,
              if (installId != null && installId.isNotEmpty)
                'install_id': installId,
            })
        .toList();
    await _request('/api/views',
        method: 'POST', auth: true, body: {'events': withId});
  }

  // ---- Source health (v1.4.0) ----

  /// POST /api/source-health — best effort, never throws (catalog
  /// calls must never block on it).
  Future<void> reportSourceHealth(String source, String status,
      {String? installId}) async {
    try {
      await _request('/api/source-health',
          method: 'POST',
          auth: true,
          body: {
            'source': source,
            'status': status,
            if (installId != null && installId.isNotEmpty)
              'install_id': installId,
          },
          timeout: const Duration(seconds: 10));
    } catch (_) {
      // Best effort only.
    }
  }

  // ---- Comments ----

  /// GET /api/comments?manga_id=...&chapter_id=... (chapter_id omitted
  /// when null). Throws ApiException while the backend doesn't serve it;
  /// callers show a graceful "not available yet" empty state, never fake
  /// comments.
  Future<List<Comment>> fetchComments(String mangaId,
      {String? chapterId}) async {
    final d = await _request('/api/comments', query: {
      'manga_id': mangaId,
      if (chapterId != null) 'chapter_id': chapterId,
    });
    final list = (d is Map ? d['data'] : d) as List? ?? [];
    return list
        .map((e) => Comment.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// POST /api/comments — returns the created comment when the backend
  /// echoes it, null otherwise (callers refetch the list either way).
  Future<Comment?> postComment({
    required String mangaId,
    String? chapterId,
    required String text,
    int? rating,
  }) async {
    final d =
        await _request('/api/comments', method: 'POST', auth: true, body: {
      'manga_id': mangaId,
      if (chapterId != null) 'chapter_id': chapterId,
      'body': text,
      if (rating != null) 'rating': rating,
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

  // ---- Community posts ----

  /// GET /api/community/posts — community wall posts. Throws ApiException
  /// until the thin backend serves it; callers show an empty state.
  Future<List<CommunityPost>> fetchCommunityPosts() async {
    final d = await _request('/api/community/posts');
    final list = (d is Map ? d['data'] : d) as List? ?? [];
    return list
        .map((e) => CommunityPost.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  // ---- Notifications ----

  /// GET /api/notifications — the signed-in user's notifications.
  /// Throws ApiException until the thin backend serves it; callers show
  /// a graceful empty state. No mark-all-read here: the thin backend has
  /// no such endpoint yet, and it must not be faked client-side.
  Future<List<NotificationItem>> fetchNotifications() async {
    final d = await _request('/api/notifications', auth: true);
    final list = (d is Map ? d['data'] : d) as List? ?? [];
    return list
        .map((e) => NotificationItem.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  // ---- Folders (API layer only — no folder UI exists yet) ----

  /// GET /api/library/folders — the user's library folders.
  /// Matches the old website's endpoint; the thin backend does not serve
  /// it yet, so this throws ApiException until it does.
  Future<List<Folder>> fetchFolders() async {
    final d = await _request('/api/library/folders', auth: true);
    final list = (d is Map ? d['data'] : d) as List? ?? [];
    return list.map((e) => Folder.fromJson(e as Map<String, dynamic>)).toList();
  }

  /// POST /api/library/folders — returns the created folder when the
  /// backend echoes it, null otherwise.
  Future<Folder?> createFolder(String name) async {
    final d = await _request('/api/library/folders',
        method: 'POST', auth: true, body: {'name': name});
    final raw = d is Map ? (d['data'] ?? d['folder'] ?? d) : null;
    if (raw is Map<String, dynamic> && raw['id'] != null) {
      try {
        return Folder.fromJson(raw);
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  /// DELETE /api/library/folders/:id.
  Future<void> deleteFolder(String id) async {
    await _request('/api/library/folders/$id', method: 'DELETE', auth: true);
  }
}

/// A library folder (website: folders table). The thin backend's library
/// rows already carry folder_id, but no /api/library/folders endpoints
/// exist yet and POST /api/library ignores folder_id — so folders can only
/// be listed/created/deleted once the backend adds the routes, and moving
/// a title into a folder needs a backend change too.
class Folder {
  final String id;
  final String name;
  final int count;

  Folder({required this.id, required this.name, this.count = 0});

  factory Folder.fromJson(Map<String, dynamic> j) => Folder(
        id: '${j['id'] ?? ''}',
        name: '${j['name'] ?? 'Untitled'}',
        count: int.tryParse('${j['count'] ?? j['manga_count'] ?? 0}') ?? 0,
      );
}

/// Published app version from GET /api/app/version (v1.4.0).
class AppVersionInfo {
  final String versionName;
  final int versionCode;
  final String apkUrl;
  final String changelog;
  final bool mandatory;

  const AppVersionInfo({
    required this.versionName,
    required this.versionCode,
    required this.apkUrl,
    required this.changelog,
    required this.mandatory,
  });
}

/// Strip scraped HTML junk from titles/synopses (mirrors the web decodeEntities).
String cleanText(String input) {
  var s = input
      .replaceAll(RegExp(r'<\s*br\s*/?\s*>', caseSensitive: false), '\n')
      .replaceAll(RegExp(r'</(p|div|li)\s*>', caseSensitive: false), '\n')
      .replaceAll(RegExp(r'<[^>]+>'), '')
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&nbsp;', ' ')
      .replaceAll('\u2019', '\u2019');
  s = s
      .replaceAll(RegExp(r'[ \t]+\n'), '\n')
      .replaceAll(RegExp(r'\n{3,}'), '\n\n');
  return s.trim();
}

/// Compact relative time ("3h ago"), mirroring the web timeAgo.
String timeAgo(String? input) {
  if (input == null || input.isEmpty) return '';
  final d = DateTime.tryParse(input);
  if (d == null) return '';
  final secs = DateTime.now().difference(d).inSeconds;
  if (secs < 60) return 'just now';
  final mins = secs ~/ 60;
  if (mins < 60) return '${mins}m ago';
  final hrs = mins ~/ 60;
  if (hrs < 24) return '${hrs}h ago';
  final days = hrs ~/ 24;
  if (days < 30) return '${days}d ago';
  final months = days ~/ 30;
  if (months < 12) return '${months}mo ago';
  return '${months ~/ 12}y ago';
}
