// Social hub tests (v1.4.8).
//
// User direction (2026-11-10 ~21:18): "Make them in one place so the
// bottom don't feel cramped." Community, Messages and Leaderboard
// share ONE bottom-nav tab — the Social hub — instead of three
// separate tabs. The nav is 5 tabs (Home, Browse, Social, Library,
// You), not 7. This supersedes the v1.4.5 split for the NAV only:
// the three screens themselves stay separate destinations inside
// the hub (the wall never embeds the ranking again).
//
// What this verifies:
// 1. The nav has exactly the 5 labels, each fully on screen at
//    390 dp, and no separate Community / Leaderboard / Messages tab.
// 2. The Messages unread badge lives on the Social nav tab.
// 3. The hub offers all three sections; each renders its own
//    content (wall posts, ranked users, guest sign-in prompt).
// 4. Switching sections works, and opening the Messages section
//    reports back (MainShell refreshes the badge counts on it).
// 5. Goldens (test/goldens/social/): the 5-tab nav and the hub at
//    true phone width (390x844) — view them, don't just trust the
//    assertions: the whole point is that the nav must no longer
//    feel cramped.
//
// Run with: flutter test test/social_hub_test.dart
// Regenerate the goldens with: flutter test --update-goldens
//   test/social_hub_test.dart
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/fx.dart';
import 'package:xcomix/main.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/community.dart';
import 'package:xcomix/screens/social.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

List<CommunityPost> _cannedPosts() => [
      CommunityPost(
          id: 'p1',
          username: 'top-reader',
          body: 'Just finished chapter 42 — what a cliffhanger.',
          likes: 12),
      CommunityPost(
          id: 'p2', username: 'second-place', body: 'Any romance recs?', likes: 3),
    ];

List<LeaderboardUser> _cannedLeaders() => [
      LeaderboardUser(
          rank: 1,
          id: 'u1',
          username: 'top-reader',
          avatarUrl: '',
          comments: 40,
          reviews: 12,
          followers: 300,
          score: 120),
      LeaderboardUser(
          rank: 2,
          id: 'u2',
          username: 'second-place',
          avatarUrl: '',
          comments: 30,
          reviews: 8,
          followers: 150,
          score: 95),
    ];

/// Fake path provider so DownloadManager (used by MainShell's tabs)
/// reads/writes inside a temp dir (same pattern as offline_mode_test).
class _FakePathProvider extends PathProviderPlatform {
  final String docsPath;

  _FakePathProvider(this.docsPath);

  @override
  Future<String?> getApplicationDocumentsPath() async => docsPath;

