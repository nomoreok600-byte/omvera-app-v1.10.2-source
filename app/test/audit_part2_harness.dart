// Shared harness for the Audit Part 2 tests (v1.4.7 audit).
//
// NOT a test file (no main): imported by audit_part2_shots_test.dart
// (golden captures) and audit_part2_fixes_test.dart (regressions).
//
// What it provides:
// - A fake HttpClient (via HttpOverrides) that answers the xcomix.top
//   API with canned JSON, so Messages / Notifications / thread /
//   Feedback / Forgot password render populated states with no network.
//   SocialApi/XcomixApi fall back to the dart:io client in tests
//   (Cronet cannot build there), which respects HttpOverrides.
//   [AuditHttpOverrides.routeOverride] lets one test replace the
//   canned answers (e.g. an empty conversations list).
// - [AuditStore]: an AppStore that never touches prefs/secure storage
//   or the network, with injectable login state, catalog and lists.
// - [AuditSearchSource]: a catalog source returning canned titles.
// - [AuditPathProvider] + [seedDownloads]: fake app documents dir
//   with a seeded downloads index (page files included — the manager
//   prunes entries whose files are gone).
// - [auditPosts]/[auditLeaders]/[auditBookmark]: canned content.
// - [auditSetPhone]/[auditShell]/[auditSettleFrames]/[auditGolden]:
//   true-phone-width (390x844) pumping + golden capture.
//
// All canned timestamps are ~30s old so timeAgo renders a stable
// "just now" in goldens (no time-dependent pixels).
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/downloads.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/community.dart';
import 'package:xcomix/screens/user_profile.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

// ---------------------------------------------------------------------------
// Fake HTTP (answers the xcomix.top API with canned JSON)
// ---------------------------------------------------------------------------

