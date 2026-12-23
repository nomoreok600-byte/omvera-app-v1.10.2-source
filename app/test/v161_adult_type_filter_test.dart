// v1.6.1 — Browse TYPE section in adult mode.
//
// The user reported the TYPE section (All / Gallery / Manhwa / Manga /
// Manhua) does nothing in adult mode. The fix: the whole section is
// hidden in adult mode (label + chips, never just disabled), and a
// type picked in safe mode must never filter adult results.
//
// What this verifies (with a fake catalog — no live network):
// - The filter sheet shows NO Type section in adult mode (and the
//   GENRES / SORT BY / STATUS sections are still there).
// - The filter sheet DOES show the Type section in safe mode.
// - A type picked in safe mode does not leak into adult results:
//   (a) switching the in-Browse chooser Safe -> 18+ clears it —
//   the adult grid shows every adult title, unfiltered;
//   (b) switching the APP mode Safe -> 18+ with a stale type in
//   state ignores it — the badge/summary drop it and the next
//   reload shows every adult title, unfiltered.
//
// Run with: flutter test test/v161_adult_type_filter_test.dart
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/fx.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/browse.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

/// One fake source per (partition, default type). Listing items carry
/// a plain genre (no type label in it), so the catalog stamps them
/// with the source's defaultType — exactly like the real sources.
class _TypeFakeSource implements SourceClient {
  _TypeFakeSource({
    required this.key,
    required this.origin,
    required this.isAdult,
    required this.defaultType,
    required this.titles,
    required this.genreName,
  });

  @override
  final String key;
  @override
  final String origin;
  @override
  final bool isAdult;
  @override
  final String defaultType;
  final List<String> titles;
  final String genreName;

  String get _slug => genreName.toLowerCase().replaceAll(' ', '-');

  List<ListItem> get _items => [
        for (final t in titles)
          ListItem(
            url: '$origin/manga/${t.toLowerCase().replaceAll(' ', '-')}',
            title: t,
            coverUrl: '',
            status: 'Ongoing',
            genres: [genreName],
          ),
      ];

  @override
  Future<List<ListItem>> latest({int page = 1}) async =>
      page == 1 ? _items : [];
  @override
  Future<List<ListItem>> popular() async => _items;
  @override
  Future<List<ListItem>> completed({int page = 1}) async => [];
  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async => _items;
  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async {
    if (page != 1) return [];
    return _items
        .where((i) =>
            i.genres.map((g) => g.toLowerCase()).contains(genre.toLowerCase()))
        .toList();
  }

  @override
  Future<List<Genre>> genreList() async => [
        Genre(
          id: '$key--$_slug',
          name: genreName,
          slug: _slug,
          partition: isAdult ? 'adult' : 'safe',
          isAdult: isAdult,
        ),
      ];
  @override
  Future<MangaDetail> detail(String detailUrl) async => MangaDetail(
        manga: makeManga(
            source: key, sourceUrl: detailUrl, title: titles.first),
        genres: [],
        chapters: [],
        author: '',
        synopsis: '',
        ratingCount: 0,
      );
  @override
  Future<List<String>> chapterPages(
          String chapterUrl, String mangaUrl) async =>
      ['$origin/pages/1.jpg'];
}

/// AppStore whose catalog is the fakes above: two safe sources
/// (Manga + Manhua defaults) and two adult sources (Gallery +
/// Manhwa defaults).
class _TypeCatalogStore extends AppStore {
  final CatalogService _fake;

  _TypeCatalogStore()
      : _fake = CatalogService(
          safeSources: [
            _TypeFakeSource(
              key: 'katana',
              origin: 'https://type-safe-manga.invalid',
              isAdult: false,
              defaultType: 'Manga',
              titles: const ['Safe Manga One'],
              genreName: 'Action',
            ),
            _TypeFakeSource(
              key: 'manhuahot',
              origin: 'https://type-safe-manhua.invalid',
              isAdult: false,
              defaultType: 'Manhua',
              titles: const ['Safe Manhua One'],
              genreName: 'Action',
            ),
          ],
          adultSources: [
            _TypeFakeSource(
              key: 'hentaifox',
              origin: 'https://type-adult-gallery.invalid',
              isAdult: true,
              defaultType: 'Gallery',
              titles: const ['Gallery One', 'Gallery Two'],
              genreName: 'Dark',
            ),
            _TypeFakeSource(
              key: 'buddy',
              origin: 'https://type-adult-manhwa.invalid',
              isAdult: true,
              defaultType: 'Manhwa',
              titles: const ['Adult Manhwa One'],
              genreName: 'Dark',
            ),
          ],
        );

