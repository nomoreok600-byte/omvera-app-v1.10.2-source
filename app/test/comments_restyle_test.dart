// Comments restyle regression tests (v1.4.8, fix agent C).
//
// The restyle is visual only — posting, rating, replying and loading
// must behave exactly as before — so these tests drive the real
// CommentsWidget against a MockClient-backed SocialApi (the widget's
// optional `socialApi` test seam; production call sites omit it) and
// assert behaviour + the new look's key markers:
//
//   - exactly ONE section header ("COMMENTS" micro-label + "Comments"
//     title + count pill) — detail.dart used to render a second
//     "COMMENTS / Comments" pair above the widget;
//   - the new empty state ("No comments yet" + invitation) instead of
//     the bare generic box;
//   - comment cards with usernames, amber rating stars, a likes pill
//     and a Reply action; replies nest under their parent and carry
//     no Reply action of their own;
//   - the composer: 5 tappable stars with toggle-off, a rating label,
//     the "Write a comment…" field and a Post button that posts and
//     refetches;
//   - the unavailable state still offers Retry, and Retry reloads.
//
// Two goldens (phone width, 390 logical px) pin the look in both
// states: empty and with comments. View them with human eyes before
// calling the restyle done — a passing golden only means the pixels
// didn't change.
//
// Run with: flutter test test/comments_restyle_test.dart
// Goldens:  flutter test test/comments_restyle_test.dart --update-goldens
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
      // Relative to now, not a fixed timestamp: the rendered '6h ago'
      // label is computed from wall-clock now, so a fixed timestamp
      // made the golden flip ('5h ago' -> '6h ago') as the hour
      // passed after the golden was generated.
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
    // Material icons (vendored from the Flutter SDK, like the Roboto
    // files above): without it every icon renders as a tofu box in
    // goldens, and the restyle can't be judged from the pixels.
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
            return http.Response(
                jsonEncode({'error': 'boom'}), 500,
                headers: {'content-type': 'application/json'});
          }
          return http.Response(jsonEncode({'data': commentsData}), 200,
              headers: {'content-type': 'application/json'});
        }
        if (req.url.path == '/api/comments' && req.method == 'POST') {
          final body =
              jsonDecode(req.body) as Map<String, dynamic>;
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
    // Let the mock fetch resolve and the entrance animations finish.
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(seconds: 2));
  }

  testWidgets('empty state: single header, new empty panel, composer',
      (tester) async {
    final store = _LoggedInStore();
    addTearDown(store.dispose);
    await pumpComments(tester, store: store);

    // Exactly one header: the old detail-screen pair + widget header
    // used to render "COMMENTS / Comments" twice.
    expect(find.text('COMMENTS'), findsOneWidget);
    expect(find.text('Comments'), findsOneWidget);
    // Count pill shows 0 when loaded with no comments.
    expect(find.text('0'), findsOneWidget);
    // New empty state, not the generic box.
    expect(find.text('No comments yet'), findsOneWidget);
    expect(find.text('Be the first to share your thoughts on this title.'),
        findsOneWidget);
    // Composer is present for a signed-in user.
    expect(find.text('RATE THIS TITLE (OPTIONAL)'), findsOneWidget);
    expect(find.text('Tap a star to rate'), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
    expect(find.text('Write a comment…'), findsOneWidget);
    expect(find.text('Post'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('with comments: cards, stars, likes pill, nested reply',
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
      _commentJson(
          id: 'c3',
          username: 'carol',
          body: 'Same here!',
          parentId: 'c1'),
    ];
    final store = _LoggedInStore();
    addTearDown(store.dispose);
    await pumpComments(tester, store: store);

    // Two "3"s on screen: the crimson count pill in the header and
    // the likes pill on alice's card.
    expect(find.text('3'), findsNWidgets(2));
    expect(find.text('alice'), findsOneWidget);
    expect(find.text('bob'), findsOneWidget);
    expect(find.text('carol'), findsOneWidget);
    expect(find.text('This chapter was amazing.'), findsOneWidget);
    // Reply action exists on top-level comments only — the nested
    // reply (carol) must not get one.
    expect(find.text('Reply'), findsNWidgets(2));
    // Rating stars render on the rated card (5 filled ember stars).
    expect(find.byIcon(Icons.star), findsWidgets);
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
    await tester.enterText(
        find.byType(TextField), 'Loved this one.');
    await tester.tap(find.text('Post'));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(seconds: 1));

    expect(postedBodies, hasLength(1));
    expect(postedBodies.single['body'], 'Loved this one.');
    expect(postedBodies.single['rating'], 5);
    expect(postedBodies.single['manga_key'], 'test-manga');
    expect(find.text('Loved this one.'), findsOneWidget);
    // Composer resets after a successful post.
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
    // Capture the Scaffold, not just the widget: the glass panels
    // are translucent, so they only read as dark glass when the
    // opaque dark scaffold background is behind them in the capture.
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/comments_empty.png'),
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
    // Capture the Scaffold, not just the widget: the glass panels
    // are translucent, so they only read as dark glass when the
    // opaque dark scaffold background is behind them in the capture.
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('goldens/comments_with_comments.png'),
    );
  });
}
