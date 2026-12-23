// v1.8.6: Library redesign — persistent user-info header on every
// tab, its four buttons ARE the tab switchers (+ Mode switch),
// duplicate tab pills and Continue Reading slider removed, History
// tab restyled with resume rows + remove-from-history. Also covers
// the Home one-Trending rule indirectly via v185 tests; here the
// focus is Library Safe + Adult renders.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus_platform_interface/wakelock_plus_platform_interface.dart';
import 'package:xcomix/downloads.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/downloads.dart';
import 'package:xcomix/screens/library.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

class _FakePathProvider extends PathProviderPlatform {
  _FakePathProvider(this.docsPath);
  final String docsPath;
  @override
  Future<String?> getApplicationDocumentsPath() async => docsPath;
  @override
  Future<String?> getTemporaryPath() async => docsPath;
}

class _FakeWakelock extends WakelockPlusPlatformInterface {
  @override
  Future<void> toggle({required bool enable}) async {}
  @override
  Future<bool> get enabled async => false;
}

Manga _manga(String slug, String title, {bool adult = false}) => Manga(
      id: '${adult ? 'buddy' : 'katana'}--$slug',
      slug: slug,
      title: title,
      coverUrl: '',
      status: 'Ongoing',
      type: adult ? 'Gallery' : 'Manga',
      isAdult: adult,
      latestChapter: '12',
      genres: const ['Romance'],
    );

void main() {
  late Directory tmpDocs;

  setUpAll(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null,
    );
    WakelockPlusPlatformInterface.instance = _FakeWakelock();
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
    tmpDocs = await Directory.systemTemp.createTemp('xcomix-v186-test-');
    PathProviderPlatform.instance = _FakePathProvider(tmpDocs.path);
  });

  void phone(WidgetTester tester) {
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Future<AppStore> pumpLibrary(WidgetTester tester,
      {required bool adult}) async {
    phone(tester);
    SharedPreferences.setMockInitialValues({});
    final store = AppStore();
    await store.init();
    if (adult) await store.setMode(ContentMode.adult);
    final titles = [
      _manga('alpha', adult ? 'Adult Alpha' : 'Safe Alpha', adult: adult),
      _manga('beta', adult ? 'Adult Beta' : 'Safe Beta', adult: adult),
      _manga('gamma', adult ? 'Adult Gamma' : 'Safe Gamma', adult: adult),
    ];
    for (final m in titles) {
      await store.toggleGuestBookmark(m);
    }
    await store.recordContinue(
        titles[0], 'https://fake.invalid/${titles[0].slug}/chapter-7');
    await store.recordContinue(
        titles[1], 'https://fake.invalid/${titles[1].slug}/chapter-3');
    await tester.runAsync(() async {
      await DownloadManager.instance.init();
    });
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(adult),
          home: Scaffold(body: LibraryScreen(onGoBrowse: () {})),
        ),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    return store;
  }

  Future<void> settle(WidgetTester tester, AppStore store) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(seconds: 1));
    });
    await tester.pump(const Duration(seconds: 5));
    store.dispose();
  }

  Finder tab(String label) => find.byKey(ValueKey('library-tab-$label'));

  for (final adult in [false, true]) {
    final mode = adult ? 'adult' : 'safe';
    testWidgets('library $mode: header buttons switch tabs, no duplicates',
        (tester) async {
      final store = await pumpLibrary(tester, adult: adult);
      // Tab choice persists across remounts by design; start on
      // Bookmarks explicitly.
      await tester.tap(tab('Bookmarks'));
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      // Header present, counts live, no pills, no slider.
      for (final label in ['Bookmarks', 'History', 'Downloads', 'Mode']) {
        expect(tab(label), findsOneWidget, reason: '$label button');
      }
      expect(find.textContaining('Bookmarks ('), findsNothing);
      expect(find.text('Continue Reading'), findsNothing);
      expect(
        find.descendant(of: tab('Bookmarks'), matching: find.text('3')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: tab('History'), matching: find.text('2')),
        findsOneWidget,
      );
      expect(
        find.descendant(
            of: tab('Mode'), matching: find.text(adult ? '18+' : 'Safe')),
        findsOneWidget,
      );
      // Selected state: Bookmarks highlighted (accent border 1.6),
      // History muted.
      BoxDecoration deco(String label) => tester
          .widget<AnimatedContainer>(find.descendant(
              of: tab(label), matching: find.byType(AnimatedContainer)))
          .decoration! as BoxDecoration;
      expect((deco('Bookmarks').border! as Border).top.width, 1.6);
      expect((deco('History').border! as Border).top.width, 1.0);
      await expectLater(
        find.byType(LibraryScreen),
        matchesGoldenFile('goldens/v186_library_${mode}_bookmarks.png'),
      );

      // History tab: restyled resume rows.
      await tester.tap(tab('History'));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      expect((deco('History').border! as Border).top.width, 1.6);
      expect(find.text('Recently read'), findsOneWidget);
      expect(find.textContaining('LAST READ CH.'), findsWidgets);
      expect(find.byIcon(Icons.play_arrow), findsWidgets);
      expect(find.byIcon(Icons.delete_outline), findsWidgets);
      await expectLater(
        find.byType(LibraryScreen),
        matchesGoldenFile('goldens/v186_library_${mode}_history.png'),
      );

      // Downloads tab: header card still visible.
      await tester.tap(tab('Downloads'));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      expect(find.byType(DownloadsScreen), findsOneWidget);
      expect(tab('Bookmarks'), findsOneWidget);
      expect((deco('Downloads').border! as Border).top.width, 1.6);
      await expectLater(
        find.byType(LibraryScreen),
        matchesGoldenFile('goldens/v186_library_${mode}_downloads.png'),
      );
      await settle(tester, store);
    });
  }

  testWidgets('history remove: trash removes row and count updates',
      (tester) async {
    final store = await pumpLibrary(tester, adult: false);
    await tester.tap(tab('History'));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(find.text('Safe Alpha'), findsOneWidget);
    // First row is the most recent (Beta recorded last) — remove it.
    await tester.tap(find.byIcon(Icons.delete_outline).first);
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(find.text('Safe Beta'), findsNothing);
    expect(find.text('Safe Alpha'), findsOneWidget);
    expect(
      find.descendant(of: tab('History'), matching: find.text('1')),
      findsOneWidget,
    );
    await settle(tester, store);
  });

  testWidgets('mode button: safe tap opens 18+ confirm, cancel keeps safe',
      (tester) async {
    final store = await pumpLibrary(tester, adult: false);
    await tester.tap(tab('Mode'));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    // The one shared 18+ confirm dialog.
    expect(find.textContaining('18'), findsWidgets);
    expect(store.adult, isFalse);
    // Dismiss via barrier tap.
    await tester.tapAt(const Offset(20, 20));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(store.adult, isFalse);
    expect(tab('Bookmarks'), findsOneWidget);
    await settle(tester, store);
  });
}
