// UserProfileScreen tests (v1.4.6, Agent B).
//
// Pins the public-profile contract:
//   - profile loads and shows username + stats (score/rank only when
//     the backend returns them — never invented, never a placeholder 0);
//   - Follow calls follow and flips to Unfollow with the count +1
//     (and Unfollow flips back with the count -1);
//   - Message opens the existing thread screen;
//   - own-profile mode hides Follow/Message and shows Settings;
//   - error state shows retry (and retry recovers);
//   - "user not found" (404) shows its own state;
//   - guests tapping Follow get the sign-in sheet, not a follow call.
//
// No network is used: a fake UserProfileService answers, and the store
// is faked (signed-out / signed-in). The Message test only asserts the
// thread screen opens; the thread's own network load is not awaited.
//
// Run with: flutter test test/user_profile_test.dart
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/api.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/messages.dart';
import 'package:xcomix/screens/settings.dart';
import 'package:xcomix/screens/user_profile.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

// Fake store: never touches SharedPreferences / secure storage. The
// `api` field is initialised so MessageThreadScreen (pushed by the
// Message button) can read `store.api.tokenProvider` in initState;
// its client never gets used because the thread load is not awaited.
class _FakeStore extends AppStore {
  final bool _signedIn;
  final String _username;

  _FakeStore({bool signedIn = false, String username = 'rifat'})
      : _signedIn = signedIn,
        _username = username {
    api = XcomixApi(tokenProvider: () async => null);
  }

  @override
  bool get loggedIn => _signedIn;

  @override
  Map<String, dynamic>? get user =>
      _signedIn ? {'username': _username} : null;

  // The real one schedules a 5s connectivity re-check timer, which
  // outlives a widget test and trips the test binding's pending-timer
  // assertion. The screen only needs the call to exist.
  @override
  void noteLoadFailed() {}
}

class _FakeProfileService implements UserProfileService {
  PublicProfile profile;
  Object? fetchError;
  int fetchCalls = 0;
  int followCalls = 0;
  int unfollowCalls = 0;
  final List<String> followed = [];
  final List<String> unfollowed = [];
  late int followers;

  _FakeProfileService(this.profile) {
    followers = profile.followers ?? 0;
  }

  @override
  Future<PublicProfile> fetchPublicProfile(String username) async {
    fetchCalls++;
    if (fetchError != null) throw fetchError!;
    return profile;
  }

  @override
  Future<({bool following, int followers})> followUser(
      String username) async {
    followCalls++;
    followed.add(username);
    followers++;
    return (following: true, followers: followers);
  }

  @override
  Future<({bool following, int followers})> unfollowUser(
      String username) async {
    unfollowCalls++;
    unfollowed.add(username);
    followers--;
    return (following: false, followers: followers);
  }
}

Future<void> _pumpProfile(
  WidgetTester tester, {
  required AppStore store,
  required UserProfileService service,
  String username = 'alice',
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ChangeNotifierProvider<AppStore>.value(
      value: store,
      child: Material(
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: UserProfileScreen(
            username: username,
            profileService: service,
          ),
        ),
      ),
    ),
  );
  // Bounded pumps (never pumpAndSettle: the loading shimmer animates).
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
  await tester.pump(const Duration(milliseconds: 100));
}

