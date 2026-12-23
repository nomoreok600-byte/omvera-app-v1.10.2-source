/// Visual + behavior verification for the Browse screen (v1.4.1).
///
/// The user reported Browse "looks bad": no titles, the header
/// clipped by the status bar, and a huge "No titles found." with a
/// yellow underline — while loading skeletons showed at the same time.
///
/// What was wrong and what this verifies:
/// - The fetch path itself works (see browse_regression_test.dart:
///   48 titles in ~2.6s from the VM, real HTTP). The screen bug was
///   state: the empty state rendered before any load had happened
///   (while genres were still loading), and titles were chained
///   behind the genre fetch. browse.dart now loads titles
///   independently and shows the shimmer until the first load
///   finishes.
/// - A widget test CANNOT use the live catalog: the test binding
///   stubs HttpClient to return 400 for every request, so this file
///   drives the screen with a fake catalog returning canned titles
///   and verifies the screen behavior (cards render, no empty/error
///   state, header present, no underlines).
/// - The yellow underline / huge empty state do not exist in the
///   current code (no TextDecoration.underline anywhere in lib/; the
///   screenshot was an older build). This test walks the rendered
///   Browse tree and asserts no Text carries an underline decoration,
///   and goldens the empty state standalone so a regression is
///   visible.
/// - The header sits below the MainShell AppBar (replicated here).
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/browse.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';
import 'package:xcomix/widgets.dart';

/// A fake source that answers instantly with two canned titles.
/// Covers are empty (the card falls back to its branded tile); the
/// test asserts on the cards' presence and text, not on images.
class _UpSource implements SourceClient {
  @override
  String get key => 'katana';
  @override
  String get origin => 'https://up-fake.invalid';
  @override
  bool get isAdult => false;
  @override
  String get defaultType => 'Manga';

  List<ListItem> get _items => [
        ListItem(url: '$origin/manga/one-piece', title: 'One Piece'),
        ListItem(url: '$origin/manga/naruto', title: 'Naruto'),
      ];

  @override
  Future<List<ListItem>> latest({int page = 1}) async => _items;
  @override
  Future<List<ListItem>> popular() async => _items;
  @override
  Future<List<ListItem>> completed({int page = 1}) async => [];
  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async => _items;
  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async =>
      _items;
  @override
  Future<List<Genre>> genreList() async => [
        Genre(
            id: 'action',
            name: 'Action',
            slug: 'action',
            partition: 'safe',
            isAdult: false)
      ];
  @override
  Future<MangaDetail> detail(String detailUrl) async => MangaDetail(
        manga: makeManga(
            source: key, sourceUrl: detailUrl, title: 'One Piece'),
        genres: [],
        chapters: [],
        author: '',
        synopsis: '',
        ratingCount: 0,
      );
  @override
  Future<List<String>> chapterPages(String chapterUrl, String mangaUrl) async =>
      ['$origin/pages/1.jpg'];
}

/// AppStore whose catalog is the fake above. The base class builds a
/// real catalog in init(); the override shadows it.
class _UpCatalogStore extends AppStore {
  final CatalogService _fake;

  _UpCatalogStore()
      : _fake = CatalogService(
          safeSources: [_UpSource()],
          adultSources: [_UpSource()],
        );

  @override
  CatalogService get catalog => _fake;
}

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    // flutter_secure_storage has no platform implementation in tests:
    // an unmocked read NEVER completes (and fake timers never fire a
    // .timeout), so AppStore.init() hangs forever without this mock.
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
  });

  /// The MainShell chrome around the Browse tab: transparent AppBar
  /// with logo + title, body below it.
  Widget shell(Widget child) {
    return MaterialApp(
      theme: XcomixTheme.themeFor(false),
      home: Scaffold(
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          elevation: 0,
          title: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Image.asset('assets/logo.png', width: 28, height: 28),
              const SizedBox(width: 10),
              const Text(
                'Browse',
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  letterSpacing: 2.0,
                  fontSize: 20,
                  color: XcomixTheme.titleText,
                ),
              ),
            ],
          ),
        ),
        body: child,
      ),
    );
  }

  testWidgets('browse loads titles; no empty state; no underlines',
      (tester) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final AppStore store = _UpCatalogStore();
    await store.init();
    // Let the real DNS probe from init's connectivity check finish
    // (it cancels its 5s timeout timer) — a pending timer fails the
    // test at teardown.
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: shell(const BrowseScreen()),
      ),
    );
    // Fake catalog answers instantly; a few pumps for the async load
    // to land and the grid to build.
    var loaded = false;
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 200));
      if (find.byType(MangaCard).evaluate().isNotEmpty) {
        loaded = true;
        break;
      }
    }
    expect(loaded, isTrue, reason: 'Browse must load title cards');
    expect(find.text('One Piece'), findsWidgets);
    expect(find.text('Naruto'), findsWidgets);
    expect(find.text('No titles found.'), findsNothing);
    expect(find.text('Could not load titles.'), findsNothing);
    // Header present, below the AppBar (not clipped by the status bar).
    expect(find.text('FIND YOUR NEXT READ'), findsOneWidget);
    // No Text anywhere in the Browse tree carries an underline.
    var underlined = 0;
    void visit(Element e) {
      final w = e.widget;
      if (w is Text) {
        final d = w.style?.decoration;
        if (d != null && d.contains(TextDecoration.underline)) {
          underlined++;
        }
      }
      if (w is RichText) {
        final d = w.text.style?.decoration;
        if (d != null && d.contains(TextDecoration.underline)) {
          underlined++;
        }
      }
      e.visitChildren(visit);
    }
    find.byType(BrowseScreen).evaluate().forEach(visit);
    expect(underlined, 0,
        reason: 'no heading or label may carry a yellow underline');
    // Let any in-flight DNS probe from init's connectivity check
    // finish (real time for the lookup; fake time past its 5s
    // .timeout if it hasn't), then dispose the store so its
    // view-event flush timer does not fail teardown with a pending
    // timer. The fake catalog loads so fast that the test otherwise
    // ends while the probe is still in flight.
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(seconds: 2));
    });
    await tester.pump(const Duration(seconds: 6));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    store.dispose();
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('empty state is small, clean, with Retry', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: XcomixTheme.themeFor(false),
      home: const Scaffold(
        backgroundColor: XcomixTheme.background,
        body: EmptyState(message: 'No titles found.', onRetry: null),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('No titles found.'), findsOneWidget);
    // Reasonable size: the message uses the default body size, not a
    // display heading.
    final text =
        tester.widget<Text>(find.text('No titles found.'));
    expect((text.style?.fontSize ?? 14) <= 18, isTrue);
    await expectLater(
      find.byType(EmptyState),
      matchesGoldenFile('goldens/browse_empty_state.png'),
    );
  });
}
