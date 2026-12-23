// v1.8.5 organization pass: render the screens the audit harnesses
// do not cover in Adult mode (plus Social/Splash/Auth/comments) at
// phone width for visual inspection. Goldens under goldens/v185org/.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/comments.dart';
import 'package:xcomix/fx.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/community.dart';
import 'package:xcomix/screens/feedback.dart';
import 'package:xcomix/screens/forgot_password.dart';
import 'package:xcomix/screens/leaderboard.dart';
import 'package:xcomix/screens/messages.dart';
import 'package:xcomix/screens/notifications.dart';
import 'package:xcomix/screens/onboarding.dart';
import 'package:xcomix/screens/search.dart';
import 'package:xcomix/screens/settings.dart';
import 'package:xcomix/screens/social.dart';
import 'package:xcomix/screens/splash.dart';
import 'package:xcomix/screens/user_profile.dart';
import 'package:xcomix/screens/you.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';
import 'package:xcomix/widgets.dart';

import 'audit_part2_harness.dart';

class _AdultSearchSource extends AuditSearchSource {
  @override
  String get key => 'adult-search';
  @override
  bool get isAdult => true;
}

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null,
    );
    for (final family in ['Roboto', 'MaterialIcons']) {
      final loader = FontLoader(family);
      final files = family == 'Roboto'
          ? [
              'test/fonts/Roboto-Regular.ttf',
              'test/fonts/Roboto-Medium.ttf',
              'test/fonts/Roboto-Bold.ttf',
            ]
          : ['test/fonts/MaterialIcons-Regular.otf'];
      for (final file in files) {
        final bytes = await File(file).readAsBytes();
        loader.addFont(Future.value(ByteData.view(bytes.buffer)));
      }
      await loader.load();
    }
    HttpOverrides.global = AuditHttpOverrides();
  });

  tearDownAll(() => HttpOverrides.global = null);

  Widget shell(AppStore store, Widget home, {required bool adult}) {
    return ChangeNotifierProvider<AppStore>.value(
      value: store,
      child: MaterialApp(
        theme: XcomixTheme.themeFor(adult),
        home: AuroraBackground(child: home),
      ),
    );
  }

  Future<void> shot(
    WidgetTester tester,
    String name,
    Widget widget, {
    AppStore? store,
    bool adult = true,
    Future<void> Function(WidgetTester)? act,
  }) async {
    auditSetPhone(tester);
    final s = store ??
        AuditStore(
          signedIn: true,
          adult: adult,
          user: const {
            'id': 'me',
            'username': 'rifat',
            'email': 'rifat@example.com',
          },
          bookmarks: [auditBookmark('One Piece')],
          history: [(manga: auditBookmark('One Piece'), chapterId: 'ch-1')],
        );
    await tester.pumpWidget(shell(s, widget, adult: adult));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    if (act != null) await act(tester);
    await auditSettleFrames(tester);
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/v185org/$name.png'),
    );
  }

  testWidgets('org social adult', (tester) async {
    await shot(
      tester,
      'social-adult',
      Scaffold(
        body: SocialScreen(
          showAppBar: false,
          msgUnread: 3,
          fetchPosts: () async => auditPosts(),
          fetchLeaders: () async => auditLeaders(),
        ),
      ),
    );
  });

  testWidgets('org social safe', (tester) async {
    await shot(
      tester,
      'social-safe',
      Scaffold(
        body: SocialScreen(
          showAppBar: false,
          fetchPosts: () async => auditPosts(),
          fetchLeaders: () async => auditLeaders(),
        ),
      ),
      adult: false,
    );
  });

  testWidgets('org splash', (tester) async {
    await shot(tester, 'splash', const SplashScreen(), adult: false);
  });

  testWidgets('org auth adult', (tester) async {
    await shot(
      tester,
      'auth-adult',
      const Scaffold(body: AuthForm()),
    );
  });

  testWidgets('org auth safe', (tester) async {
    await shot(tester, 'auth-safe', const Scaffold(body: AuthForm()),
        adult: false);
  });

  testWidgets('org settings adult', (tester) async {
    await shot(tester, 'settings-adult', const SettingsScreen());
  });

  testWidgets('org you adult signed in', (tester) async {
    await shot(tester, 'you-adult', const Scaffold(body: YouScreen()));
  });

  testWidgets('org you adult signed out', (tester) async {
    await shot(
      tester,
      'you-adult-signed-out',
      const Scaffold(body: YouScreen()),
      store: AuditStore(adult: true),
    );
  });

  testWidgets('org search adult results', (tester) async {
    final store = AuditStore(
      adult: true,
      catalog:
          CatalogService(safeSources: [], adultSources: [_AdultSearchSource()]),
    );
    await shot(tester, 'search-adult', const SearchScreen(), store: store,
        act: (t) async {
      await t.enterText(find.byType(TextField), 'one');
      await t.pump(const Duration(milliseconds: 700));
      await t.pump(const Duration(milliseconds: 300));
    });
  });

  testWidgets('org leaderboard adult', (tester) async {
    await shot(
      tester,
      'leaderboard-adult',
      Scaffold(
        body: LeaderboardScreen(
            showAppBar: false, fetchLeaders: () async => auditLeaders()),
      ),
    );
  });

  testWidgets('org community adult', (tester) async {
    await shot(
      tester,
      'community-adult',
      Scaffold(
        body: CommunityScreen(
            showAppBar: false, fetchPosts: () async => auditPosts()),
      ),
    );
  });

  testWidgets('org notifications adult', (tester) async {
    await shot(tester, 'notifications-adult', const NotificationsScreen());
  });

  testWidgets('org messages adult', (tester) async {
    await shot(tester, 'messages-adult',
        const Scaffold(body: MessagesScreen(showAppBar: false)));
  });

  testWidgets('org feedback adult', (tester) async {
    await shot(tester, 'feedback-adult', const FeedbackScreen());
  });

  testWidgets('org onboarding adult', (tester) async {
    await shot(
        tester, 'onboarding-adult', const OnboardingScreen(firstRun: false));
  });

  testWidgets('org forgot adult', (tester) async {
    await shot(tester, 'forgot-adult', const ForgotPasswordScreen());
  });

  testWidgets('org profile adult', (tester) async {
    final service = AuditProfileService(const PublicProfile(
      username: 'alice',
      id: 'u-alice',
      followers: 42,
      following: 7,
      score: 128,
      rank: 3,
    ));
    await shot(
      tester,
      'profile-adult',
      UserProfileScreen(username: 'alice', profileService: service),
    );
  });

  testWidgets('org chapter comments sheet adult', (tester) async {
    await shot(
      tester,
      'comments-adult',
      const Scaffold(
        body: CommentsWidget(
          mangaId: 'm-one-piece',
          chapterId: 'ch-12',
          chapterLabel: 'Chapter 12',
          inSheet: true,
        ),
      ),
    );
  });

  testWidgets('org chapter comments sheet safe', (tester) async {
    await shot(
      tester,
      'comments-safe',
      const Scaffold(
        body: CommentsWidget(
          mangaId: 'm-one-piece',
          chapterId: 'ch-12',
          chapterLabel: 'Chapter 12',
          inSheet: true,
        ),
      ),
      adult: false,
    );
  });
}
