// Comments redesign regression tests (v1.4.9, fix agent D).
//
// v1.4.8's restyle was rejected by the user a second time, so this is
// a bolder visual redesign, not a polish pass:
//
//   - empty state: a compact ~72px horizontal strip (accent bar +
//     chat mark + two lines) instead of the ~230px tall glass box
//     with a 64px icon that dominated the section for zero content;
//   - header: SOLID crimson icon chip + SOLID crimson count pill
//     (were faint tints), plus an ember average-rating pill when
//     anyone has rated;
//   - rating: 30px stars on their own ember-tinted strip (were
//     26px outlines floating in empty panel space);
//   - composer: roomier 3-line field and a FULL-WIDTH Post button
//     (was a 132px pill in the corner);
//   - comment cards: bigger avatar/name, crimson Reply action
//     (was invisible grey), smaller reply cards.
//
// Behaviour is unchanged — posting, rating toggle, reply, loading
// and Retry work exactly as before — so these tests drive the real
// CommentsWidget against a MockClient-backed SocialApi (the widget's
// optional `socialApi` test seam; production call sites omit it) and
// assert the new look's markers AND the old behaviour.
//
// Two goldens (phone width, 390 logical px) pin the new look in both
// states: empty and with comments. View them with human eyes before
// calling the redesign done — a passing golden only means the pixels
// didn't change.
//
// Run with: flutter test test/v149_comments_redesign_test.dart
// Goldens:  flutter test test/v149_comments_redesign_test.dart --update-goldens
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/comments.dart';
import 'package:xcomix/fx.dart';
import 'package:xcomix/social_api.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

/// Logged-in store without touching secure storage: the widget only
/// reads [AppStore.loggedIn] (composer vs sign-in prompt) and
/// [AppStore.api.tokenProvider] (unused by the mock client).
class _LoggedInStore extends AppStore {
  @override
  bool get loggedIn => true;
}

Map<String, dynamic> _commentJson({
  required String id,
  required String username,
  required String body,
  int? rating,
  int likes = 0,
  String? parentId,
}) =>
    {
      'id': id,
      'username': username,
      'body': body,
      if (rating != null) 'rating': rating,
      'created_at': DateTime.now()
          .subtract(const Duration(hours: 6))
          .toUtc()
          .toIso8601String(),
      'likes': likes,
      if (parentId != null) 'parent_id': parentId,
    };