class _FakeHeaders implements HttpHeaders {
  final Map<String, List<String>> _values = {};
  @override
  void add(String name, Object value, {bool preserveHeaderCase = false}) {
    (_values[name.toLowerCase()] ??= []).add(value.toString());
  }

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    _values[name.toLowerCase()] = [value.toString()];
  }

  @override
  void remove(String name, Object value) {
    _values[name.toLowerCase()]?.remove(value.toString());
  }

  @override
  void removeAll(String name) => _values.remove(name.toLowerCase());

  @override
  String? value(String name) {
    final v = _values[name.toLowerCase()];
    return v == null || v.isEmpty ? null : v.first;
  }

  @override
  List<String>? operator [](String name) => _values[name.toLowerCase()];

  @override
  void forEach(void Function(String name, List<String> values) action) {
    _values.forEach(action);
  }

  @override
  void clear() => _values.clear();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpResponse extends Stream<List<int>>
    implements HttpClientResponse {
  @override
  final int statusCode;
  @override
  final HttpHeaders headers = _FakeHeaders();
  final List<int> _body;

  _FakeHttpResponse(this.statusCode, String body)
      : _body = utf8.encode(body) {
    headers.set(HttpHeaders.contentTypeHeader, 'application/json');
  }

  @override
  int get contentLength => _body.length;
  @override
  bool get isRedirect => false;
  @override
  bool get persistentConnection => false;
  @override
  String get reasonPhrase => statusCode == 200 ? 'OK' : 'Not Found';
  @override
  List<RedirectInfo> get redirects => const [];
  @override
  List<Cookie> get cookies => const [];
  @override
  HttpConnectionInfo? get connectionInfo => null;
  @override
  HttpClientResponseCompressionState get compressionState =>
      HttpClientResponseCompressionState.notCompressed;
  @override
  Future<Socket> detachSocket() =>
      Future<Socket>.error(UnsupportedError('detachSocket'));

  @override
  StreamSubscription<List<int>> listen(void Function(List<int> event)? onData,
      {Function? onError, void Function()? onDone, bool? cancelOnError}) {
    return Stream<List<int>>.value(_body).listen(onData,
        onError: onError, onDone: onDone, cancelOnError: cancelOnError);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpRequest implements HttpClientRequest {
  @override
  final String method;
  @override
  final Uri uri;
  @override
  final HttpHeaders headers = _FakeHeaders();
  @override
  int contentLength = -1;
  @override
  bool followRedirects = false;
  @override
  bool persistentConnection = false;
  @override
  int maxRedirects = 5;
  final BytesBuilder _body = BytesBuilder();
  final _FakeHttpClient _client;

  _FakeHttpRequest(this._client, this.method, this.uri);

  @override
  void add(List<int> data) => _body.add(data);

  @override
  void addError(Object error, [StackTrace? stackTrace]) {}

  @override
  Future<void> addStream(Stream<List<int>> stream) async {
    await for (final chunk in stream) {
      _body.add(chunk);
    }
  }

  @override
  void write(Object? object) {
    if (object != null) _body.add(utf8.encode(object.toString()));
  }

  @override
  void writeAll(Iterable<Object?> objects, [String separator = '']) {
    write(objects.join(separator));
  }

  @override
  void writeln([Object? object = '']) => write('${object ?? ''}\n');

  @override
  void writeCharCode(int charCode) => _body.add([charCode]);

  @override
  Future<void> flush() async {}

  @override
  Future<HttpClientResponse> close() =>
      _client._respond(this, _body.takeBytes());

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpClient implements HttpClient {
  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async =>
      _FakeHttpRequest(this, method, url);

  @override
  Future<HttpClientRequest> getUrl(Uri url) => openUrl('GET', url);
  @override
  Future<HttpClientRequest> postUrl(Uri url) => openUrl('POST', url);
  @override
  Future<HttpClientRequest> deleteUrl(Uri url) => openUrl('DELETE', url);
  @override
  Future<HttpClientRequest> putUrl(Uri url) => openUrl('PUT', url);
  @override
  Future<HttpClientRequest> headUrl(Uri url) => openUrl('HEAD', url);
  @override
  Future<HttpClientRequest> patchUrl(Uri url) => openUrl('PATCH', url);

  @override
  Future<HttpClientRequest> open(
          String method, String host, int port, String path) =>
      openUrl(method, Uri(host: host, port: port, path: path));

  Future<HttpClientResponse> _respond(
      _FakeHttpRequest req, List<int> bodyBytes) async {
    Map<String, dynamic>? body;
    if (bodyBytes.isNotEmpty) {
      try {
        body = jsonDecode(utf8.decode(bodyBytes)) as Map<String, dynamic>;
      } catch (_) {}
    }
    final override = AuditHttpOverrides.routeOverride;
    final (status, payload) = override != null
        ? override(req.method, req.uri, body) ??
            auditRoute(req.method, req.uri, body)
        : auditRoute(req.method, req.uri, body);
    return _FakeHttpResponse(status, jsonEncode(payload));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Install with `HttpOverrides.global = AuditHttpOverrides();` in
/// setUpAll (and restore `HttpOverrides.global = null` in tearDownAll).
class AuditHttpOverrides extends HttpOverrides {
  /// When set, answers requests first; returning null falls through
  /// to the canned [auditRoute]. Reset to null after the test that
  /// sets it.
  static (int, Map<String, dynamic>)? Function(
          String method, Uri uri, Map<String, dynamic>? body)?
      routeOverride;

  @override
  HttpClient createHttpClient(SecurityContext? context) => _FakeHttpClient();
}

/// Canned backend. Every timestamp is ~30s old so timeAgo is a stable
/// "just now" in goldens.
(int, Map<String, dynamic>) auditRoute(
    String method, Uri uri, Map<String, dynamic>? body) {
  final p = uri.path;
  final ts = DateTime.now()
      .subtract(const Duration(seconds: 30))
      .toIso8601String();
  if (method == 'GET' && p == '/api/messages/conversations') {
    return (200, {
      'data': [
        {
          'user_id': '1',
          'username': 'Jonathan',
          'avatar_url': '',
          'last_body': 'Im the admin',
          'last_at': ts,
          'last_from_me': true,
          'unread': 0,
        },
        {
          'user_id': '2',
          'username': 'OhKayla',
          'avatar_url': '',
          'last_body': 'Hello',
          'last_at': ts,
          'last_from_me': true,
          'unread': 0,
        },
        {
          'user_id': '3',
          'username': 'AReallyLongUsernameThatKeepsGoingAndGoing',
          'avatar_url': '',
          'last_body':
              'This is a very long last message that should ellipsize instead of overflowing the row or pushing the timestamp off the screen',
          'last_at': ts,
          'last_from_me': false,
          'unread': 12,
        },
      ],
    });
  }
  if (method == 'GET' && p.startsWith('/api/messages/')) {
    final id = p.split('/').last;
    final name = id == '1'
        ? 'Jonathan'
        : id == '2'
            ? 'OhKayla'
            : 'AReallyLongUsernameThatKeepsGoingAndGoing';
    return (200, {
      'user': {'id': id, 'username': name},
      'data': [
        {
          'id': 'm1',
          'sender_id': id,
          'recipient_id': 'me',
          'body': 'Hey, have you read the latest chapter yet?',
          'is_read': true,
          'created_at': ts,
        },
        {
          'id': 'm2',
          'sender_id': 'me',
          'recipient_id': id,
          'body':
              'Yes! It was incredible — the art on the double-page spread alone is worth the wait, and the cliffhanger at the end has me counting the days until the next one drops.',
          'is_read': true,
          'created_at': ts,
        },
        {
          'id': 'm3',
          'sender_id': id,
          'recipient_id': 'me',
          'body':
              'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
          'is_read': true,
          'created_at': ts,
        },
      ],
    });
  }
  if (method == 'POST' && p == '/api/messages') {
    return (200, {
      'data': {
        'id': 'm-new',
        'sender_id': 'me',
        'recipient_id': '${body?['recipient_id'] ?? '1'}',
        'body': '${body?['body'] ?? ''}',
        'is_read': false,
        'created_at': ts,
      },
    });
  }
  if (method == 'GET' && p == '/api/notifications') {
    return (200, {
      'data': [
        {
          'id': 'n1',
          'type': 'new_chapter',
          'title':
              'New chapter: One Piece Ch. 1147 is out now with a very long title that must ellipsize',
          'body':
              'A brand-new chapter just landed for a title in your library, and the description here is deliberately long so the row layout has to wrap it instead of overflowing.',
          'created_at': ts,
          'is_read': false,
        },
        {
          'id': 'n2',
          'type': 'post_like',
          'title': 'Post liked',
          'body': 'Jonathan liked your community post.',
          'created_at': ts,
          'is_read': false,
        },
        {
          'id': 'n3',
          'type': 'message',
          'title': 'New message',
          'body': 'OhKayla sent you a message.',
          'created_at': ts,
          'is_read': true,
        },
      ],
    });
  }
  if (method == 'GET' && p == '/api/notifications/unread-count') {
    return (200, {'unread': 2});
  }
  if (method == 'POST' &&
      (p == '/api/notifications/read-all' ||
          (p.startsWith('/api/notifications/') && p.endsWith('/read')))) {
    return (200, {'ok': true});
  }
  if (method == 'POST' && p == '/api/feedback') {
    return (200, {'id': 'fb-1'});
  }
  if (method == 'POST' && p == '/api/auth/forgot') {
    return (200, {
      'message':
          'If an account exists, a reset code has been created. Ask a site admin for your code.'
    });
  }
  if (method == 'POST' && p == '/api/auth/reset') {
    return (200, {'message': 'Password reset. You can now sign in.'});
  }
  return (404, {'error': 'not found'});
}

// ---------------------------------------------------------------------------
// Fake store / catalog / path provider
// ---------------------------------------------------------------------------

class AuditPathProvider extends PathProviderPlatform {
  final String docsPath;
  AuditPathProvider(this.docsPath);

  @override
  Future<String?> getApplicationDocumentsPath() async => docsPath;

  @override
  Future<String?> getTemporaryPath() async => docsPath;
}

class AuditStore extends AppStore {
  final bool _signedIn;
  final bool _adultMode;
  final Map<String, dynamic>? _account;
  final CatalogService _catalogValue;
  final List<Manga> _bookmarks;
  final List<({Manga manga, String chapterId})> _history;

  AuditStore({
    bool signedIn = false,
    bool adult = false,
    Map<String, dynamic>? user,
    CatalogService? catalog,
    List<Manga> bookmarks = const [],
    List<({Manga manga, String chapterId})> history = const [],
  })  : _signedIn = signedIn,
        _adultMode = adult,
        _account = user,
        _catalogValue = catalog ?? CatalogService(),
        _bookmarks = bookmarks,
        _history = history;

  @override
  bool get loggedIn => _signedIn;

  @override
  Map<String, dynamic>? get user => _account;

  @override
  bool get adult => _adultMode;

  @override
  CatalogService get catalog => _catalogValue;

  @override
  void noteLoadFailed() {}

  @override
  List<Manga> guestBookmarkMangas() => List.of(_bookmarks);

  @override
  List<({Manga manga, String chapterId})> continueReading() =>
      List.of(_history);

  // v1.4.9: a signed-in user's stats come from the SERVER lists, not
  // the local guest lists (You/Library share AppStore's cached server
  // lists). This fake's "2 bookmarks, 1 history" therefore lives on
  // the server side too — the same titles — so the You golden keeps
  // rendering 2 / 1. Guests keep the local lists (server returns []).
  @override
  Future<List<LibraryEntry>> serverLibrary() async => _signedIn
      ? _bookmarks
          .map((m) =>
              LibraryEntry(id: m.id, status: 'reading', manga: m))
          .toList()
      : [];

  @override
  Future<List<HistoryEntry>> serverHistory() async => _signedIn
      ? _history
          .map((e) => HistoryEntry(
                mangaId: e.manga.id,
                chapterId: e.chapterId,
                title: e.manga.title,
                slug: e.manga.slug,
                coverUrl: e.manga.coverUrl,
                isAdult: e.manga.isAdult,
              ))
          .toList()
      : [];
}

/// Signed-in store for the common case: rifat, 2 bookmarks, 1 history.
AuditStore auditSignedInStore({CatalogService? catalog}) => AuditStore(
      signedIn: true,
      user: {
        'id': 'me',
        'username': 'rifat',
        'email': 'rifat@example.com',
      },
      catalog: catalog,
      bookmarks: [auditBookmark('One Piece'), auditBookmark('Naruto')],
      history: [(manga: auditBookmark('One Piece'), chapterId: 'ch-1')],
    );

class AuditSearchSource implements SourceClient {
  final bool throwOnSearch;
  AuditSearchSource({this.throwOnSearch = false});

  @override
  String get key => 'katana';
  @override
  String get origin => 'https://example.invalid';
  @override
  bool get isAdult => false;
  @override
  String get defaultType => 'Manga';

  static const _results = [
    ListItem(
        url: 'https://example.invalid/manga/one-piece',
        title: 'One Piece',
        status: 'Ongoing'),
    ListItem(
        url: 'https://example.invalid/manga/long-title',
        title:
            'A Very Long Manga Title That Keeps Going And Going And Going',
        status: 'Ongoing'),
    ListItem(
        url: 'https://example.invalid/manga/naruto',
        title: 'Naruto',
        status: 'Completed'),
    ListItem(
        url: 'https://example.invalid/manga/bleach',
        title: 'Bleach',
        status: 'Ongoing'),
    ListItem(
        url: 'https://example.invalid/manga/jujutsu-kaisen',
        title: 'Jujutsu Kaisen',
        status: 'Ongoing'),
    ListItem(
        url: 'https://example.invalid/manga/solo-leveling',
        title: 'Solo Leveling',
        status: 'Ongoing'),
  ];

  @override
  Future<List<ListItem>> latest({int page = 1}) async => [];
  @override
  Future<List<ListItem>> popular() async => [];
  @override
  Future<List<ListItem>> completed({int page = 1}) async => [];
  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async {
    if (throwOnSearch) throw Exception('source down');
    return _results;
  }

  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async =>
      [];
  @override
  Future<List<Genre>> genreList() async => [];
  @override
  Future<MangaDetail> detail(String detailUrl) async =>
      throw UnimplementedError();
  @override
  Future<List<String>> chapterPages(String chapterUrl, String mangaUrl) async =>
      [];
}

class AuditProfileService implements UserProfileService {
  final PublicProfile profile;
  AuditProfileService(this.profile);

  @override
  Future<PublicProfile> fetchPublicProfile(String username) async => profile;

  @override
  Future<({bool following, int followers})> followUser(String username) async =>
      (following: true, followers: (profile.followers ?? 0) + 1);

  @override
  Future<({bool following, int followers})> unfollowUser(
          String username) async =>
      (following: false, followers: (profile.followers ?? 0) - 1);
}

/// Seed a downloads index under [docsPath] plus the page files the
/// manager requires (it prunes entries whose files are gone).
Future<void> seedDownloads(
    String docsPath, List<DownloadedChapter> chapters) async {
  final index = File('$docsPath/downloads/index.json');
  await index.create(recursive: true);
  await index.writeAsString(jsonEncode({
    'version': 1,
    'chapters': chapters.map((c) => c.toJson()).toList(),
    'partial': [],
  }));
  for (final c in chapters) {
    final dirName = sha256.convert(utf8.encode(c.chapterId)).toString();
    final dir = Directory('$docsPath/downloads/${c.mangaSlug}/$dirName');
    await dir.create(recursive: true);
    for (var i = 1; i <= c.pageCount; i++) {
      final name = 'page_${i.toString().padLeft(3, '0')}.jpg';
      await File('${dir.path}/$name')
          .writeAsBytes([0xFF, 0xD8, 0xFF, 0xD9]);
    }
  }
}

/// Init the DownloadManager in the REAL zone: init() started inside
/// the fake-async zone never completes (its file IO stalls there).
Future<void> initDownloadsForTest(WidgetTester tester) async {
  await tester.runAsync(() async {
    await DownloadManager.instance
        .init()
        .timeout(const Duration(seconds: 10));
  });
}

// ---------------------------------------------------------------------------
// Canned content
// ---------------------------------------------------------------------------

List<CommunityPost> auditPosts() => [
      CommunityPost(
        id: 'p1',
        username: 'rifat',
        body:
            'Just finished the latest chapter — the cliffhanger is unreal. What did everyone else think of the twist at the end?',
        createdAt: DateTime.now()
            .subtract(const Duration(seconds: 30))
            .toIso8601String(),
        likes: 12,
      ),
      CommunityPost(
        id: 'p2',
        username: 'AReallyLongUsernameThatKeepsGoingAndGoing',
        body:
            'This is a deliberately long post body that should wrap across several lines without overflowing the card or pushing anything off the edge of the screen at phone width.',
        createdAt: DateTime.now()
            .subtract(const Duration(seconds: 30))
            .toIso8601String(),
        likes: 128,
        liked: true,
      ),
      CommunityPost(
        id: 'p3',
        username: 'alice',
        body: 'Short post.',
        createdAt: DateTime.now()
            .subtract(const Duration(seconds: 30))
            .toIso8601String(),
        likes: 0,
      ),
      CommunityPost(
        id: 'p4',
        username: 'bob',
        body: 'Replying to rifat — I agree, that twist came out of nowhere!',
        parentId: 'p1',
        createdAt: DateTime.now()
            .subtract(const Duration(seconds: 30))
            .toIso8601String(),
        likes: 3,
      ),
    ];

List<LeaderboardUser> auditLeaders() => [
      LeaderboardUser(
          rank: 1,
          id: 'u1',
          username: 'top-reader',
          avatarUrl: '',
          comments: 412,
          reviews: 87,
          followers: 1234,
          score: 9876),
      LeaderboardUser(
          rank: 2,
          id: 'u2',
          username: 'AReallyLongUsernameThatKeepsGoingAndGoing',
          avatarUrl: '',
          comments: 300,
          reviews: 40,
          followers: 999,
          score: 5432),
      LeaderboardUser(
          rank: 3,
          id: 'u3',
          username: 'third-place',
          avatarUrl: '',
          comments: 10,
          reviews: 4,
          followers: 50,
          score: 41),
      LeaderboardUser(
          rank: 47,
          id: 'u47',
          username: 'mid-pack-member',
          avatarUrl: '',
          comments: 2,
          reviews: 0,
          followers: 1,
          score: 5),
    ];

Manga auditBookmark(String title) => makeManga(
      source: 'katana',
      sourceUrl: 'https://example.invalid/manga/${title.toLowerCase()}',
      title: title,
    );

// ---------------------------------------------------------------------------
// Pumping helpers (true phone width: 390x844 logical)
// ---------------------------------------------------------------------------

void auditSetPhone(WidgetTester tester) {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
}

Widget auditShell(AppStore store, Widget home) {
  return ChangeNotifierProvider<AppStore>.value(
    value: store,
    child: MaterialApp(
      theme: XcomixTheme.themeFor(false),
      home: home,
    ),
  );
}

/// Let Entrance animations (max ~280ms delay + 450ms) finish.
Future<void> auditSettleFrames(WidgetTester tester, {int frames = 8}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 300));
  }
}

Future<void> auditGolden(
    WidgetTester tester, String name, Finder finder) async {
  await auditSettleFrames(tester);
  await expectLater(
      finder, matchesGoldenFile('goldens/audit2/$name.png'));
}
