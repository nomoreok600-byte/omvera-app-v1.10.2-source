// Audit Part 2 screenshots (v1.4.7 audit).
//
// Renders EVERY screen nobody else owns at TRUE phone width (390x844
// logical) and captures goldens under test/goldens/audit2/ for visual
// inspection. Run with --update-goldens to (re)generate them, then VIEW
// each PNG before judging a screen.
//
// Shared harness (fake HTTP, fake store/catalog/path-provider, canned
// content, pumping helpers) lives in audit_part2_harness.dart, shared
// with audit_part2_fixes_test.dart.
//
// Run with: flutter test test/audit_part2_shots_test.dart --update-goldens
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/downloads.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/community.dart';
import 'package:xcomix/screens/downloads.dart';
import 'package:xcomix/screens/feedback.dart';
import 'package:xcomix/screens/forgot_password.dart';
import 'package:xcomix/screens/leaderboard.dart';
import 'package:xcomix/screens/messages.dart';
import 'package:xcomix/screens/notifications.dart';
import 'package:xcomix/screens/onboarding.dart';
import 'package:xcomix/screens/search.dart';
import 'package:xcomix/screens/settings.dart';
import 'package:xcomix/screens/user_profile.dart';
import 'package:xcomix/screens/you.dart';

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

    tmpDocs = await Directory.systemTemp.createTemp('xcomix-audit2-');
    PathProviderPlatform.instance = AuditPathProvider(tmpDocs.path);
    HttpOverrides.global = AuditHttpOverrides();

    // Seed the downloads index BEFORE any DownloadsScreen pumps
    // (DownloadManager caches its init future).
    // Fixed date, not DateTime.now(): the downloads-expanded golden
    // shows '9 Nov 2026', and a live date made the golden fail on
    // every day after it was generated. Distinct TIMES on that day:
    // series sort by latest download desc, so identical timestamps
    // tied and flipped the card order (One Piece first instead of
    // the golden's long-title first); the display is day-only, so
    // the times never show.
    await seedDownloads(tmpDocs.path, [
      DownloadedChapter(
        mangaId: 'm-one-piece',
        mangaTitle: 'One Piece',
        mangaSlug: 'one-piece',
        coverUrl: '',
        chapterId: 'ch-1',
        chapterNumber: '1',
        chapterTitle: 'Romance Dawn',
        bytes: 12 * 1024 * 1024,
        downloadedAt: DateTime(2026, 11, 9, 9),
        pageCount: 3,
        mangaSource: 'katana',
        mangaSourceUrl: 'https://example.invalid/manga/one-piece',
      ),
      DownloadedChapter(
        mangaId: 'm-one-piece',
        mangaTitle: 'One Piece',
        mangaSlug: 'one-piece',
        coverUrl: '',
        chapterId: 'ch-2',
        chapterNumber: '2',
        chapterTitle: 'They Call Him Straw Hat Luffy',
        bytes: 9 * 1024 * 1024,
        downloadedAt: DateTime(2026, 11, 9, 8),
        pageCount: 2,
        mangaSource: 'katana',
        mangaSourceUrl: 'https://example.invalid/manga/one-piece',
      ),
      DownloadedChapter(
        mangaId: 'm-long',
        mangaTitle:
            'A Very Long Manga Title That Keeps Going And Going And Going',
        mangaSlug: 'long-title',
        coverUrl: '',
        chapterId: 'ch-9',
        chapterNumber: '9',
        chapterTitle: '',
        bytes: 3 * 1024 * 1024,
        downloadedAt: DateTime(2026, 11, 9, 10),
        pageCount: 2,
        mangaSource: 'katana',
        mangaSourceUrl: 'https://example.invalid/manga/long-title',
      ),
    ]);
    // ignore: avoid_print
    print('AUDIT2 seeded downloads index under ${tmpDocs.path}');
  });

  tearDownAll(() {
    HttpOverrides.global = null;
  });

  testWidgets('audit2 community populated (signed in)', (tester) async {
    auditSetPhone(tester);
    await tester.pumpWidget(auditShell(
        auditSignedInStore(),
        Scaffold(
            body: CommunityScreen(
                showAppBar: false,
                fetchPosts: () async => auditPosts()))));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('COMMUNITY WALL'), findsOneWidget);
    expect(find.textContaining('cliffhanger is unreal'), findsOneWidget);
    expect(find.text('Replying to rifat'), findsNothing);
    await auditGolden(tester, 'community-populated', find.byType(CommunityScreen));
  });

  testWidgets('audit2 community signed out', (tester) async {
    auditSetPhone(tester);
    await tester.pumpWidget(auditShell(
        AuditStore(),
        Scaffold(
            body: CommunityScreen(
                showAppBar: false,
                fetchPosts: () async => auditPosts()))));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Sign in to post, like and reply.'), findsOneWidget);
    await auditGolden(tester, 'community-signed-out', find.byType(CommunityScreen));
  });

  testWidgets('audit2 leaderboard populated', (tester) async {
    auditSetPhone(tester);
    // v1.7.5: LeaderboardScreen reads the mode from AppStore in build
    // (mode-aware accents), so it must be pumped under a provider.
    await tester.pumpWidget(auditShell(
      AuditStore(),
      Scaffold(
        body: LeaderboardScreen(
            showAppBar: false,
            fetchLeaders: () async => auditLeaders()),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('top-reader'), findsOneWidget);
    expect(find.text('9876 pts'), findsOneWidget);
    expect(find.text('47'), findsOneWidget);
    await auditGolden(
        tester, 'leaderboard-populated', find.byType(LeaderboardScreen));
  });

  testWidgets('audit2 messages list populated', (tester) async {
    auditSetPhone(tester);
    await tester.pumpWidget(auditShell(
        auditSignedInStore(),
        const Scaffold(body: MessagesScreen(showAppBar: false))));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Jonathan'), findsOneWidget);
    expect(find.text('OhKayla'), findsOneWidget);
    expect(find.text('9+'), findsOneWidget,
        reason: '12 unread shows as 9+');
    expect(find.text('just now'), findsWidgets);
    await auditGolden(tester, 'messages-list', find.byType(MessagesScreen));
  });

  testWidgets('audit2 messages signed out', (tester) async {
    auditSetPhone(tester);
    await tester.pumpWidget(auditShell(
        AuditStore(), const Scaffold(body: MessagesScreen(showAppBar: false))));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Sign in to see your messages.'), findsOneWidget);
    await auditGolden(tester, 'messages-signed-out', find.byType(MessagesScreen));
  });

  testWidgets('audit2 message thread', (tester) async {
    auditSetPhone(tester);
    await tester.pumpWidget(auditShell(
        auditSignedInStore(),
        const MessageThreadScreen(userId: '1', username: 'Jonathan')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Hey, have you read the latest chapter yet?'),
        findsOneWidget);
    expect(find.text('Write a message…'), findsOneWidget);
    await auditGolden(tester, 'messages-thread', find.byType(MessageThreadScreen));
  });

  testWidgets('audit2 new message sheet', (tester) async {
    auditSetPhone(tester);
    await tester.pumpWidget(
        auditShell(auditSignedInStore(), const Scaffold(body: MessagesScreen())));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byTooltip('New message'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('New message'), findsOneWidget);
    expect(find.text('Username'), findsOneWidget);
    await auditGolden(tester, 'messages-new-sheet', find.byType(MaterialApp));
  });

  testWidgets('audit2 you signed out', (tester) async {
    auditSetPhone(tester);
    await tester.pumpWidget(
        auditShell(AuditStore(), const Scaffold(body: YouScreen())));
    await tester.pump();
    expect(find.text('YOUR PROFILE'), findsOneWidget);
    expect(find.text('Welcome to Omvera'), findsOneWidget);
    await auditGolden(tester, 'you-signed-out', find.byType(YouScreen));
  });

  testWidgets('audit2 you signed in (long username + email)',
      (tester) async {
    auditSetPhone(tester);
    final store = AuditStore(
      signedIn: true,
      user: {
        'id': 'me',
        'username': 'AReallyLongUsernameThatKeepsGoingAndGoing',
        'email': 'a-really-long-email-address-that-keeps-going@example.com',
      },
      bookmarks: [auditBookmark('One Piece'), auditBookmark('Naruto')],
      history: [(manga: auditBookmark('One Piece'), chapterId: 'ch-1')],
    );
    await tester.pumpWidget(
        auditShell(store, const Scaffold(body: YouScreen())));
    await tester.pump();
    expect(find.text('AReallyLongUsernameThatKeepsGoingAndGoing'),
        findsOneWidget);
    expect(
        find.text('a-really-long-email-address-that-keeps-going@example.com'),
        findsOneWidget);
    await auditGolden(tester, 'you-signed-in', find.byType(YouScreen));
  });

  testWidgets('audit2 settings signed in', (tester) async {
    auditSetPhone(tester);
    await tester.pumpWidget(auditShell(auditSignedInStore(), const SettingsScreen()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Settings'), findsOneWidget);
    expect(find.text('Default reading mode'), findsOneWidget);
    // NOTE: the "Storage used" value is real async file IO. In a
    // widget test it stalls in the fake-async zone (same harness
    // quirk as DownloadManager.init — IO started in the fake zone
    // never completes), so the row keeps its shimmer here. The code
    // always resolves: _refreshStorage catches every error and
    // setStates _storageLoading=false (worst case "0 B"). Verified by
    // inspection, not by this render.
    await auditGolden(tester, 'settings-top', find.byType(SettingsScreen));
    // Scroll until the bottom tile exists instead of a fixed drag
    // distance (Settings length changes as sections come and go).
    await tester.scrollUntilVisible(
      find.text('View welcome guide'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump();
    await auditSettleFrames(tester);
    expect(find.text('View welcome guide'), findsOneWidget);
    await auditGolden(tester, 'settings-bottom', find.byType(SettingsScreen));
  });

  testWidgets('audit2 search initial', (tester) async {
    auditSetPhone(tester);
    final store = AuditStore(
        catalog: CatalogService(
            safeSources: [AuditSearchSource()], adultSources: []));
    await tester.pumpWidget(auditShell(store, const SearchScreen()));
    await tester.pump();
    expect(find.text('Type at least 2 characters to search.'),
        findsOneWidget);
    await auditGolden(tester, 'search-initial', find.byType(SearchScreen));
  });

  testWidgets('audit2 search results', (tester) async {
    auditSetPhone(tester);
    final store = AuditStore(
        catalog: CatalogService(
            safeSources: [AuditSearchSource()], adultSources: []));
    await tester.pumpWidget(auditShell(store, const SearchScreen()));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'one');
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('One Piece'), findsOneWidget);
    expect(
        find.text(
            'A Very Long Manga Title That Keeps Going And Going And Going'),
        findsOneWidget);
    await auditGolden(tester, 'search-results', find.byType(SearchScreen));
  });

  testWidgets('audit2 notifications populated', (tester) async {
    auditSetPhone(tester);
    await tester.pumpWidget(
        auditShell(auditSignedInStore(), const NotificationsScreen()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Post liked'), findsOneWidget);
    expect(find.text('Mark all read'), findsOneWidget);
    await auditGolden(
        tester, 'notifications-populated', find.byType(NotificationsScreen));
  });

  testWidgets('audit2 notifications signed out', (tester) async {
    auditSetPhone(tester);
    await tester.pumpWidget(auditShell(AuditStore(), const NotificationsScreen()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Sign in to see your notifications.'), findsOneWidget);
    await auditGolden(tester, 'notifications-signed-out',
        find.byType(NotificationsScreen));
  });

  testWidgets('audit2 downloads populated', (tester) async {
    auditSetPhone(tester);
    // Init the manager in the REAL zone first: init() started inside
    // the fake-async zone never completes (its file IO stalls there).
    await initDownloadsForTest(tester);
    await tester.pumpWidget(
        auditShell(AuditStore(), const Scaffold(body: DownloadsScreen())));
    // The manager's init future completed in the real zone, so the
    // screen's `.then` continuation also lives there: a real-async
    // window is needed before fake pumps will show the loaded list.
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('One Piece'), findsOneWidget);
    expect(find.text('DOWNLOADED SERIES'), findsOneWidget);
    await auditGolden(tester, 'downloads-populated', find.byType(DownloadsScreen));
    // Expand both series to audit the chapter rows. (Series order is
    // by most-recent download, so the long-title series is first.)
    await tester.tap(find.byTooltip('Show chapters').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Chapter 9'), findsOneWidget);
    // The first card's button is now 'Collapse'; the remaining
    // 'Show chapters' button belongs to One Piece.
    await tester.tap(find.byTooltip('Show chapters').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Romance Dawn'), findsOneWidget);
    expect(find.text('They Call Him Straw Hat Luffy'), findsOneWidget);
    await auditGolden(tester, 'downloads-expanded', find.byType(DownloadsScreen));
  });

  testWidgets('audit2 feedback form', (tester) async {
    auditSetPhone(tester);
    await tester.pumpWidget(auditShell(AuditStore(), const FeedbackScreen()));
    await tester.pump();
    expect(find.text('What is this about?'), findsOneWidget);
    expect(find.text('Title'), findsOneWidget);
    expect(find.text('Description'), findsOneWidget);
    await auditGolden(tester, 'feedback', find.byType(FeedbackScreen));
  });

  testWidgets('audit2 forgot password step 0', (tester) async {
    auditSetPhone(tester);
    await tester.pumpWidget(
        auditShell(AuditStore(), const ForgotPasswordScreen()));
    await tester.pump();
    expect(find.text('Send reset request'), findsOneWidget);
    await auditGolden(tester, 'forgot-step0', find.byType(ForgotPasswordScreen));
  });

  testWidgets('audit2 forgot password step 1', (tester) async {
    auditSetPhone(tester);
    await tester.pumpWidget(
        auditShell(AuditStore(), const ForgotPasswordScreen()));
    await tester.pump();
    await tester.enterText(find.byType(TextField).first, 'rifat@example.com');
    await tester.tap(find.text('Send reset request'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Reset code from admin'), findsOneWidget);
    expect(find.text('New password'), findsOneWidget);
    await auditGolden(tester, 'forgot-step1', find.byType(ForgotPasswordScreen));
  });

  testWidgets('audit2 onboarding page 1', (tester) async {
    auditSetPhone(tester);
    await tester.pumpWidget(auditShell(
        AuditStore(), const OnboardingScreen(firstRun: false)));
    await tester.pump();
    expect(find.text('Manga, novels & anime — one app'), findsOneWidget);
    expect(find.text('Skip'), findsOneWidget);
    expect(find.text('Next'), findsOneWidget);
    await auditGolden(tester, 'onboarding-p1', find.byType(OnboardingScreen));
  });

  testWidgets('audit2 onboarding last page', (tester) async {
    auditSetPhone(tester);
    await tester.pumpWidget(auditShell(
        AuditStore(), const OnboardingScreen(firstRun: false)));
    await tester.pump();
    for (var i = 0; i < 5; i++) {
      await tester.drag(find.byType(PageView), const Offset(-300, 0));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }
    expect(find.text('Sign in & sync'), findsOneWidget);
    expect(find.text('Start exploring'), findsOneWidget);
    await auditGolden(tester, 'onboarding-p4', find.byType(OnboardingScreen));
  });

  testWidgets('audit2 user profile (all stats)', (tester) async {
    auditSetPhone(tester);
    final service = AuditProfileService(const PublicProfile(
      username: 'alice',
      id: 'u-alice',
      followers: 42,
      following: 7,
      score: 128,
      rank: 3,
    ));
    await tester.pumpWidget(auditShell(
        auditSignedInStore(),
        UserProfileScreen(username: 'alice', profileService: service)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('42'), findsOneWidget);
    expect(find.text('#3'), findsOneWidget);
    expect(find.text('Follow'), findsOneWidget);
    expect(find.text('Message'), findsOneWidget);
    await auditGolden(tester, 'user-profile', find.byType(UserProfileScreen));
  });

  testWidgets('audit2 user profile (followers only)', (tester) async {
    auditSetPhone(tester);
    final service = AuditProfileService(const PublicProfile(
      username: 'bob',
      id: 'u-bob',
      followers: 5,
    ));
    await tester.pumpWidget(auditShell(
        auditSignedInStore(),
        UserProfileScreen(username: 'bob', profileService: service)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Followers'), findsOneWidget);
    expect(find.text('Score'), findsNothing);
    await auditGolden(
        tester, 'user-profile-minimal', find.byType(UserProfileScreen));
  });

  testWidgets('audit2 user profile (own)', (tester) async {
    auditSetPhone(tester);
    final service = AuditProfileService(const PublicProfile(
      username: 'rifat',
      id: 'u-rifat',
      followers: 10,
      following: 4,
    ));
    await tester.pumpWidget(auditShell(
        auditSignedInStore(),
        UserProfileScreen(username: 'rifat', profileService: service)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Follow'), findsNothing);
    expect(find.text('Message'), findsNothing);
    expect(find.text('Settings'), findsOneWidget);
    await auditGolden(tester, 'user-profile-own', find.byType(UserProfileScreen));
  });
}