void main() {
  setUpAll(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('profile loads: username, avatar initial, stats',
      (tester) async {
    final service = _FakeProfileService(
      const PublicProfile(
        username: 'alice',
        id: 'u-alice',
        followers: 42,
        following: 7,
        // No score/rank: the backend did not return them.
      ),
    );
    await _pumpProfile(tester,
        store: _FakeStore(signedIn: true), service: service);

    expect(find.text('alice'), findsWidgets); // app bar + header
    expect(find.text('A'), findsOneWidget); // avatar initial
    expect(find.text('Followers'), findsOneWidget);
    expect(find.text('42'), findsOneWidget);
    expect(find.text('Following'), findsOneWidget);
    expect(find.text('7'), findsOneWidget);
    // Absent stats are omitted, never a placeholder 0.
    expect(find.text('Score'), findsNothing);
    expect(find.text('Rank'), findsNothing);
    expect(find.text('Follow'), findsOneWidget);
    expect(find.text('Message'), findsOneWidget);
  });

  testWidgets('score and rank show when the backend returns them',
      (tester) async {
    final service = _FakeProfileService(
      const PublicProfile(
        username: 'alice',
        id: 'u-alice',
        followers: 42,
        following: 7,
        score: 128,
        rank: 3,
      ),
    );
    await _pumpProfile(tester,
        store: _FakeStore(signedIn: true), service: service);

    expect(find.text('Score'), findsOneWidget);
    expect(find.text('128'), findsOneWidget);
    expect(find.text('Rank'), findsOneWidget);
    expect(find.text('#3'), findsOneWidget);
  });

  testWidgets('Follow calls follow, flips to Unfollow, count +1',
      (tester) async {
    final service = _FakeProfileService(
      const PublicProfile(
        username: 'alice',
        id: 'u-alice',
        followers: 42,
        following: 7,
      ),
    );
    await _pumpProfile(tester,
        store: _FakeStore(signedIn: true), service: service);

    await tester.tap(find.text('Follow'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(service.followCalls, 1);
    expect(service.followed, ['alice']);
    expect(find.text('Unfollow'), findsOneWidget);
    expect(find.text('Follow'), findsNothing);
    expect(find.text('43'), findsOneWidget);

    // And back: Unfollow calls unfollow, flips to Follow, count -1.
    await tester.tap(find.text('Unfollow'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(service.unfollowCalls, 1);
    expect(service.unfollowed, ['alice']);
    expect(find.text('Follow'), findsOneWidget);
    expect(find.text('42'), findsOneWidget);
  });

  testWidgets('Message button opens the thread screen', (tester) async {
    final service = _FakeProfileService(
      const PublicProfile(
        username: 'alice',
        id: 'u-alice',
        followers: 42,
        following: 7,
      ),
    );
    await _pumpProfile(tester,
        store: _FakeStore(signedIn: true), service: service);

    await tester.tap(find.text('Message'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byType(MessageThreadScreen), findsOneWidget);
    expect(find.text('alice'), findsWidgets);
  });

  testWidgets('own profile: no Follow/Message, Settings entry instead',
      (tester) async {
    final service = _FakeProfileService(
      const PublicProfile(
        username: 'rifat',
        id: 'u-rifat',
        followers: 10,
        following: 4,
      ),
    );
    await _pumpProfile(tester,
        store: _FakeStore(signedIn: true, username: 'rifat'),
        service: service,
        username: 'rifat');

    expect(find.text('rifat'), findsWidgets);
    expect(find.text('Followers'), findsOneWidget);
    expect(find.text('Follow'), findsNothing);
    expect(find.text('Message'), findsNothing);
    expect(find.text('Settings'), findsOneWidget);

    await tester.tap(find.text('Settings'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(SettingsScreen), findsOneWidget);
  });

  testWidgets('error state shows retry, and retry recovers',
      (tester) async {
    final service = _FakeProfileService(
      const PublicProfile(
        username: 'alice',
        id: 'u-alice',
        followers: 42,
        following: 7,
      ),
    );
    service.fetchError = ApiException('Network error: offline');
    await _pumpProfile(tester,
        store: _FakeStore(signedIn: true), service: service);

    expect(find.text("This profile isn't available right now"),
        findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    expect(find.text('Follow'), findsNothing);

    service.fetchError = null;
    await tester.tap(find.text('Retry'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('42'), findsOneWidget);
    expect(find.text('Follow'), findsOneWidget);
  });

  testWidgets('user not found (404) shows its own state', (tester) async {
    final service = _FakeProfileService(
      const PublicProfile(username: 'ghost'),
    );
    service.fetchError = ApiException('User not found', status: 404);
    await _pumpProfile(tester,
        store: _FakeStore(signedIn: true), service: service,
        username: 'ghost');

    expect(find.text('User not found'), findsOneWidget);
    expect(find.textContaining('No member with the username'),
        findsOneWidget);
    expect(find.text('Follow'), findsNothing);
  });

  testWidgets('guest: Follow prompts sign-in, never calls follow',
      (tester) async {
    final service = _FakeProfileService(
      const PublicProfile(
        username: 'alice',
        id: 'u-alice',
        followers: 42,
        following: 7,
      ),
    );
    await _pumpProfile(tester,
        store: _FakeStore(), service: service);

    // Public stats are still visible to guests.
    expect(find.text('42'), findsOneWidget);
    expect(find.text('Follow'), findsOneWidget);

    await tester.tap(find.text('Follow'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(service.followCalls, 0);
    expect(find.text('Email or username'), findsOneWidget);
  });
}
