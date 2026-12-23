// Audit Part 2 regression tests (v1.4.7 audit).
//
// One test per defect found while visually auditing the screens in
// AUDIT-PART2.md, plus empty/error-state coverage for those screens.
// Shared harness (fake HTTP, fake store/catalog/path-provider, canned
// content, pumping helpers) lives in audit_part2_harness.dart, shared
// with audit_part2_shots_test.dart.
//
// Downloads singular plurals ("1 chapter" / "1 page") live in
// audit_part2_downloads_singular_test.dart instead: DownloadManager
// caches its init future per process, so the empty state (tested here)
// and a seeded state cannot share one process.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/community.dart';
import 'package:xcomix/screens/downloads.dart';
import 'package:xcomix/screens/feedback.dart';
import 'package:xcomix/screens/forgot_password.dart';
import 'package:xcomix/screens/leaderboard.dart';
import 'package:xcomix/screens/messages.dart';
import 'package:xcomix/screens/search.dart';

import 'audit_part2_harness.dart';

void main() {
  late Directory tmpDocs;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null,
    );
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

    tmpDocs = await Directory.systemTemp.createTemp('xcomix-audit2-fixes-');
    PathProviderPlatform.instance = AuditPathProvider(tmpDocs.path);
    HttpOverrides.global = AuditHttpOverrides();
  });

  tearDownAll(() {
    HttpOverrides.global = null;
    AuditHttpOverrides.routeOverride = null;
  });

  /// Horizontal gap between a username and the timestamp sharing its
  /// row. The username Text is ellipsized, so its box runs to the edge
  /// of the space it was given; the timestamp's left edge minus the
  /// text box's right edge is exactly the visible gap. Before the
  /// audit fix this was 0 (the ellipsis ran into "just now").
  double usernameTimeGap(WidgetTester tester, String username) {
    final nameRect = tester.getRect(find.text(username));
    Rect? match;
    for (final e in find.text('just now').evaluate()) {
      final r = tester.getRect(find.byWidget(e.widget));
      if ((r.top - nameRect.top).abs() < 4) {
        match = r;
        break;
      }
    }
    expect(match, isNotNull,
        reason: 'no timestamp on the "$username" row');
    return match!.left - nameRect.right;
  }

  testWidgets('audit2-fix community: gap between long username and time',
      (tester) async {
    auditSetPhone(tester);
    await tester.pumpWidget(auditShell(
        auditSignedInStore(),
        Scaffold(
            body: CommunityScreen(
                showAppBar: false,
                fetchPosts: () async => auditPosts()))));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(
        usernameTimeGap(
            tester, 'AReallyLongUsernameThatKeepsGoingAndGoing'),
        greaterThanOrEqualTo(8));
    expect(tester.takeException(), isNull);
  });

  testWidgets('audit2-fix messages: gap between long username and time',
      (tester) async {
    auditSetPhone(tester);
    await tester.pumpWidget(auditShell(
        auditSignedInStore(),
        const Scaffold(body: MessagesScreen(showAppBar: false))));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    expect(
        usernameTimeGap(
            tester, 'AReallyLongUsernameThatKeepsGoingAndGoing'),
        greaterThanOrEqualTo(8));
    expect(tester.takeException(), isNull);
  });

  testWidgets('audit2-fix leaderboard: singular counts read correctly',
      (tester) async {
    auditSetPhone(tester);
    // v1.7.5: LeaderboardScreen reads the mode from AppStore in build
    // (mode-aware accents), so it must be pumped under a provider.
    await tester.pumpWidget(auditShell(
      AuditStore(),
      Scaffold(
        body: LeaderboardScreen(
          showAppBar: false,
          fetchLeaders: () async => [
            LeaderboardUser(
                rank: 1,
                id: 'u1',
                username: 'solo',
                avatarUrl: '',
                comments: 1,
                reviews: 1,
                followers: 1,
                score: 3),
            LeaderboardUser(
                rank: 2,
                id: 'u2',
                username: 'plural',
                avatarUrl: '',
                comments: 2,
                reviews: 0,
                followers: 1,
                score: 2),
          ],
        ),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('1 comment · 1 review · 1 follower'), findsOneWidget);
    expect(find.text('2 comments · 0 reviews · 1 follower'), findsOneWidget);
    expect(find.text('1 followers'), findsNothing);
    expect(find.text('1 comments'), findsNothing);
  });

  testWidgets('audit2-fix downloads: empty state with no downloads',
      (tester) async {
    auditSetPhone(tester);
    // No seed in this process: the manager inits to an empty index.
    await initDownloadsForTest(tester);
    await tester.pumpWidget(
        auditShell(AuditStore(), const Scaffold(body: DownloadsScreen())));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('No downloads yet'), findsOneWidget);
    expect(find.text('Browse titles'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('audit2-fix community: empty state', (tester) async {
    auditSetPhone(tester);
    await tester.pumpWidget(auditShell(
        auditSignedInStore(),
        Scaffold(
            body: CommunityScreen(
                showAppBar: false, fetchPosts: () async => []))));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('No community posts yet — be the first to post.'),
        findsOneWidget);
  });

  testWidgets('audit2-fix messages: empty state', (tester) async {
    AuditHttpOverrides.routeOverride = (method, uri, body) {
      if (method == 'GET' && uri.path == '/api/messages/conversations') {
        return (200, {'data': []});
      }
      return null;
    };
    addTearDown(() => AuditHttpOverrides.routeOverride = null);
    auditSetPhone(tester);
    await tester.pumpWidget(auditShell(
        auditSignedInStore(),
        const Scaffold(body: MessagesScreen(showAppBar: false))));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('No messages yet — start a conversation with another member.'),
        findsOneWidget);
  });

  testWidgets('audit2-fix search: error state with Retry', (tester) async {
    auditSetPhone(tester);
    final store = AuditStore(
        catalog: CatalogService(
            safeSources: [AuditSearchSource(throwOnSearch: true)],
            adultSources: []));
    await tester.pumpWidget(auditShell(store, const SearchScreen()));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'one');
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Search failed. Check your connection.'),
        findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
  });

  testWidgets('audit2-fix forgot password: empty identifier is rejected',
      (tester) async {
    auditSetPhone(tester);
    await tester.pumpWidget(
        auditShell(AuditStore(), const ForgotPasswordScreen()));
    await tester.pump();
    await tester.tap(find.text('Send reset request'));
    await tester.pump();
    expect(find.text('Enter your email or username.'), findsOneWidget);
    // Still on step 0 — no reset-code field appeared.
    expect(find.text('Reset code from admin'), findsNothing);
  });

  testWidgets('audit2-fix feedback: validation errors, then submit works',
      (tester) async {
    auditSetPhone(tester);
    await tester.pumpWidget(
        auditShell(AuditStore(), const FeedbackScreen()));
    await tester.pump();
    await tester.tap(find.text('Send bug report'));
    await tester.pump();
    expect(
        find.text(
            'Please give your report a short title (at least 3 characters).'),
        findsOneWidget);
    expect(
        find.text(
            'Please describe it in a little more detail (at least 10 characters).'),
        findsOneWidget);
    expect(find.text('Thanks — your report was sent.'), findsNothing);

    await tester.enterText(find.byType(TextField).first, 'Crash on open');
    await tester.enterText(
        find.byType(TextField).last, 'The app crashes every time I open the library tab.');
    await tester.tap(find.text('Send bug report'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Thanks — your report was sent.'), findsOneWidget);
  });
}
