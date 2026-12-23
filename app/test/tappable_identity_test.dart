// Agent C (v1.4.6): tappable user identities.
//
// Tapping an avatar or username must open that user's public profile
// (UserProfileScreen), and tapping your OWN identity must open your
// own profile (the You tab's YouScreen) — never a stranger profile
// with Follow/Message buttons for yourself.
//
// Covered here:
// - community post avatar -> UserProfileScreen(username: 'alice')
// - community reply avatar -> UserProfileScreen(username: 'bob')
//   (replies render through the same _postCard, isReply: true)
// - community own avatar -> own profile, not UserProfileScreen
// - leaderboard row tap -> UserProfileScreen(username: 'top-reader')
// - leaderboard own row tap -> own profile, not UserProfileScreen
// - message-thread header tap -> UserProfileScreen(username: 'chat-pal')
//
// No live network: community/leaderboard load from their fetch seams,
// the store is faked (same pattern as you_screen_test), and the
// thread's in-flight fetch is settled with bounded pumps afterwards.
//
// Run with: flutter test test/tappable_identity_test.dart
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/community.dart';
import 'package:xcomix/screens/leaderboard.dart';
import 'package:xcomix/screens/messages.dart';
import 'package:xcomix/screens/user_profile.dart';
import 'package:xcomix/screens/you.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

// AppStore that never touches SharedPreferences / secure storage /
// the network: the screens under test only need loggedIn, user, and
// (for the own-profile page) the local bookmark / history lists.
class _FakeStore extends AppStore {
  final bool _signedIn;
  final String _username;

  _FakeStore({bool signedIn = false, String username = ''})
      : _signedIn = signedIn,
        _username = username;

  @override
  bool get loggedIn => _signedIn;

  @override
  Map<String, dynamic>? get user =>
      _signedIn ? {'username': _username, 'email': '$_username@example.com'} : null;

  @override
  List<Manga> guestBookmarkMangas() => <Manga>[];

  @override
  List<({Manga manga, String chapterId})> continueReading() => [];
}

List<CommunityPost> _cannedPosts({bool includeOwn = false}) => [
      CommunityPost(
          id: 'p1', username: 'alice', body: 'Hello, community.'),
      CommunityPost(
          id: 'p2',
          username: 'bob',
          body: 'Replying to alice.',
          parentId: 'p1'),
      if (includeOwn)
        CommunityPost(id: 'p3', username: 'me-user', body: 'My own post.'),
    ];

List<LeaderboardUser> _cannedLeaders({bool includeOwn = false}) => [
      LeaderboardUser(
          rank: 1,
          id: 'u1',
          username: 'top-reader',
          avatarUrl: '',
          comments: 40,
          reviews: 12,
          followers: 300,
          score: 120),
      if (includeOwn)
        LeaderboardUser(
            rank: 2,
            id: 'u2',
            username: 'me-user',
            avatarUrl: '',
            comments: 30,
            reviews: 8,
            followers: 150,
            score: 95),
    ];

Widget _shell(AppStore store, Widget child) {
  return ChangeNotifierProvider<AppStore>.value(
    value: store,
    child: MaterialApp(
      theme: XcomixTheme.themeFor(false),
      home: Scaffold(body: child),
    ),
  );
}

Future<void> _pump(WidgetTester tester, AppStore store, Widget child) async {
  await tester.pumpWidget(_shell(store, child));
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump(const Duration(milliseconds: 300));
}

/// The username of the pushed profile screen, or null when no profile
/// screen is on the stack.
String? _pushedProfileUsername(WidgetTester tester) {
  final found = find.byType(UserProfileScreen).evaluate();
  if (found.isEmpty) return null;
  return tester.widget<UserProfileScreen>(find.byType(UserProfileScreen)).username;
}

