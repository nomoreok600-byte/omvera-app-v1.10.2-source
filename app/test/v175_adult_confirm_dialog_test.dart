// v1.7.5 — the ONE shared 18+ confirm dialog.
//
// Before v1.7.5 there were two different 18+ confirms: the mode-switch
// dialogs (MainShell pill + Home switch) and the profile/Settings ones.
// These tests prove the shared dialog (adult_confirm_dialog.dart) is
// what appears at the You and Settings entry points too, that it
// matches the profile design (title / text / buttons), and that the
// adult switch still requires the confirm (Cancel / dismiss = no flip).
// The Home entry point is covered by the updated v152/v174 tests,
// which now expect the same dialog copy there.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus_platform_interface/wakelock_plus_platform_interface.dart';
import 'package:xcomix/adult_confirm_dialog.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/downloads.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/settings.dart';
import 'package:xcomix/screens/you.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

class _FakeWakelock extends WakelockPlusPlatformInterface {
  @override
  Future<void> toggle({required bool enable}) async {}

  @override
  Future<bool> get enabled async => false;
}

class _FakePathProvider extends PathProviderPlatform {
  _FakePathProvider(this.docsPath);

  final String docsPath;

  @override
  Future<String?> getApplicationDocumentsPath() async => docsPath;

  @override
  Future<String?> getTemporaryPath() async => docsPath;
}

/// Signed-in store with an empty catalog (v149 pattern): the You
/// screen only shows its Content-mode tile when signed in (the guest
/// view has no mode switch), and switching modes warms nothing, so
/// no network is touched when the confirm is accepted. Mode is kept
/// in memory; prefs are never touched.
class _V175Store extends AppStore {
  _V175Store() : _fake = CatalogService(safeSources: [], adultSources: []);

  final CatalogService _fake;
  bool _adult = false;

  @override
  CatalogService get catalog => _fake;

  @override
  bool get loggedIn => true;

  @override
  Map<String, dynamic>? get user =>
      {'username': 'rifat', 'email': 'rifat@example.com'};

  @override
  bool get adult => _adult;

  @override
  ContentMode get mode => _adult ? ContentMode.adult : ContentMode.safe;

  @override
  Future<void> setMode(ContentMode m) async {
    _adult = m == ContentMode.adult;
    notifyListeners();
  }

  @override
  List<Manga> guestBookmarkMangas() => <Manga>[];

  @override
  List<({Manga manga, String chapterId})> continueReading() =>
      <({Manga manga, String chapterId})>[];

  @override
  Future<List<LibraryEntry>> serverLibrary() async => [];

  @override
  Future<List<HistoryEntry>> serverHistory() async => [];

  @override
  void noteLoadFailed() {}
}

/// Bare button that asks the shared dialog and shows the answer.
/// Stateful so the answer text rebuilds when the dialog returns.
class _DialogHarness extends StatefulWidget {
  const _DialogHarness();

  @override
  State<_DialogHarness> createState() => _DialogHarnessState();
}

class _DialogHarnessState extends State<_DialogHarness> {
  var _answer = 'unasked';

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Column(
        children: [
          TextButton(
            onPressed: () async {
              final ok = await showAdultConfirmDialog(context);
              if (!mounted) return;
              setState(() => _answer = ok ? 'confirmed' : 'declined');
            },
            child: const Text('Ask'),
          ),
          Text('answer: $_answer'),
        ],
      ),
    );
  }
}

