// Public profiles + follows (v1.4.6) — client contract tests.
//
// Covers, with a MockClient and no live network:
//   - PublicProfile JSON parses (full + minimal payloads), and a
//     payload carrying private fields (email, role, password_hash,
//     library contents) exposes none of them — the model has no such
//     fields, so they are dropped at parse time.
//   - follow is idempotent: following twice returns following=true
//     with the follower count unchanged (server behaviour, asserted
//     here at the response-contract level; the server self-test
//     asserts the same against the real route + mock DB).
//   - unfollow is idempotent: unfollowing twice returns
//     following=false with the count unchanged.
//   - self-follow is rejected: the 400 from the server surfaces as
//     an ApiException with status 400.
//   - the three methods hit the exact paths/methods Agent B's profile
//     screen relies on, with the Bearer token attached when logged in.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:xcomix/api.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/social_api.dart';

/// A profile payload as the server sends it — including private keys
/// a buggy backend might leak, to prove the model drops them.
Map<String, dynamic> _profileJson({bool isFollowing = false}) => {
      'id': '7',
      'username': 'testuser',
      'avatar_url': 'https://example.com/a.png',
      'banner_url': 'https://example.com/b.png',
      'bio': 'Manga reader',
      'created_at': '2026-01-02T03:04:05.000Z',
      'followers': 12,
      'following': 3,
      'comments': 5,
      'reviews': 2,
      'library': 9,
      'score': 84,
      'rank': 4,
      'is_following': isFollowing,
      // Private fields that must never surface through the model:
      'email': 'test@example.com',
      'role': 'admin',
      'password_hash': r'$2b$10$neverleak',
      'library_contents': ['katana:one-piece'],
      'history': ['buddy--demo'],
    };

