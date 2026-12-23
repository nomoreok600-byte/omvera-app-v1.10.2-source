import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/screens/onboarding.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

void main() {
  testWidgets('guide covers all five sections, skip/next/back', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final store = AppStore();
    await tester.runAsync(() => store.init());
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: const OnboardingScreen(firstRun: false),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Omvera — Every story. One app.'), findsOneWidget);
    expect(find.text('1 of 8'), findsOneWidget);
    expect(find.text('Drama'), findsOneWidget);
    expect(find.text('Skip'), findsOneWidget);

    const titles = [
      'One switch changes everything',
      'Watch: Anime, Movies & Drama',
      'Read: Manga & Novels',
      'One search for everything',
      'Your library, your way',
      'Downloads & notifications',
      'Guest or account — your choice',
    ];
    for (final title in titles) {
      await tester.tap(find.text('Next'));
      for (var i=0;i<10;i++) { await tester.pump(const Duration(milliseconds: 100)); }
      expect(find.text(title), findsOneWidget, reason: title);
    }
    expect(find.text('8 of 8'), findsOneWidget);
    expect(find.text('Start exploring'), findsOneWidget);
    expect(find.text('Back'), findsOneWidget);
    await tester.tap(find.text('Back'));
    for (var i=0;i<10;i++) { await tester.pump(const Duration(milliseconds: 100)); }
    expect(find.text('Downloads & notifications'), findsOneWidget);
  });

  test('guide version bumped so existing users see whats-new', () async {
    SharedPreferences.setMockInitialValues({'xcomix_onboarding_seen': '194'});
    final store = AppStore();
    await store.init();
    expect(AppStore.onboardingGuideVersion, '1100');
    expect(store.onboardingSeen, isFalse);
    expect(store.onboardingWhatsNew, isTrue);
  });
}