void main() {
  late Directory tmpDocs;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null,
    );
    WakelockPlusPlatformInterface.instance = _FakeWakelock();
    tmpDocs = await Directory.systemTemp.createTemp('xcomix-v175-dialog-');
    PathProviderPlatform.instance = _FakePathProvider(tmpDocs.path);
    await DownloadManager.instance.init();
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
  });

  /// Pumps the bare dialog harness (stateful, so the answer text
  /// rebuilds when the dialog returns).
  Future<void> pumpDialogHarness(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: XcomixTheme.themeFor(false),
        home: const _DialogHarness(),
      ),
    );
    await tester.pump();
  }

  /// Bounded pumps (You/Settings have repeating shimmer/glow
  /// animations, so pumpAndSettle never returns).
  Future<void> pumpFrames(WidgetTester tester, {int frames = 6}) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 300));
    }
  }

  Future<void> pumpYou(WidgetTester tester, AppStore store) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: Material(
          child: MaterialApp(
            theme: XcomixTheme.themeFor(false),
            home: const Scaffold(body: YouScreen()),
          ),
        ),
      ),
    );
    await pumpFrames(tester);
  }

  Future<void> pumpSettings(WidgetTester tester, AppStore store) async {
    tester.view.physicalSize = const Size(390 * 3, 3000 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: const SettingsScreen(),
        ),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 300));
      if (find.text('0 B').evaluate().isNotEmpty) break;
    }
  }

  group('shared 18+ dialog', () {
    testWidgets('shows the profile design: title, text, two buttons',
        (tester) async {
      await pumpDialogHarness(tester);
      await tester.tap(find.text('Ask'));
      await pumpFrames(tester);
      expect(find.text('Enable 18+ content?'), findsOneWidget);
      expect(
          find.text(
              'This will show adult titles. Please confirm you are 18 or older.'),
          findsOneWidget);
      expect(find.text('Cancel'), findsOneWidget);
      expect(find.text("I'm 18+"), findsOneWidget);
      // The old mode-switch dialog's copy is gone.
      expect(find.text('Turn on 18+ mode?'), findsNothing);
      expect(find.text('I am 18+'), findsNothing);
    });

    testWidgets('confirm returns true', (tester) async {
      await pumpDialogHarness(tester);
      await tester.tap(find.text('Ask'));
      await pumpFrames(tester);
      await tester.tap(find.text("I'm 18+"));
      await pumpFrames(tester);
      expect(find.text('answer: confirmed'), findsOneWidget);
    });

    testWidgets('Cancel returns false', (tester) async {
      await pumpDialogHarness(tester);
      await tester.tap(find.text('Ask'));
      await pumpFrames(tester);
      await tester.tap(find.text('Cancel'));
      await pumpFrames(tester);
      expect(find.text('answer: declined'), findsOneWidget);
    });

    testWidgets('barrier dismiss returns false', (tester) async {
      await pumpDialogHarness(tester);
      await tester.tap(find.text('Ask'));
      await pumpFrames(tester);
      await tester.tapAt(const Offset(20, 20));
      await pumpFrames(tester);
      expect(find.text('answer: declined'), findsOneWidget);
    });
  });

  group('same dialog at every entry point', () {
    testWidgets('You Content-mode switch shows the shared dialog',
        (tester) async {
      final store = _V175Store();
      await pumpYou(tester, store);
      expect(store.adult, isFalse);
      // The signed-in You screen is a lazy ListView: scroll the tile
      // into view so it (and its Switch) is built.
      await tester.scrollUntilVisible(find.text('Content mode'), 200);
      await pumpFrames(tester);
      // The Switch is the ListTile's trailing, next to the title.
      final modeSwitch = find.descendant(
        of: find.ancestor(
          of: find.text('Content mode'),
          matching: find.byType(ListTile),
        ),
        matching: find.byType(Switch),
      );
      expect(modeSwitch, findsOneWidget);
      await tester.tap(modeSwitch);
      await pumpFrames(tester);
      // The shared dialog — not the old mode-switch one.
      expect(find.text('Enable 18+ content?'), findsOneWidget);
      expect(find.text('Turn on 18+ mode?'), findsNothing);
      expect(store.adult, isFalse,
          reason: 'mode must not flip before confirming');
      await tester.tap(find.text("I'm 18+"));
      await pumpFrames(tester);
      expect(store.adult, isTrue,
          reason: 'confirming must switch to adult');
    });

    testWidgets('You switch Cancel leaves safe mode', (tester) async {
      final store = _V175Store();
      await pumpYou(tester, store);
      await tester.scrollUntilVisible(find.text('Content mode'), 200);
      await pumpFrames(tester);
      await tester.tap(find.descendant(
        of: find.ancestor(
          of: find.text('Content mode'),
          matching: find.byType(ListTile),
        ),
        matching: find.byType(Switch),
      ));
      await pumpFrames(tester);
      await tester.tap(find.text('Cancel'));
      await pumpFrames(tester);
      expect(store.adult, isFalse);
    });

    testWidgets('Settings 18+ switch shows the shared dialog',
        (tester) async {
      final store = _V175Store();
      await pumpSettings(tester, store);
      expect(store.adult, isFalse);
      await tester.scrollUntilVisible(find.text('18+ content'), 200);
      await pumpFrames(tester);
      final modeSwitch = find.descendant(
        of: find.ancestor(
          of: find.text('18+ content'),
          matching: find.byType(ListTile),
        ),
        matching: find.byType(Switch),
      );
      expect(modeSwitch, findsOneWidget);
      await tester.tap(modeSwitch);
      await pumpFrames(tester);
      expect(find.text('Enable 18+ content?'), findsOneWidget);
      expect(find.text('Turn on 18+ mode?'), findsNothing);
      expect(store.adult, isFalse);
      await tester.tap(find.text("I'm 18+"));
      await pumpFrames(tester);
      expect(store.adult, isTrue);
    });
  });
}