void main() {
  group('PublicProfile.fromJson', () {
    test('parses a full payload', () {
      final p = PublicProfile.fromJson(_profileJson(isFollowing: true));
      expect(p.id, '7');
      expect(p.username, 'testuser');
      expect(p.avatarUrl, 'https://example.com/a.png');
      expect(p.bannerUrl, 'https://example.com/b.png');
      expect(p.bio, 'Manga reader');
      expect(p.createdAt, '2026-01-02T03:04:05.000Z');
      expect(p.followers, 12);
      expect(p.following, 3);
      expect(p.comments, 5);
      expect(p.reviews, 2);
      expect(p.library, 9);
      expect(p.score, 84);
      expect(p.rank, 4);
      expect(p.isFollowing, isTrue);
    });

    test('drops private fields: no email/role/password/library on the model',
        () {
      // The model has no email, role, passwordHash, libraryContents or
      // history field at all — so a payload carrying them can only
      // surface the public fields below. If a private getter is ever
      // added to PublicProfile, this test's field list must grow with it.
      final p = PublicProfile.fromJson(_profileJson());
      final publicValues = [
        p.id,
        p.username,
        p.avatarUrl,
        p.bannerUrl,
        p.bio,
        p.createdAt,
        '${p.followers}',
        '${p.following}',
        '${p.comments}',
        '${p.reviews}',
        '${p.library}',
        '${p.score}',
        '${p.rank}',
        '${p.isFollowing}',
      ];
      for (final v in publicValues) {
        expect(v.contains('test@example.com'), isFalse);
        expect(v.contains('neverleak'), isFalse);
        expect(v.contains('katana:one-piece'), isFalse);
        expect(v.contains('buddy--demo'), isFalse);
      }
      expect(p.isFollowing, isFalse);
    });

    test('minimal payload defaults to empty/null/false', () {
      // Reconciled v1.4.6: stats are nullable — a stat the backend
      // does not return stays null so the profile screen omits it
      // instead of showing a placeholder 0 (rank is genuinely null
      // from the server when the user is outside the aggregate).
      final p = PublicProfile.fromJson({'username': 'ghost'});
      expect(p.id, '');
      expect(p.username, 'ghost');
      expect(p.avatarUrl, '');
      expect(p.bannerUrl, '');
      expect(p.bio, '');
      expect(p.createdAt, '');
      expect(p.followers, isNull);
      expect(p.following, isNull);
      expect(p.comments, isNull);
      expect(p.reviews, isNull);
      expect(p.library, isNull);
      expect(p.score, isNull);
      expect(p.rank, isNull);
      expect(p.isFollowing, isFalse);
    });
  });

  group('SocialApi profile + follow (MockClient)', () {
    late List<String> seen;
    late bool following;
    late int followers;

    SocialApi apiWith({String? token}) {
      following = false;
      followers = 0;
      seen = [];
      final client = MockClient((request) async {
        seen.add('${request.method} ${request.url.path}');
        if (request.url.path == '/api/users/testuser') {
          return http.Response(
              jsonEncode({'data': _profileJson(isFollowing: following)}), 200,
              headers: {'content-type': 'application/json'});
        }
        if (request.url.path == '/api/users/testuser/follow') {
          if (request.method == 'POST') {
            // Idempotent: a second follow keeps the count at 1.
            if (!following) {
              following = true;
              followers = 1;
            }
            return http.Response(
                jsonEncode(
                    {'ok': true, 'following': true, 'followers': followers}),
                200,
                headers: {'content-type': 'application/json'});
          }
          if (request.method == 'DELETE') {
            // Idempotent: a second unfollow keeps the count at 0.
            if (following) {
              following = false;
              followers = 0;
            }
            return http.Response(
                jsonEncode(
                    {'ok': true, 'following': false, 'followers': followers}),
                200,
                headers: {'content-type': 'application/json'});
          }
        }
        if (request.url.path == '/api/users/me/follow') {
          return http.Response(
              jsonEncode({'error': 'You cannot follow yourself'}), 400,
              headers: {'content-type': 'application/json'});
        }
        return http.Response(jsonEncode({'error': 'User not found'}), 404,
            headers: {'content-type': 'application/json'});
      });
      return SocialApi(
          tokenProvider: () async => token, client: client);
    }

    test('fetchPublicProfile GETs /api/users/:username and parses it',
        () async {
      final api = apiWith(token: 'tok123');
      final p = await api.fetchPublicProfile('testuser');
      expect(seen, ['GET /api/users/testuser']);
      expect(p.username, 'testuser');
      expect(p.score, 84);
      expect(p.rank, 4);
      expect(p.followers, 12);
      expect(p.isFollowing, isFalse);
    });

    test('fetchPublicProfile reflects is_following after a follow',
        () async {
      final api = apiWith(token: 'tok123');
      await api.followUser('testuser');
      final p = await api.fetchPublicProfile('testuser');
      expect(p.isFollowing, isTrue);
    });

    test('follow is idempotent: twice still following=true, followers=1',
        () async {
      final api = apiWith(token: 'tok123');
      final first = await api.followUser('testuser');
      expect((first.following, first.followers), (true, 1));
      final second = await api.followUser('testuser');
      expect((second.following, second.followers), (true, 1));
      expect(seen,
          ['POST /api/users/testuser/follow', 'POST /api/users/testuser/follow']);
    });

    test('unfollow is idempotent: twice still following=false, followers=0',
        () async {
      final api = apiWith(token: 'tok123');
      await api.followUser('testuser');
      final first = await api.unfollowUser('testuser');
      expect((first.following, first.followers), (false, 0));
      final second = await api.unfollowUser('testuser');
      expect((second.following, second.followers), (false, 0));
      expect(
          seen,
          [
            'POST /api/users/testuser/follow',
            'DELETE /api/users/testuser/follow',
            'DELETE /api/users/testuser/follow'
          ]);
    });

    test('self-follow rejected: 400 surfaces as ApiException', () async {
      final api = apiWith(token: 'tok123');
      await expectLater(
        api.followUser('me'),
        throwsA(isA<ApiException>()
            .having((e) => e.status, 'status', 400)
            .having((e) => e.message, 'message', contains('yourself'))),
      );
    });

    test('unknown user profile throws ApiException 404', () async {
      final api = apiWith(token: 'tok123');
      await expectLater(
        api.fetchPublicProfile('nosuchuser'),
        throwsA(isA<ApiException>().having((e) => e.status, 'status', 404)),
      );
    });

    test('Bearer token is attached when logged in', () async {
      String? authSeen;
      final client = MockClient((request) async {
        authSeen = request.headers['Authorization'];
        return http.Response(
            jsonEncode({'data': _profileJson()}), 200,
            headers: {'content-type': 'application/json'});
      });
      final api = SocialApi(
          tokenProvider: () async => 'tok123', client: client);
      await api.fetchPublicProfile('testuser');
      expect(authSeen, 'Bearer tok123');

      final anonClient = MockClient((request) async {
        authSeen = request.headers['Authorization'];
        return http.Response(
            jsonEncode({'data': _profileJson()}), 200,
            headers: {'content-type': 'application/json'});
      });
      final anon = SocialApi(
          tokenProvider: () async => null, client: anonClient);
      await anon.fetchPublicProfile('testuser');
      expect(authSeen, isNull);
    });
  });
}