/// Screens start backend requests with a 40s timeout on mount; those
/// timers only fire in fake time, so settle pumps well past 40s after
/// unmounting. The store is disposed before the final pumps so its 30s
/// view-events flush timer cannot spawn a fresh request timer (same
/// pattern as community_leaderboard_split_test).
Future<void> _settle(WidgetTester tester, AppStore store) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 60));
  await tester.runAsync(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  await tester.pump(const Duration(seconds: 60));
  store.dispose();
  await tester.pump(const Duration(seconds: 60));
  await tester.runAsync(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  await tester.pump(const Duration(seconds: 60));
}

void main() {
  setUpAll(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('tapping a community post avatar opens that user profile',
      (tester) async {
    final store = _FakeStore();
    await _pump(
        tester,
        store,
        CommunityScreen(
            showAppBar: false,
            fetchPosts: () async => _cannedPosts()));

    expect(find.text('alice'), findsOneWidget);
    await tester.tap(find.byType(CircleAvatar).first);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(UserProfileScreen), findsOneWidget);
    expect(_pushedProfileUsername(tester), 'alice');

    await _settle(tester, store);
  }, timeout: const Timeout(Duration(minutes: 4)));

  testWidgets('tapping a community reply avatar opens that user profile',
      (tester) async {
    final store = _FakeStore();
    await _pump(
        tester,
        store,
        CommunityScreen(
            showAppBar: false,
            fetchPosts: () async => _cannedPosts()));

    // The reply renders indented under the top-level post; its avatar
    // is the second CircleAvatar on the wall.
    expect(find.text('bob'), findsOneWidget);
    await tester.tap(find.byType(CircleAvatar).at(1));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(UserProfileScreen), findsOneWidget);
    expect(_pushedProfileUsername(tester), 'bob');

    await _settle(tester, store);
  }, timeout: const Timeout(Duration(minutes: 4)));

  testWidgets('tapping your own community avatar opens your own profile',
      (tester) async {
    final store = _FakeStore(signedIn: true, username: 'me-user');
    await _pump(
        tester,
        store,
        CommunityScreen(
            showAppBar: false,
            fetchPosts: () async => _cannedPosts(includeOwn: true)));

    expect(find.text('me-user'), findsOneWidget);
    await tester.tap(find.text('me-user'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(UserProfileScreen), findsNothing,
        reason: 'own avatar must not open a stranger profile');
    expect(find.byType(YouScreen), findsOneWidget);
    expect(find.text('Your profile'), findsOneWidget);

    await _settle(tester, store);
  }, timeout: const Timeout(Duration(minutes: 4)));

  testWidgets('tapping a leaderboard row opens that user profile',
      (tester) async {
    final store = _FakeStore();
    await _pump(
        tester,
        store,
        LeaderboardScreen(fetchLeaders: () async => _cannedLeaders()));

    expect(find.text('top-reader'), findsOneWidget);
    await tester.tap(find.text('top-reader'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(UserProfileScreen), findsOneWidget);
    expect(_pushedProfileUsername(tester), 'top-reader');

    await _settle(tester, store);
  }, timeout: const Timeout(Duration(minutes: 4)));

  testWidgets('tapping your own leaderboard row opens your own profile',
      (tester) async {
    final store = _FakeStore(signedIn: true, username: 'me-user');
    await _pump(
        tester,
        store,
        LeaderboardScreen(
            fetchLeaders: () async => _cannedLeaders(includeOwn: true)));

    expect(find.text('me-user'), findsOneWidget);
    await tester.tap(find.text('me-user'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(UserProfileScreen), findsNothing,
        reason: 'own row must not open a stranger profile');
    expect(find.byType(YouScreen), findsOneWidget);
    expect(find.text('Your profile'), findsOneWidget);

    await _settle(tester, store);
  }, timeout: const Timeout(Duration(minutes: 4)));

  testWidgets('tapping the message thread header opens that user profile',
      (tester) async {
    final store = _FakeStore();
    await _pump(
        tester,
        store,
        const MessageThreadScreen(userId: 'u9', username: 'chat-pal'));

    expect(find.text('chat-pal'), findsOneWidget);
    await tester.tap(find.text('chat-pal'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(UserProfileScreen), findsOneWidget);
    expect(_pushedProfileUsername(tester), 'chat-pal');

    await _settle(tester, store);
  }, timeout: const Timeout(Duration(minutes: 4)));
}
