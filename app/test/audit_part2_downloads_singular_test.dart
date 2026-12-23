// Audit Part 2 regression: Downloads singular plurals (v1.4.7 audit).
//
// "1 chapter" / "1 page" — before the fix the series card read
// "1 chapters" and a one-page chapter read "1 pages".
// (AUDIT-PART2.md, defect D4.)
//
// Own file/process on purpose: DownloadManager caches its init future,
// so a seeded state cannot share a process with the empty state
// (audit_part2_fixes_test.dart) or the populated state
// (audit_part2_shots_test.dart).
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/downloads.dart';
import 'package:xcomix/screens/downloads.dart';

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

    tmpDocs = await Directory.systemTemp.createTemp('xcomix-audit2-sing-');
    PathProviderPlatform.instance = AuditPathProvider(tmpDocs.path);
    HttpOverrides.global = AuditHttpOverrides();

    // ONE series, ONE chapter, ONE page.
    await seedDownloads(tmpDocs.path, [
      DownloadedChapter(
        mangaId: 'm-solo',
        mangaTitle: 'Solo Leveling',
        mangaSlug: 'solo-leveling',
        coverUrl: '',
        chapterId: 'ch-1',
        chapterNumber: '1',
        chapterTitle: 'Chapter One',
        bytes: 12 * 1024 * 1024,
        downloadedAt: DateTime.now(),
        pageCount: 1,
        mangaSource: 'katana',
        mangaSourceUrl: 'https://example.invalid/manga/solo-leveling',
      ),
    ]);
  });

  tearDownAll(() {
    HttpOverrides.global = null;
  });

  testWidgets('audit2-fix downloads: singular chapter and page',
      (tester) async {
    auditSetPhone(tester);
    await initDownloadsForTest(tester);
    await tester.pumpWidget(
        auditShell(AuditStore(), const Scaffold(body: DownloadsScreen())));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Solo Leveling'), findsOneWidget);
    // Storage summary and series card: singular, never "1 chapters".
    expect(find.text('1 series · 1 chapter downloaded'), findsOneWidget);
    expect(find.text('1 chapter downloaded · 12.0 MB'), findsOneWidget);
    expect(find.text('1 chapters'), findsNothing);

    await tester.tap(find.byTooltip('Show chapters'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Chapter One'), findsOneWidget);
    expect(find.textContaining('1 page'), findsOneWidget);
    expect(find.textContaining('1 pages'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
