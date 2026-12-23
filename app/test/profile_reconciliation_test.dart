// Reconciliation tests (v1.4.6 QA gate).
//
// Proves the three agents' work agrees on ONE PublicProfile:
//   1. Agent A's `PublicProfile.fromJson` (lib/models.dart, parsed from
//      the exact payload server/routes/users.js returns — including a
//      null rank) flows through Agent B's UserProfileScreen and renders
//      the right stats, with a null rank omitted, never a placeholder 0.
//   2. The message username-fallback: a thread opened with only a
//      username sends `username:` (never a non-numeric `recipient_id:`,
//      which the server 400s before ever looking at the username), and
//      a numeric id still sends `recipient_id:`.
//   3. SocialApi.sendMessage with a username posts exactly what
//      POST /api/messages accepts (username field, no recipient_id).
//
// No live network: MockClient + fake service/store.
//
// Run with: flutter test test/profile_reconciliation_test.dart
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/api.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/messages.dart';
import 'package:xcomix/screens/user_profile.dart';
import 'package:xcomix/social_api.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

/// The payload GET /api/users/:username returns (server/routes/users.js),
/// including rank: null — the server sends null when the user is outside
/// the leaderboard aggregate.
Map<String, dynamic> _serverPayload() => {
      'id': '7',
      'username': 'alice',
      'avatar_url': '',
      'banner_url': '',
      'bio': '',
      'created_at': '2026-01-02T03:04:05.000Z',
      'followers': 42,
      'following': 7,
      'comments': 5,
      'reviews': 2,
      'library': 9,
      'score': 128,
      'rank': null,
      'is_following': false,
    };

class _FakeStore extends AppStore {
  _FakeStore() {
    api = XcomixApi(tokenProvider: () async => null);
  }

  @override
  bool get loggedIn => true;

  @override
  Map<String, dynamic>? get user => {'username': 'rifat'};

  @override
  void noteLoadFailed() {}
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

void main() {
  setUpAll(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets(
      "Agent A's parsed profile renders in Agent B's screen, null rank omitted",
      (tester) async {
    // The object the screen receives is Agent A's model, parsed from
    // the server's own payload shape — not a hand-built B-shaped one.
    final profile = PublicProfile.fromJson(_serverPayload());
    expect(profile.id, '7');
    expect(profile.rank, isNull);

    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: _FakeStore(),
        child: Material(
          child: MaterialApp(
            theme: XcomixTheme.themeFor(false),
            home: UserProfileScreen(
              username: 'alice',
              profileService: _FakeProfileService(profile),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('alice'), findsWidgets);
    expect(find.text('42'), findsOneWidget); // followers
    expect(find.text('128'), findsOneWidget); // score
    expect(find.text('Rank'), findsNothing); // null rank omitted, not 0
    expect(find.text('#0'), findsNothing);
    expect(find.text('Follow'), findsOneWidget);
  });

  group('messageRecipient (username fallback)', () {
    test('numeric id sends recipient_id', () {
      final r = messageRecipient(userId: '7', username: 'alice');
      expect(r.recipientId, '7');
      expect(r.username, isNull);
    });

    test('username-only thread sends username, never recipient_id', () {
      final r = messageRecipient(userId: 'alice', username: 'alice');
      expect(r.recipientId, isNull);
      expect(r.username, 'alice');
    });

    test('non-positive or garbage ids fall back to username', () {
      expect(messageRecipient(userId: '0', username: 'alice').username,
          'alice');
      expect(messageRecipient(userId: '-3', username: 'alice').username,
          'alice');
      expect(messageRecipient(userId: '', username: 'alice').username,
          'alice');
    });
  });

  test('SocialApi.sendMessage by username posts username, no recipient_id',
      () async {
    Map<String, dynamic>? posted;
    final client = MockClient((request) async {
      posted = jsonDecode(request.body) as Map<String, dynamic>;
      return http.Response(
          jsonEncode({
            'data': {
              'id': '99',
              'sender_id': '1',
              'recipient_id': '7',
              'body': 'hi',
              'is_read': false,
              'created_at': '2026-11-09T00:00:00.000Z'
            }
          }),
          201,
          headers: {'content-type': 'application/json'});
    });
    final api = SocialApi(tokenProvider: () async => 'tok', client: client);
    await api.sendMessage(username: 'alice', body: 'hi');
    expect(posted, isNotNull);
    expect(posted!['username'], 'alice');
    expect(posted!.containsKey('recipient_id'), isFalse);
    expect(posted!['body'], 'hi');
  });
}
