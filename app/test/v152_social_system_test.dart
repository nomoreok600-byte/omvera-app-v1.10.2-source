// Fix Agent D (v1.5.2) — Social + You/Profile + Settings + Auth +
// Onboarding + Notifications + System regression tests.
//
// Each test FAILS on the v1.5.1 tree and PASSES with the v1.5.2 fixes:
//   1. Community nested replies: a reply to a reply was silently
//      dropped (only direct children of a top-level post rendered),
//      and replies had no Reply button, so nesting could never be
//      created from the app either.
//   2. Notifications: the server's manga_key/chapter_key were dropped
//      at parse time, so a new-chapter row's tap could only mark it
//      read — it never opened the title's detail screen.
//   3. Messages: the populated conversation list had no test seam
//      (unlike Community/Leaderboard), so it could never be rendered
//      in a test — and the Social hub could not forward one either.
//   4. Profile: bio, banner, comments, reviews and library stats
//      returned by GET /api/users/:username were dropped from the
//      screen (only followers/following/score/rank showed).
//   5. Settings: no manual update check (launch-time check only).
//   6. You/Settings Website tiles were dead (no onTap at all).
//   7. You About tile showed a hardcoded 'Version 1.4.0' fallback
//      when the real version was unavailable (stale since 1.5.0).
//   8. SocialApi turned a stall into raw Dart text
//      ('Network error: TimeoutException after 0:00:40...') instead
//      of the clean 'Request timed out' ApiException api.dart sends.
//
// No live network is used: fake store/services answer, and the
// SocialApi timeout test uses a MockClient that throws.
//
// Run with: flutter test test/v152_social_system_test.dart
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/api.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/community.dart';
import 'package:xcomix/screens/detail.dart';
import 'package:xcomix/screens/messages.dart';
import 'package:xcomix/screens/notifications.dart';
import 'package:xcomix/screens/settings.dart';
import 'package:xcomix/screens/social.dart';
import 'package:xcomix/screens/user_profile.dart';
import 'package:xcomix/screens/you.dart';
import 'package:xcomix/social_api.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

/// Fake store: never touches SharedPreferences / secure storage.
/// [countsReady] makes the You screen render real counts without
/// triggering a server refresh (which would hit the network).
class _FakeStore extends AppStore {
  final bool _signedIn;
  final String _username;
  final bool _countsReady;

  _FakeStore({
    bool signedIn = false,
    String username = 'rifat',
    bool countsReady = false,
  })  : _signedIn = signedIn,
        _username = username,
        _countsReady = countsReady {
    api = XcomixApi(tokenProvider: () async => null);
  }

  @override
  bool get loggedIn => _signedIn;

  @override
  Map<String, dynamic>? get user =>
      _signedIn ? {'username': _username} : null;

  @override
  bool get libraryCountsReady => _countsReady;

  @override
  Manga mangaWithLocalSource(Manga wanted) => wanted;

  // DetailScreen (pushed by the notification tap test) loads through
  // the store's catalog: the fake fails fast instead of attempting a
  // real source fetch, and there is no local snapshot to fall back
  // to — so the screen lands on its friendly error state, quickly,
  // with no network and no uninitialised-prefs access.
  @override
  CatalogService get catalog => _FakeCatalog();

  @override
  ({Manga manga, String chapterId})? localDetailSnapshot(Manga wanted) =>
      null;

  // The real one schedules a 5s connectivity re-check timer, which
  // outlives a widget test and trips the test binding's pending-timer
  // assertion. The screens only need the call to exist.
  @override
  void noteLoadFailed() {}
}

class _FakeCatalog extends CatalogService {
  @override
  Future<MangaDetail> detail(Manga manga) async =>
      throw ApiException('unavailable');
}

class _FakeProfileService implements UserProfileService {
  final PublicProfile profile;
  _FakeProfileService(this.profile);

  @override
  Future<PublicProfile> fetchPublicProfile(String username) async =>
      profile;

  @override
  Future<({bool following, int followers})> followUser(
          String username) async =>
      (following: true, followers: (profile.followers ?? 0) + 1);

  @override
  Future<({bool following, int followers})> unfollowUser(
          String username) async =>
      (following: false, followers: profile.followers ?? 0);
}

Future<void> _pump(
  WidgetTester tester,
  Widget child,
  AppStore store,
) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ChangeNotifierProvider<AppStore>.value(
      value: store,
      child: Material(
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: child,
        ),
      ),
    ),
  );
  // Bounded pumps (never pumpAndSettle: shimmer animates).
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
  await tester.pump(const Duration(milliseconds: 100));
}

