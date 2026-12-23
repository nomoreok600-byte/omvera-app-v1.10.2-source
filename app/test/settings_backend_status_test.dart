/// Issue 5 (v1.4.5): Settings must not show a Backend status tile.
///
/// The old Settings screen showed a 'Backend status' tile in the About
/// section (subtitle 'Checking…' while the /api/health check ran, then
/// 'Online' / 'Unreachable'). The tile — and the Settings-side health
/// check that fed it — are removed; everything else in Settings stays.
///
/// This test FAILS on the old code ('Backend status' and 'Checking…'
/// are rendered) and PASSES once the tile is gone.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/screens/settings.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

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
  });

  testWidgets('settings has no Backend status tile', (tester) async {
    // Tall viewport so the whole (long) Settings list builds: a
    // ListView only builds visible children, and the lower sections
    // would otherwise never appear in the tree.
    tester.view.physicalSize = const Size(390 * 3, 3600 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final store = AppStore();
    await store.init();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });

    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: const SettingsScreen(),
        ),
      ),
    );
    // Let _load finish (storage size + version). The tile assertions
    // below hold from the first frame on the old code too, but waiting
    // proves the tile does not appear once loading resolves either.
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 300));
      if (find.text('0 B').evaluate().isNotEmpty) break;
    }

    // The removed tile and its transient state must be gone entirely.
    expect(find.text('Backend status'), findsNothing);
    expect(find.text('Checking…'), findsNothing);
    expect(find.text('Unreachable'), findsNothing);
    expect(find.text('Online'), findsNothing);

    // The rest of Settings still renders.
    expect(find.text('Settings'), findsOneWidget);
    expect(find.text('Default reading mode'), findsOneWidget);
    expect(find.text('Download quality'), findsOneWidget);
    expect(find.text('Storage used'), findsOneWidget);
    expect(find.text('Clear downloads'), findsOneWidget);
    expect(find.text('Clear image cache'), findsOneWidget);
    expect(find.text('18+ content'), findsOneWidget);
    expect(find.text('Not signed in'), findsOneWidget);
    expect(find.text('Report a bug / Request a feature'), findsOneWidget);
    expect(find.text('Omvera'), findsOneWidget);
    expect(find.text('Website'), findsOneWidget);
    expect(find.text('View welcome guide'), findsOneWidget);
    expect(find.text('Sign in / Register'), findsOneWidget);

    // Let any in-flight DNS probe from init's connectivity check
    // finish, then dispose the store so its view-event flush timer
    // does not fail teardown with a pending timer.
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(seconds: 2));
    });
    await tester.pump(const Duration(seconds: 6));
    store.dispose();
  }, timeout: const Timeout(Duration(minutes: 2)));
}