void main() {
  late List<Map<String, dynamic>> commentsData;
  late List<Map<String, dynamic>> postedBodies;
  late bool failLoad;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    final loader = FontLoader('Roboto');
    for (final file in [
      'test/fonts/Roboto-Regular.ttf',
      'test/fonts/Roboto-Medium.ttf',
      'test/fonts/Roboto-Bold.ttf',
    ]) {
      final bytes = await File(file).readAsBytes();
      loader.addFont(Future.value(ByteData.view(bytes.buffer)));
    }
    await loader.load();
    final iconLoader = FontLoader('MaterialIcons');
    final iconBytes =
        await File('test/fonts/MaterialIcons-Regular.otf').readAsBytes();
    iconLoader.addFont(Future.value(ByteData.view(iconBytes.buffer)));
    await iconLoader.load();
  });

  setUp(() {
    commentsData = [];
    postedBodies = [];
    failLoad = false;
  });

  SocialApi mockSocial() {
    return SocialApi(
      tokenProvider: () async => 'test-token',
      client: MockClient((http.Request req) async {
        if (req.url.path == '/api/comments' && req.method == 'GET') {
          if (failLoad) {
            return http.Response(jsonEncode({'error': 'boom'}), 500,
                headers: {'content-type': 'application/json'});
          }
          return http.Response(jsonEncode({'data': commentsData}), 200,
              headers: {'content-type': 'application/json'});
        }
        if (req.url.path == '/api/comments' && req.method == 'POST') {
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          postedBodies.add(body);
          commentsData.add(_commentJson(
            id: 'c-posted-${postedBodies.length}',
            username: 'me-user',
            body: '${body['body']}',
            rating: body['rating'] as int?,
            parentId: body['parent_id'] as String?,
          ));
          return http.Response(jsonEncode({'data': {'id': 'c-posted'}}), 200,
              headers: {'content-type': 'application/json'});
        }
        return http.Response('not found', 404);
      }),
    );
  }

  Future<void> pumpComments(
    WidgetTester tester, {
    required AppStore store,
    bool goldenSize = false,
  }) async {
    if (goldenSize) {
      tester.view.physicalSize = const Size(390 * 2, 1200 * 2);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
    }
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: Scaffold(
            body: SingleChildScrollView(
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: CommentsWidget(
                  mangaId: 'test-manga',
                  socialApi: mockSocial(),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(seconds: 2));
  }

  testWidgets('empty state is compact, not a big box', (tester) async {
    final store = _LoggedInStore();
    addTearDown(store.dispose);
    await pumpComments(tester, store: store);

    expect(find.text('No comments yet'), findsOneWidget);
    expect(find.text('Be the first to share your thoughts on this title.'),
        findsOneWidget);
    // The v1.4.8 panel was ~230px tall (64px icon + 28px padding).
    // The v1.4.9 strip is one row: 13px padding + 44px icon + 13px.
    final panelSize = tester.getSize(
      find.ancestor(
        of: find.text('No comments yet'),
        matching: find.byType(GlassPanel),
      ).first,
    );
    expect(panelSize.height, lessThan(110));
    // Header still single, count pill still 0.
    expect(find.text('COMMENTS'), findsOneWidget);
    expect(find.text('Comments'), findsOneWidget);
    expect(find.text('0'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('composer: big stars on a strip, full-width Post',
      (tester) async {
    final store = _LoggedInStore();
    addTearDown(store.dispose);
    await pumpComments(tester, store: store, goldenSize: true);

    final stars = find.byType(IconButton);
    expect(stars, findsNWidgets(5));
    // 30px stars (v1.4.8: 26px outlines floating in empty space).
    for (var i = 0; i < 5; i++) {
      final button = tester.widget<IconButton>(stars.at(i));
      final icon = button.icon as Icon;
      expect(icon.size, 30);
    }
    expect(find.text('RATE THIS TITLE (OPTIONAL)'), findsOneWidget);
    expect(find.text('Tap a star to rate'), findsOneWidget);
    expect(find.text('Write a comment…'), findsOneWidget);
    // Post is full-width now (v1.4.8: a 132px pill in the corner).
    // Content is 350 wide at phone width; the composer panel takes
    // 32px of padding, so the button must span ~318px.
    final postSize = tester.getSize(find.byType(NeonButton));
    expect(postSize.width, greaterThan(300));
    expect(tester.takeException(), isNull);
  });

  testWidgets('header: average-rating pill when anyone rated',
      (tester) async {
    commentsData = [
      _commentJson(
          id: 'c1',
          username: 'alice',
          body: 'This chapter was amazing.',
          rating: 5,
          likes: 3),
      _commentJson(
          id: 'c2', username: 'bob', body: 'Waiting for the next one.'),
    ];
    final store = _LoggedInStore();
    addTearDown(store.dispose);
    await pumpComments(tester, store: store);

    expect(find.text('5.0'), findsOneWidget);
    expect(find.text('2'), findsOneWidget); // solid count pill
    expect(find.text('alice'), findsOneWidget);
    expect(find.text('bob'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('rating: tap sets it, tap again clears it', (tester) async {
    final store = _LoggedInStore();
    addTearDown(store.dispose);
    await pumpComments(tester, store: store);

    final stars = find.byType(IconButton);
    expect(stars, findsNWidgets(5));
    await tester.tap(stars.at(3));
    await tester.pump();
    expect(find.textContaining('4 / 5'), findsOneWidget);
    expect(find.textContaining('Really liked it'), findsOneWidget);

    await tester.tap(stars.at(3));
    await tester.pump();
    expect(find.textContaining('4 / 5'), findsNothing);
    expect(find.text('Tap a star to rate'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('posting: sends text + rating, then shows the new comment',
      (tester) async {
    final store = _LoggedInStore();
    addTearDown(store.dispose);
    await pumpComments(tester, store: store);

    await tester.tap(find.byType(IconButton).at(4)); // 5 stars
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'Loved this one.');
    await tester.tap(find.text('Post'));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(seconds: 1));

    expect(postedBodies, hasLength(1));
    expect(postedBodies.single['body'], 'Loved this one.');
    expect(postedBodies.single['rating'], 5);
    expect(postedBodies.single['manga_key'], 'test-manga');
    expect(find.text('Loved this one.'), findsOneWidget);
    expect(find.textContaining('5 / 5'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('reply: Reply targets the parent, Post sends parent_id',
      (tester) async {
    commentsData = [
      _commentJson(id: 'c1', username: 'alice', body: 'Great art.'),
    ];
    final store = _LoggedInStore();
    addTearDown(store.dispose);
    await pumpComments(tester, store: store);

    await tester.tap(find.text('Reply'));
    await tester.pump();
    expect(find.text('Replying to alice'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Agreed!');
    await tester.tap(find.text('Post'));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(seconds: 1));

    expect(postedBodies, hasLength(1));
    expect(postedBodies.single['parent_id'], 'c1');
    expect(find.text('Agreed!'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('signed out: sign-in prompt, no composer', (tester) async {
    final store = AppStore();
    addTearDown(store.dispose);
    await pumpComments(tester, store: store);

    expect(find.text('No comments yet'), findsOneWidget);
    expect(find.text('Join the discussion'), findsOneWidget);
    expect(find.text('Sign in to post a comment.'), findsOneWidget);
    expect(find.text('Sign in'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    expect(find.text('Post'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('unavailable: error state with working Retry', (tester) async {
    failLoad = true;
    final store = _LoggedInStore();
    addTearDown(store.dispose);
    await pumpComments(tester, store: store);

    expect(find.text("Comments aren't available right now"), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);

    failLoad = false;
    await tester.tap(find.text('Retry'));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('No comments yet'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('golden: empty state at phone width', (tester) async {
    final store = _LoggedInStore();
    addTearDown(store.dispose);
    await pumpComments(tester, store: store, goldenSize: true);
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/comments_v149_empty.png'),
    );
  });

  testWidgets('golden: with comments at phone width', (tester) async {
    commentsData = [
      _commentJson(
          id: 'c1',
          username: 'alice',
          body: 'This chapter was amazing. The art in the last few pages '
              'is some of the best in the whole series.',
          rating: 5,
          likes: 3),
      _commentJson(
          id: 'c2', username: 'bob', body: 'Waiting for the next one.'),
      _commentJson(
          id: 'c3',
          username: 'carol',
          body: 'Same here!',
          parentId: 'c1'),
    ];
    final store = _LoggedInStore();
    addTearDown(store.dispose);
    await pumpComments(tester, store: store, goldenSize: true);
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/comments_v149_with_comments.png'),
    );
  });
}
