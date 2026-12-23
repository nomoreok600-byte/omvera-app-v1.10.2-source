// v1.7.8 downloads empty state renders (Safe + Adult accents).
// Separate file from v178_downloads_ui_test.dart because
// DownloadManager caches its init: an empty index must be seeded
// (i.e. nothing seeded) before the first DownloadsScreen pumps.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/screens/downloads.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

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

    tmpDocs = await Directory.systemTemp.createTemp('xcomix-v178-empty-');
    PathProviderPlatform.instance = AuditPathProvider(tmpDocs.path);
    HttpOverrides.global = AuditHttpOverrides();
  });

  tearDownAll(() {
    HttpOverrides.global = null;
  });

  Future<void> pumpEmpty(WidgetTester tester, {required bool adult}) async {
    auditSetPhone(tester);
    await initDownloadsForTest(tester);
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: AuditStore(adult: adult),
        child: MaterialApp(
          theme: XcomixTheme.themeFor(adult),
          home: const Scaffold(body: DownloadsScreen()),
        ),
      ),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  testWidgets('v178 downloads empty — safe', (tester) async {
    await pumpEmpty(tester, adult: false);
    expect(find.textContaining('No downloads yet'), findsOneWidget);
    expect(find.text('Browse titles'), findsOneWidget);
    await auditSettleFrames(tester);
    await expectLater(find.byType(DownloadsScreen),
        matchesGoldenFile('goldens/v178/downloads-empty-safe.png'));
  });

  testWidgets('v178 downloads empty — adult', (tester) async {
    await pumpEmpty(tester, adult: true);
    expect(find.textContaining('No downloads yet'), findsOneWidget);
    await auditSettleFrames(tester);
    await expectLater(find.byType(DownloadsScreen),
        matchesGoldenFile('goldens/v178/downloads-empty-adult.png'));
  });
}