/// Tall viewport for the long Settings list (a ListView only builds
/// visible children; the lower sections would otherwise never appear).
Future<void> _pumpTall(
  WidgetTester tester,
  Widget child,
  AppStore store,
) async {
  tester.view.physicalSize = const Size(390 * 3, 3600 * 3);
  tester.view.devicePixelRatio = 3.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    ChangeNotifierProvider<AppStore>.value(
      value: store,
      child: Material(
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: child,
        ),
      ),
    ),
  );
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 300));
  }
}

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null,
    );
  });

  group('Community nested replies (v1.5.2 D1)', () {
    testWidgets('a reply to a reply renders, with its own Reply button',
        (tester) async {
      final posts = [
        CommunityPost(
            id: 'p1', username: 'alice', body: 'Top post', likes: 2),
        CommunityPost(
            id: 'p2',
            username: 'bob',
            body: 'Reply to top',
            parentId: 'p1',
            likes: 1),
        CommunityPost(
            id: 'p3',
            username: 'carol',
            body: 'Reply to the reply',
            parentId: 'p2',
            likes: 0),
      ];
      await _pump(
        tester,
        CommunityScreen(fetchPosts: () async => posts),
        _FakeStore(signedIn: true),
      );
      expect(find.text('Top post'), findsOneWidget);
      expect(find.text('Reply to top'), findsOneWidget);
      // On the old tree this finds nothing: only direct children of
      // a top-level post were rendered, so p3 vanished silently.
      expect(find.text('Reply to the reply'), findsOneWidget);
      // Every card has a Reply action on the new tree (top + reply +
      // nested reply); the old tree showed it only on top-level posts.
      expect(find.text('Reply'), findsNWidgets(3));
    });
  });

  group('Notifications tap routing (v1.5.2 D2)', () {
    test('server manga_key/chapter_key survive parsing', () {
      final n = NotificationItem.fromJson({
        'id': '9',
        'type': 'new_chapter',
        'message': 'A new chapter is out',
        'manga_key': 'katana--one-piece',
        'chapter_key': 'katana--one-piece--ch-42',
        'is_read': false,
        'created_at': '2026-11-11T10:00:00.000Z',
      });
      expect(n.mangaKey, 'katana--one-piece');
      expect(n.chapterKey, 'katana--one-piece--ch-42');
    });

    test('detailMangaForNotification: new_chapter + key -> Manga, else null',
        () {
      final withKey = NotificationItem(
        id: '9',
        type: 'new_chapter',
        title: 'New chapter',
        body: 'A new chapter is out',
        mangaKey: 'katana--one-piece',
        chapterKey: 'katana--one-piece--ch-42',
      );
      final manga = detailMangaForNotification(withKey);
      expect(manga, isNotNull);
      expect(manga!.id, 'katana--one-piece');
      // A notification with no title key cannot route anywhere.
      expect(
        detailMangaForNotification(NotificationItem(
          id: '10',
          type: 'new_chapter',
          title: 'New chapter',
          body: 'A new chapter is out',
        )),
        isNull,
      );
      // A message notification has no title key either (the server
      // row carries no actor/title id — see report).
      expect(
        detailMangaForNotification(NotificationItem(
          id: '11',
          type: 'message',
          title: 'New message',
          body: 'alice sent you a message',
          mangaKey: '',
        )),
        isNull,
      );
    });

    testWidgets('tapping a new-chapter row opens its detail screen',
        (tester) async {
      final items = [
        NotificationItem(
          id: '9',
          type: 'new_chapter',
          title: 'New chapter',
          body: 'A new chapter is out',
          mangaKey: 'katana--one-piece',
          chapterKey: 'katana--one-piece--ch-42',
        ),
      ];
      await _pump(
        tester,
        NotificationsScreen(fetchNotifications: () async => items),
        _FakeStore(signedIn: true),
      );
      expect(find.text('New chapter'), findsOneWidget);
      await tester.tap(find.text('New chapter'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      // On the old tree the tap only marked the row read: no
      // DetailScreen was ever pushed.
      expect(find.byType(DetailScreen), findsOneWidget);
      // Drain the detail load-failure path's 3s download-index init
      // timeout (v1.7.7): in fake-async the init future never
      // completes, so the timeout timer is still pending at teardown.
      await tester.pump(const Duration(seconds: 4));
    });
  });

  group('Messages populated list (v1.5.2 D3)', () {
    List<Conversation> cannedConvs() => [
          Conversation(
            userId: '7',
            username: 'alice',
            avatarUrl: '',
            lastBody: 'Did you finish chapter 42?',
            lastAt: '2026-11-11T10:00:00.000Z',
            lastFromMe: false,
            unread: 2,
          ),
          Conversation(
            userId: '8',
            username: 'bob',
            avatarUrl: '',
            lastBody: 'Thanks for the rec!',
            lastAt: '2026-11-10T09:00:00.000Z',
            lastFromMe: true,
            unread: 0,
          ),
        ];

    testWidgets('conversation list renders usernames + last messages',
        (tester) async {
      await _pump(
        tester,
        MessagesScreen(fetchConversations: () async => cannedConvs()),
        _FakeStore(signedIn: true),
      );
      expect(find.text('alice'), findsOneWidget);
      expect(find.text('Did you finish chapter 42?'), findsOneWidget);
      expect(find.text('bob'), findsOneWidget);
      expect(find.text('You: Thanks for the rec!'), findsOneWidget);
      expect(find.text('2'), findsOneWidget);
    });

    testWidgets('Social hub forwards the conversations seam to Messages',
        (tester) async {
      await _pump(
        tester,
        SocialScreen(
          showAppBar: true,
          fetchPosts: () async => const [],
          fetchLeaders: () async => const [],
          fetchConversations: () async => cannedConvs(),
        ),
        _FakeStore(signedIn: true),
      );
      await tester.tap(find.text('Messages'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('alice'), findsOneWidget);
      expect(find.text('Did you finish chapter 42?'), findsOneWidget);
      // Flush the Entrance stagger timers (up to 280ms) so the test
      // ends with no pending timer.
      await tester.pump(const Duration(milliseconds: 500));
    });
  });

  group('Profile bio + extra stats (v1.5.2 D4)', () {
    testWidgets('bio, comments, reviews and library show when returned',
        (tester) async {
      final service = _FakeProfileService(
        const PublicProfile(
          id: '1',
          username: 'alice',
          avatarUrl: '',
          bio: 'Manga reader since 2020',
          followers: 12,
          following: 3,
          comments: 5,
          reviews: 2,
          library: 9,
          score: 84,
          rank: 4,
        ),
      );
      await _pump(
        tester,
        UserProfileScreen(username: 'alice', profileService: service),
        _FakeStore(signedIn: true, username: 'rifat'),
      );
      // On the old tree the bio was dropped entirely and only
      // Followers / Following / Score / Rank rendered.
      expect(find.text('Manga reader since 2020'), findsOneWidget);
      expect(find.text('Comments'), findsOneWidget);
      expect(find.text('Reviews'), findsOneWidget);
      expect(find.text('Library'), findsOneWidget);
      expect(find.text('5'), findsOneWidget);
      expect(find.text('2'), findsWidgets);
      expect(find.text('9'), findsOneWidget);
    });
  });

  group('Settings update check + Website tile (v1.5.2 D5/D6)', () {
    testWidgets('Settings has a manual Check for updates tile',
        (tester) async {
      final store = AppStore();
      await store.init();
      await _pumpTall(tester, const SettingsScreen(), store);
      expect(find.text('Check for updates'), findsOneWidget);
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(seconds: 2));
      });
      store.dispose();
    });

    testWidgets('Settings Website tile opens the website', (tester) async {
      final launched = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/url_launcher'),
        (call) async {
          // launchUrl() in this platform-interface version funnels
          // through the legacy 'launch' method on the channel.
          if (call.method == 'launch' || call.method == 'launchUrl') {
            launched.add('${call.arguments['url']}');
            return true;
          }
          return null;
        },
      );
      addTearDown(() => TestDefaultBinaryMessengerBinding
          .instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('plugins.flutter.io/url_launcher'), null));
      final store = AppStore();
      await store.init();
      await _pumpTall(tester, const SettingsScreen(), store);
      expect(find.text('Website'), findsOneWidget);
      await tester.tap(find.text('Website'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      // On the old tree the tile had no onTap at all, so nothing
      // was ever launched.
      expect(launched, contains('https://xcomix.top'));
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(seconds: 2));
      });
      store.dispose();
    });
  });

  group('You version fallback (v1.5.2 D7)', () {
    testWidgets('no stale hardcoded version when the real one is unknown',
        (tester) async {
      await _pump(
        tester,
        const YouScreen(),
        _FakeStore(signedIn: true, username: 'rifat', countsReady: true),
      );
      // PackageInfo has no platform implementation in tests, so the
      // real version is unavailable: the old tree showed the stale
      // hardcoded 'Version 1.4.0' fallback.
      expect(find.text('Version 1.4.0'), findsNothing);
      // The About section is below the fold: scroll it into view
      // (the ListView only builds visible children).
      await tester.scrollUntilVisible(
          find.text('Version unknown'), 400);
      await tester.pump();
      expect(find.text('Version unknown'), findsOneWidget);
    });
  });

  group('SocialApi timeout (v1.5.2 D8)', () {
    test('a stalled call surfaces a clean timeout, never raw Dart text',
        () async {
      final client = MockClient((request) async {
        throw TimeoutException('after 0:00:40.000000');
      });
      final api = SocialApi(
          tokenProvider: () async => 'tok', client: client);
      await expectLater(
        api.fetchCommunityPosts(),
        throwsA(isA<ApiException>()
            .having((e) => e.message, 'message',
                'Request timed out, please try again')
            .having((e) => e.code, 'code', 'TIMEOUT')),
      );
    });
  });
}
