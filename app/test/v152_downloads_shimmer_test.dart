// Fix Agent C — XCOMIX v1.5.2: Downloads shimmer bound (C2).
//
// OWN FILE ON PURPOSE: the DownloadManager is a process-global
// singleton with a cached init future, and an init() started inside
// the widget-test fake-async zone NEVER completes (its file IO stalls
// there — see test/audit_part2_harness.dart, initDownloadsForTest).
// If this test shared a file with any test that inits the manager in
// the real zone, the manager would already be initialised and this
// test would pass vacuously. Alone in its own process, the stall is
// real: pre-fix the tab shimmers forever; post-fix (10 s bound in
// DownloadsScreen.initState) it shows the empty state.
//
// Run with: flutter test test/v152_downloads_shimmer_test.dart
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/fx.dart';
import 'package:xcomix/screens/downloads.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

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
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null,
    );
    final tmpDocs =
        await Directory.systemTemp.createTemp('xcomix-v152-shimmer-');
    PathProviderPlatform.instance = _FakePathProvider(tmpDocs.path);
  });

  testWidgets('C2: a stalled download-index read must not strand the '
      'Downloads tab on shimmer forever', (tester) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    // No runAsync init here on purpose: inside the fake-async zone
    // the manager's file IO never completes, which is exactly the
    // stall this test reproduces.
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: AppStore(),
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: const Scaffold(body: DownloadsScreen()),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(ShimmerBox), findsWidgets,
        reason: 'shimmer while the index loads');
    // Past the 10 s bound the tab must show its content (here the
    // empty state — the index never landed) instead of shimmering.
    await tester.pump(const Duration(seconds: 16));
    expect(find.byType(ShimmerBox), findsNothing,
        reason: 'the shimmer is bounded: after the timeout the tab '
            'shows the list/empty state, and the manager notifies '
            'when its init eventually lands');
    expect(find.textContaining('No downloads yet.'), findsOneWidget);
  });
}