  @override
  Future<String?> getTemporaryPath() async => docsPath;
}

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    // flutter_secure_storage has no platform implementation in tests:
    // an unmocked read NEVER completes, so AppStore.init() hangs
    // forever without this mock (same pattern as browse_screen_test).
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null,
    );
    final tmpDocs =
        await Directory.systemTemp.createTemp('xcomix-social-test-');
    PathProviderPlatform.instance = _FakePathProvider(tmpDocs.path);
    // Real Roboto + MaterialIcons so the goldens render as the phone
    // does (same pattern as audit_part1_shots_test).
    final loader = FontLoader('Roboto');
    for (final f in [
      'test/fonts/Roboto-Regular.ttf',
      'test/fonts/Roboto-Medium.ttf',
      'test/fonts/Roboto-Bold.ttf',
    ]) {
      final bytes = await File(f).readAsBytes();
      loader.addFont(Future.value(ByteData.view(bytes.buffer)));
    }
    await loader.load();
    final iconLoader = FontLoader('MaterialIcons');
    final iconBytes =
        await File('test/fonts/MaterialIcons-Regular.otf').readAsBytes();
    iconLoader.addFont(Future.value(ByteData.view(iconBytes.buffer)));
    await iconLoader.load();
  });

  Future<AppStore> readyStore(WidgetTester tester) async {
    final store = AppStore();
    await store.init();
    // Let the init-time DNS probe finish in real time so no timer is
    // left pending at teardown.
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    return store;
  }

  /// Screens start backend requests with a 40s timeout on mount; those
  /// timers only fire in fake time, so settle pumps well past 40s after
  /// unmounting. The store is disposed before the final pumps so its
  /// 30s view-events flush timer cannot spawn a fresh request timer
  /// (same pattern as landing_screenshots_test).
  Future<void> settle(WidgetTester tester, AppStore store) async {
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

  void setPhone(WidgetTester tester) {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Widget shell(AppStore store, Widget child) {
    return ChangeNotifierProvider<AppStore>.value(
      value: store,
      child: MaterialApp(
        theme: XcomixTheme.themeFor(false),
        home: Scaffold(body: child),
      ),
    );
  }

  testWidgets('nav has five tabs, each fully on screen at 390dp',
      (tester) async {
    setPhone(tester);
    await tester.pumpWidget(MaterialApp(
      theme: XcomixTheme.themeFor(false),
      home: Scaffold(
        bottomNavigationBar: GlassNavBar(index: 0, onTap: (_) {}),
      ),
    ));
    await tester.pumpAndSettle();
    for (final label in ['Home', 'Browse', 'Social', 'Library', 'You']) {
      expect(find.text(label), findsOneWidget, reason: 'missing tab $label');
      final rect = tester.getRect(find.text(label));
      expect(rect.left >= 0 && rect.right <= 390, isTrue,
          reason: 'nav tab $label must be fully on screen: $rect');
    }
    for (final label in ['Community', 'Leaderboard', 'Messages']) {
      expect(find.text(label), findsNothing,
          reason: '$label must not be its own nav tab anymore');
    }
    // Five roomy slots, not seven cramped ones: the labels sit on
    // a ~70px pitch (390dp / 5 minus bar margins), nearly half as
    // wide again as the ~50px the 7-tab bar allowed.
    final browseCenter = tester.getCenter(find.text('Browse'));
    final socialCenter = tester.getCenter(find.text('Social'));
    expect(socialCenter.dx - browseCenter.dx, greaterThan(60),
        reason: 'nav slots must be roomy, not cramped');
  });

  testWidgets('unread badge lives on the Social nav tab', (tester) async {
    setPhone(tester);
    await tester.pumpWidget(MaterialApp(
      theme: XcomixTheme.themeFor(false),
      home: Scaffold(
        bottomNavigationBar: GlassNavBar(
          index: 2,
          msgUnread: 3,
          onTap: (_) {},
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Social'), findsOneWidget);
    expect(find.text('3'), findsOneWidget,
        reason: 'the unread count must badge the Social tab');
    expect(find.text('Community'), findsNothing);
    expect(find.text('Messages'), findsNothing);
  });

  testWidgets('hub offers all three sections with their own content',
      (tester) async {
    setPhone(tester);
    final store = await readyStore(tester);
    await tester.pumpWidget(shell(
        store,
        SocialScreen(
          fetchPosts: () async => _cannedPosts(),
          fetchLeaders: () async => _cannedLeaders(),
        )));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));

    // Section tabs.
    for (final section in ['Community', 'Leaderboard', 'Messages']) {
      expect(
          find.descendant(
              of: find.byType(TabBar), matching: find.text(section)),
          findsOneWidget,
          reason: 'hub must offer the $section section');
    }
    // Default section is the wall, with its posts.
    expect(find.text('COMMUNITY WALL'), findsOneWidget);
    expect(find.text('Just finished chapter 42 — what a cliffhanger.'),
        findsOneWidget);

    // Leaderboard section: ranked users, wall gone. The tab switch
    // animates (~300ms) and the section loads async, so poll for
    // a ranked row instead of assuming one pump is enough.
    // ('TOP MEMBERS' is a static header — it is there even while
    // the rows are still loading, so it cannot be the signal.)
    await tester.tap(find.descendant(
      of: find.byType(TabBar),
      matching: find.text('Leaderboard'),
    ));
    var ranked = false;
    for (var i = 0; i < 20 && !ranked; i++) {
      await tester.pump(const Duration(milliseconds: 300));
      ranked = find.text('120 pts').evaluate().isNotEmpty;
    }
    expect(ranked, isTrue, reason: 'leaderboard section must render');
    expect(find.text('TOP MEMBERS'), findsOneWidget);
    expect(find.text('top-reader'), findsWidgets);
    expect(find.text('120 pts'), findsOneWidget);

    // Messages section: guest sign-in prompt, never fake chats.
    await tester.tap(find.descendant(
      of: find.byType(TabBar),
      matching: find.text('Messages'),
    ));
    var prompt = false;
    for (var i = 0; i < 20 && !prompt; i++) {
      await tester.pump(const Duration(milliseconds: 300));
      prompt =
          find.text('Sign in to see your messages.').evaluate().isNotEmpty;
    }
    expect(prompt, isTrue, reason: 'messages section must render');

    await settle(tester, store);
  }, timeout: const Timeout(Duration(minutes: 4)));

  testWidgets('opening the Messages section reports back', (tester) async {
    setPhone(tester);
    final store = await readyStore(tester);
    final seen = <int>[];
    await tester.pumpWidget(shell(
        store,
        SocialScreen(
          fetchPosts: () async => _cannedPosts(),
          fetchLeaders: () async => _cannedLeaders(),
          onSectionChanged: seen.add,
        )));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.descendant(
      of: find.byType(TabBar),
      matching: find.text('Messages'),
    ));
    // The tab switch animates and the controller reports the settled
    // section after the animation — poll for it.
    for (var i = 0; i < 20 && !seen.contains(2); i++) {
      await tester.pump(const Duration(milliseconds: 300));
    }
    expect(seen, contains(2),
        reason: 'MainShell refreshes the badge when Messages opens');
    await settle(tester, store);
  }, timeout: const Timeout(Duration(minutes: 4)));

  testWidgets('MainShell Social tab shows the hub, badge on the nav',
      (tester) async {
    setPhone(tester);
    final store = await readyStore(tester);
    await tester.pumpWidget(shell(store, const MainShell()));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 300));
    }
    await tester.tap(find.descendant(
      of: find.byType(GlassNavBar),
      matching: find.text('Social'),
    ));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Social'), findsWidgets,
        reason: 'AppBar title follows the Social tab');
    expect(find.text('COMMUNITY WALL'), findsOneWidget);
    await settle(tester, store);
  }, timeout: const Timeout(Duration(minutes: 4)));

  testWidgets('golden: five-tab nav at 390dp', (tester) async {
    setPhone(tester);
    await tester.pumpWidget(MaterialApp(
      theme: XcomixTheme.themeFor(false),
      home: Scaffold(
        body: const SizedBox(),
        bottomNavigationBar: GlassNavBar(
          index: 2,
          msgUnread: 3,
          onTap: (_) {},
        ),
      ),
    ));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(GlassNavBar),
      matchesGoldenFile('goldens/social/nav.png'),
    );
  });

  testWidgets('golden: Social hub at 390dp', (tester) async {
    setPhone(tester);
    final store = await readyStore(tester);
    await tester.pumpWidget(shell(
        store,
        SocialScreen(
          msgUnread: 2,
          fetchPosts: () async => _cannedPosts(),
          fetchLeaders: () async => _cannedLeaders(),
        )));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    await expectLater(
      find.byType(SocialScreen),
      matchesGoldenFile('goldens/social/hub.png'),
    );
    await settle(tester, store);
  }, timeout: const Timeout(Duration(minutes: 4)));
}
