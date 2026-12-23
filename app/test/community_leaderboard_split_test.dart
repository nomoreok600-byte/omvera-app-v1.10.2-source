/// Issue 3 (v1.4.5): Community and Leaderboard must be separate
/// destinations — NOT one page with the leaderboard embedded above
/// the wall.
///
/// The old Community page embedded the full top-50 leaderboard above
/// the wall (heading 'Leaderboard', 'TOP MEMBERS' label, ranked rows).
/// The split:
///
/// - CommunityScreen is the wall only (posts, composer, likes, replies).
/// - LeaderboardScreen (lib/screens/leaderboard.dart) owns the ranking,
///   loading it with the same api.fetchLeaderboard() call as before.
///
/// v1.4.8 REVERSAL (user 2026-11-10: "Make them in one place so the
/// bottom don't feel cramped"): the BOTTOM NAV no longer has
/// Community / Leaderboard / Messages as three separate tabs — the
/// nav is 5 tabs (Home, Browse, Social, Library, You) and the three
/// live as sections inside the Social hub (lib/screens/social.dart).
/// The screens themselves stay separate destinations (the wall never
/// embeds the ranking again); only their NAV entry is combined.
/// The two nav tests below assert the hub, not the old 7-tab nav.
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
import 'package:xcomix/screens/leaderboard.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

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
      LeaderboardUser(
          rank: 3,
          id: 'u3',
          username: 'third-place',
          avatarUrl: '',
          comments: 10,
          reviews: 4,
          followers: 50,
          score: 41),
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
        await Directory.systemTemp.createTemp('xcomix-split-test-');
    PathProviderPlatform.instance = _FakePathProvider(tmpDocs.path);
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

  Widget shell(AppStore store, Widget child) {
    return ChangeNotifierProvider<AppStore>.value(
      value: store,
      child: MaterialApp(
        theme: XcomixTheme.themeFor(false),
        home: Scaffold(body: child),
      ),
    );
  }

  /// Pumps until the screen's loading shimmer is gone (its load has
  /// resolved, one way or the other) or [maxSeconds] of fake time
  /// have passed — covers the 40s request timeout when offline.
  Future<void> waitForLoad(WidgetTester tester,
      {int maxSeconds = 60}) async {
    for (var elapsed = 0; elapsed < maxSeconds; elapsed += 5) {
      await tester.pump(const Duration(seconds: 5));
      if (find.byType(ShimmerBox).evaluate().isEmpty) return;
    }
  }

  testWidgets('community screen contains no leaderboard UI',
      (tester) async {
    final store = await readyStore(tester);
    await tester.pumpWidget(
        shell(store, const CommunityScreen(showAppBar: false)));
    await waitForLoad(tester);

    // No leaderboard heading, label, rows or empty state anywhere.
    expect(find.text('Leaderboard'), findsNothing);
    expect(find.text('TOP MEMBERS'), findsNothing);
    expect(find.text("The leaderboard isn't available right now"),
        findsNothing);
    expect(find.text('No members ranked yet.'), findsNothing);
    expect(find.textContaining('pts'), findsNothing);
    // The wall itself is still here.
    expect(find.text('COMMUNITY WALL'), findsOneWidget);
    expect(find.text('Posts'), findsOneWidget);

    await settle(tester, store);
  }, timeout: const Timeout(Duration(minutes: 4)));

  testWidgets('leaderboard screen loads and shows ranked users',
      (tester) async {
    // v1.7.5: LeaderboardScreen reads the mode from AppStore in build
    // (mode-aware accents), so it must be pumped under a provider.
    final store = await readyStore(tester);
    await tester.pumpWidget(shell(
      store,
      LeaderboardScreen(fetchLeaders: () async => _cannedLeaders()),
    ));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('TOP MEMBERS'), findsOneWidget);
    expect(find.text('Leaderboard'), findsWidgets);
    expect(
        find.text('Ranked by comments, reviews, followers and library size.'),
        findsOneWidget);
    for (final u in _cannedLeaders()) {
      expect(find.text(u.username), findsOneWidget);
      expect(find.text('${u.score} pts'), findsOneWidget);
      expect(
          find.text(
              '${u.comments} comments · ${u.reviews} reviews · ${u.followers} followers'),
          findsOneWidget);
    }
    // Rank order is preserved: rank 1 renders above rank 2, rank 2
    // above rank 3.
    final y1 = tester.getTopLeft(find.text('top-reader')).dy;
    final y2 = tester.getTopLeft(find.text('second-place')).dy;
    final y3 = tester.getTopLeft(find.text('third-place')).dy;
    expect(y1 < y2 && y2 < y3, isTrue);

    await settle(tester, store);
  }, timeout: const Timeout(Duration(minutes: 4)));

  testWidgets('leaderboard screen reports a failed load honestly',
      (tester) async {
    final store = await readyStore(tester);
    await tester.pumpWidget(shell(
        store,
        LeaderboardScreen(
            fetchLeaders: () async => throw Exception('offline'))));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text("The leaderboard isn't available right now"),
        findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    expect(find.text('top-reader'), findsNothing);

    await settle(tester, store);
  }, timeout: const Timeout(Duration(minutes: 4)));

  testWidgets('leaderboard screen loads through the real API call',
      (tester) async {
    // No fetch override: the screen must call
    // AppStore.api.fetchLeaderboard() itself. In the test sandbox the
    // backend is unreachable, so the honest outcome is the offline
    // empty state — but if the network does answer, real ranked rows
    // are equally acceptable. Either way the load must resolve.
    final store = await readyStore(tester);
    await tester.pumpWidget(
        shell(store, const LeaderboardScreen(showAppBar: false)));
    await waitForLoad(tester);

    expect(find.byType(ShimmerBox), findsNothing,
        reason: 'leaderboard load must resolve, not spin forever');
    expect(find.text('Leaderboard'), findsWidgets);
    final offlineEmpty =
        find.text("The leaderboard isn't available right now").evaluate();
    final rankedRows = find.textContaining('pts').evaluate();
    expect(offlineEmpty.isNotEmpty || rankedRows.isNotEmpty, isTrue,
        reason: 'expected the offline empty state or ranked users');

    await settle(tester, store);
  }, timeout: const Timeout(Duration(minutes: 4)));

  testWidgets('bottom nav has one Social tab, not three separate tabs',
      (tester) async {
    int? tapped;
    await tester.pumpWidget(MaterialApp(
      theme: XcomixTheme.themeFor(false),
      home: Scaffold(
        bottomNavigationBar: GlassNavBar(
          index: 2,
          onTap: (i) => tapped = i,
        ),
      ),
    ));
    await tester.pumpAndSettle();

    // Five tabs, each with its own label — the three social
    // destinations share the one 'Social' tab now.
    for (final label in ['Home', 'Browse', 'Social', 'Library', 'You']) {
      expect(find.text(label), findsOneWidget, reason: 'missing tab $label');
    }
    for (final label in ['Community', 'Leaderboard', 'Messages']) {
      expect(find.text(label), findsNothing,
          reason: '$label must not be its own nav tab anymore');
    }
    await tester.tap(find.text('Social'));
    expect(tapped, 2, reason: 'Social is the tab after Browse');
    await tester.tap(find.text('Home'));
    expect(tapped, 0);
  });

  testWidgets('MainShell Social tab opens the hub with all three sections',
      (tester) async {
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

    // AppBar title follows the tab; the hub's TabBar offers all
    // three sections; the default section is the Community wall.
    expect(find.text('Social'), findsWidgets);
    for (final section in ['Community', 'Leaderboard', 'Messages']) {
      expect(
          find.descendant(
              of: find.byType(TabBar), matching: find.text(section)),
          findsOneWidget,
          reason: 'hub must offer the $section section');
    }
    expect(find.text('COMMUNITY WALL'), findsOneWidget);

    // Leaderboard section: the ranking (or its honest empty state
    // when the backend is unreachable in the sandbox). The section
    // page mounts lazily on the tab switch and its load only starts
    // then, so first poll until the Community wall has actually
    // gone (the switch completed) — waitForLoad alone would return
    // early, because "no shimmer yet" is also true before the
    // Leaderboard page has mounted.
    await tester.tap(find.descendant(
      of: find.byType(TabBar),
      matching: find.text('Leaderboard'),
    ));
    var switched = false;
    for (var i = 0; i < 20 && !switched; i++) {
      await tester.pump(const Duration(milliseconds: 300));
      switched = find.text('COMMUNITY WALL').evaluate().isEmpty;
    }
    expect(switched, isTrue, reason: 'leaderboard section must open');
    await waitForLoad(tester);
    expect(find.text('Leaderboard'), findsWidgets);
    final offlineEmpty = find
        .text("The leaderboard isn't available right now")
        .evaluate();
    final rankedRows = find.textContaining('pts').evaluate();
    expect(offlineEmpty.isNotEmpty || rankedRows.isNotEmpty, isTrue,
        reason: 'expected the offline empty state or ranked users');

    // Messages section: guest sees the sign-in prompt, never fake
    // conversations. Poll for the switch, as above.
    await tester.tap(find.descendant(
      of: find.byType(TabBar),
      matching: find.text('Messages'),
    ));
    var msgPrompt = false;
    for (var i = 0; i < 20 && !msgPrompt; i++) {
      await tester.pump(const Duration(milliseconds: 300));
      msgPrompt =
          find.text('Sign in to see your messages.').evaluate().isNotEmpty;
    }
    expect(msgPrompt, isTrue, reason: 'messages section must render');

    await settle(tester, store);
  }, timeout: const Timeout(Duration(minutes: 4)));
}