  @override
  CatalogService get catalog => _fake;
}

void main() {
  setUpAll(() async {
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
    iconLoader.addFont(
      Future.value(
        ByteData.view((await File('test/fonts/MaterialIcons-Regular.otf')
                    .readAsBytes())
                .buffer),
      ),
    );
    await iconLoader.load();
  });

  group('v1.6.1 adult TYPE section', () {
    Widget shell(Widget child) {
      return MaterialApp(
        theme: XcomixTheme.themeFor(false),
        home: Scaffold(
          appBar: AppBar(
            backgroundColor: Colors.transparent,
            elevation: 0,
            title: const Text('Browse'),
          ),
          body: child,
        ),
      );
    }

    /// Pump Browse with the given persisted prefs
    /// ('xcomix_adult': '1' for 18+ app mode,
    /// 'xcomix_browse_content': 'safe' | 'adult' for the chooser),
    /// waiting until [firstTitle] renders in the grid.
    Future<AppStore> pumpBrowse(
      WidgetTester tester,
      Map<String, Object> prefs,
      String firstTitle,
    ) async {
      SharedPreferences.setMockInitialValues(prefs);
      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = _TypeCatalogStore();
      await store.init();
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      await tester.pumpWidget(
        ChangeNotifierProvider<AppStore>.value(
          value: store,
          child: shell(const BrowseScreen()),
        ),
      );
      // Fake catalog answers instantly; a few pumps for the async
      // loads to land and the grid to build.
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 200));
        if (find.text(firstTitle).evaluate().isNotEmpty) break;
      }
      expect(find.text(firstTitle), findsWidgets,
          reason: 'Browse must load the $firstTitle card');
      return store;
    }

    Future<void> settleStore(WidgetTester tester, AppStore store) async {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(seconds: 2));
      });
      await tester.pump(const Duration(seconds: 6));
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      store.dispose();
    }

    Future<void> openSheet(WidgetTester tester) async {
      await tester.tap(find.byKey(const Key('browse-filter-button')));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byKey(const Key('browse-filter-sheet')), findsOneWidget);
    }

    Finder sheetFinder() => find.byKey(const Key('browse-filter-sheet'));

    Finder inSheet(String text) =>
        find.descendant(of: sheetFinder(), matching: find.text(text));

    /// In the open sheet, tap the [label] chip, then Apply; pump
    /// until the grid settles.
    Future<void> applySheetChoice(
        WidgetTester tester, String label) async {
      await tester.tap(inSheet(label));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.descendant(
          of: sheetFinder(), matching: find.textContaining('Apply')));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      await tester.pump(const Duration(seconds: 2));
    }

    Finder badgeFinder(String count) => find.descendant(
          of: find.byKey(const Key('browse-filter-button')),
          matching: find.text(count),
        );

    testWidgets('adult sheet hides the whole TYPE section',
        (tester) async {
      final store = await pumpBrowse(tester,
          {'xcomix_adult': '1', 'xcomix_browse_content': 'adult'},
          'Gallery One');
      await openSheet(tester);
      // The TYPE label and every type chip are gone from the sheet.
      expect(inSheet('TYPE'), findsNothing);
      expect(inSheet('Gallery'), findsNothing);
      expect(inSheet('Manhwa'), findsNothing);
      expect(inSheet('Manga'), findsNothing);
      expect(inSheet('Manhua'), findsNothing);
      // The other sections are still there.
      expect(inSheet('GENRES'), findsOneWidget);
      expect(inSheet('SORT BY'), findsOneWidget);
      expect(inSheet('STATUS'), findsOneWidget);
      await settleStore(tester, store);
    }, timeout: const Timeout(Duration(minutes: 2)));

    testWidgets('safe sheet still shows the TYPE section',
        (tester) async {
      final store = await pumpBrowse(tester, {}, 'Safe Manga One');
      await openSheet(tester);
      expect(inSheet('TYPE'), findsOneWidget);
      expect(inSheet('Manga'), findsOneWidget);
      expect(inSheet('Manhua'), findsOneWidget);
      expect(inSheet('Manhwa'), findsOneWidget);
      await settleStore(tester, store);
    }, timeout: const Timeout(Duration(minutes: 2)));

    testWidgets(
        'stale safe type does not filter adult after chooser switch',
        (tester) async {
      // Adult app mode, chooser on Safe: pick a type in safe mode.
      final store = await pumpBrowse(tester,
          {'xcomix_adult': '1', 'xcomix_browse_content': 'safe'},
          'Safe Manga One');
      await openSheet(tester);
      expect(inSheet('TYPE'), findsOneWidget);
      await applySheetChoice(tester, 'Manhua');
      // Safe grid is now type-filtered: Manhua only.
      expect(badgeFinder('1'), findsOneWidget);
      expect(find.text('Safe Manhua One'), findsWidgets);
      expect(find.text('Safe Manga One'), findsNothing);
      // Switch the chooser to 18+: the adult grid must be
      // unfiltered — every adult title, whatever its type.
      await tester.tap(find.widgetWithText(NeonPill, '18+'));
      for (var i = 0; i < 15; i++) {
        await tester.pump(const Duration(milliseconds: 200));
        if (find.text('Gallery One').evaluate().isNotEmpty) break;
      }
      await tester.pump(const Duration(seconds: 2));
      expect(find.text('Gallery One'), findsWidgets);
      expect(find.text('Gallery Two'), findsWidgets);
      expect(find.text('Adult Manhwa One'), findsWidgets);
      expect(find.text('Safe Manhua One'), findsNothing);
      // No stale filter badge or summary left behind.
      expect(badgeFinder('1'), findsNothing);
      expect(find.text('Latest'), findsOneWidget);
      await settleStore(tester, store);
    }, timeout: const Timeout(Duration(minutes: 2)));

    testWidgets(
        'stale safe type ignored after app-mode switch to adult',
        (tester) async {
      // Safe app mode, but the chooser preference already says
      // adult (persisted from an earlier 18+ session): pick a
      // type in safe mode first.
      final store = await pumpBrowse(
          tester, {'xcomix_browse_content': 'adult'}, 'Safe Manga One');
      await openSheet(tester);
      await applySheetChoice(tester, 'Manhua');
      expect(badgeFinder('1'), findsOneWidget);
      expect(find.text('Safe Manhua One'), findsWidgets);
      expect(find.text('Safe Manga One'), findsNothing);
      // Flip the whole app to 18+ mode while Browse is alive.
      await store.setMode(ContentMode.adult);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
      // The stale type is ignored immediately: no badge, plain
      // sort summary — even before any reload.
      expect(badgeFinder('1'), findsNothing);
      expect(find.text('Latest'), findsOneWidget);
      // The sheet in adult mode has no TYPE section, and Apply
      // reloads the adult grid unfiltered.
      await openSheet(tester);
      expect(inSheet('TYPE'), findsNothing);
      await tester.tap(find.descendant(
          of: sheetFinder(), matching: find.textContaining('Apply')));
      for (var i = 0; i < 15; i++) {
        await tester.pump(const Duration(milliseconds: 200));
        if (find.text('Gallery One').evaluate().isNotEmpty) break;
      }
      await tester.pump(const Duration(seconds: 2));
      expect(find.text('Gallery One'), findsWidgets);
      expect(find.text('Gallery Two'), findsWidgets);
      expect(find.text('Adult Manhwa One'), findsWidgets);
      expect(find.text('Safe Manhua One'), findsNothing);
      await settleStore(tester, store);
    }, timeout: const Timeout(Duration(minutes: 2)));
  });
}
