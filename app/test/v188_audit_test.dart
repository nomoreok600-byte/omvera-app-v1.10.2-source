// v1.8.8 systematic bug + UI audit regressions + renders.
// Splash timing, auth password toggle, empty-state icons,
// unavailable-composer hiding, identity labels, downloads skeleton.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/fx.dart';
import 'package:xcomix/screens/downloads.dart';
import 'package:xcomix/screens/library.dart';
import 'package:xcomix/screens/search.dart';
import 'package:xcomix/screens/splash.dart';
import 'package:xcomix/splash_gate.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';
import 'package:xcomix/widgets.dart';

import 'audit_part2_harness.dart';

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
    final tmpDocs = await Directory.systemTemp.createTemp('v188-docs');
    PathProviderPlatform.instance = AuditPathProvider(tmpDocs.path);
  });
  tearDownAll(() => HttpOverrides.global = null);

  Widget shell(AppStore store, Widget home, {bool adult = false}) {
    return ChangeNotifierProvider<AppStore>.value(
      value: store,
      child: MaterialApp(
        theme: XcomixTheme.themeFor(adult),
        home: AuroraBackground(child: home),
      ),
    );
  }

  test('splash minimum covers the full 1.5s logo animation + hold', () {
    expect(SplashGate.minStay.inMilliseconds, greaterThanOrEqualTo(2100));
    expect(SplashGate.cap.inMilliseconds,
        greaterThan(SplashGate.minStay.inMilliseconds));
    expect(SplashGate.cap.inMilliseconds, lessThanOrEqualTo(5000));
  });

  testWidgets('auth password visibility toggle works', (tester) async {
    auditSetPhone(tester);
    await tester.pumpWidget(shell(AuditStore(), const Scaffold(body: AuthForm())));
    await tester.pump(const Duration(milliseconds: 1700));
    final field = find.widgetWithText(TextField, 'Password');
    expect(field, findsOneWidget);
    expect(tester.widget<TextField>(field).obscureText, isTrue);
    await tester.tap(find.byTooltip('Show password'));
    await tester.pump();
    expect(tester.widget<TextField>(field).obscureText, isFalse);
    // Register subtitle is register-appropriate.
    await tester.tap(find.text('No account? Register'));
    await auditSettleFrames(tester, frames: 3);
    expect(find.text('Sync bookmarks and history across devices.'),
        findsOneWidget);
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile('goldens/v188_auth_register.png'));
  });

  testWidgets('empty state uses context icon, not inbox for all',
      (tester) async {
    auditSetPhone(tester);
    await tester.pumpWidget(shell(
        AuditStore(),
        const Scaffold(
            body: EmptyState(
                icon: Icons.search, message: 'Type to search.'))));
    await tester.pump();
    expect(find.byIcon(Icons.search), findsOneWidget);
    expect(find.byIcon(Icons.inbox_outlined), findsNothing);
  });

  testWidgets('search empty state shows search icon (safe+adult shots)',
      (tester) async {
    for (final adult in [false, true]) {
      auditSetPhone(tester);
      await tester.pumpWidget(shell(
          AuditStore(adult: adult), const SearchScreen(),
          adult: adult));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byIcon(Icons.search), findsWidgets);
      await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile(
              'goldens/v188_search_empty_${adult ? 'adult' : 'safe'}.png'));
    }
  });

  testWidgets('library signed-in without user record is not "Guest"',
      (tester) async {
    auditSetPhone(tester);
    await tester.pumpWidget(shell(
        AuditStore(signedIn: true), const LibraryScreen()));
    await auditSettleFrames(tester);
    expect(find.text('Guest'), findsNothing);
    expect(find.text('Your library'), findsOneWidget);
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile('goldens/v188_library_signedin_nouser.png'));
  });

  testWidgets('downloads loading skeleton is structured rows',
      (tester) async {
    auditSetPhone(tester);
    await tester.pumpWidget(
        shell(AuditStore(), const Scaffold(body: DownloadsScreen())));
    await tester.pump();
    // Cover-thumb sized shimmer boxes exist (52 wide), not only slabs.
    final boxes = tester
        .widgetList<ShimmerBox>(find.byType(ShimmerBox))
        .where((b) => b.width == 52)
        .length;
    expect(boxes, greaterThanOrEqualTo(3));
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile('goldens/v188_downloads_loading.png'));
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('splash settled render safe+adult', (tester) async {
    for (final adult in [false, true]) {
      auditSetPhone(tester);
      await tester.pumpWidget(MaterialApp(
        theme: XcomixTheme.themeFor(adult),
        home: SplashScreen(adult: adult),
      ));
      await tester.pump(const Duration(milliseconds: 1700));
      await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile(
              'goldens/v188_splash_settled_${adult ? 'adult' : 'safe'}.png'));
    }
  });
}
