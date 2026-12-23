// v1.4.9, item 12 — Browse filter hub: multi-select genres with
// include/exclude, plus sort, status and type in one bottom sheet.
//
// What this verifies (with a fake catalog — no live network):
// - [browseFilterMatches]: exclude hides any title carrying an
//   excluded genre; status/type filter; combined include+exclude;
//   clear (no facets) passes everything; include only guards
//   titles that actually carry genre data (genre-less items pass —
//   their membership was established source-side).
// - The screen end-to-end: opening the sheet, tapping a genre
//   once (include) / twice (exclude), Apply, and the grid really
//   changes — include loads the union of the included genres'
//   listings, exclude drops carriers, Clear restores the full grid,
//   and the filter button shows the active-facet badge.
// - Goldens: the open filter sheet and the grid with Action
//   included, at phone width (390x844 @3x).
//
// Run with: flutter test test/v149_browse_filter_test.dart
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

/// Fake safe source. Items carry genres/status/type so the filter
/// semantics are observable:
/// - Alpha Action: Action, Ongoing, Manga
/// - Beta Action Romance: Action + Romance, Completed, Manga
/// - Gamma Romance: Romance, Ongoing, Manhua
/// - Delta Comedy: Comedy, Ongoing, Manga
class _FilterSource implements SourceClient {
  @override
  String get key => 'katana';
  @override
  String get origin => 'https://filter-fake.invalid';
  @override
  bool get isAdult => false;
  @override
  String get defaultType => 'Manga';

  ListItem _item(String slug, String title, List<String> genres,
          String status, String type) =>
      ListItem(
        url: '$origin/manga/$slug',
        title: title,
        coverUrl: '',
        status: status,
        genres: genres,
      );

  List<ListItem> get _latest => [
        _item('alpha-action', 'Alpha Action', ['Action'], 'Ongoing',
            'Manga'),
        _item('beta-action-romance', 'Beta Action Romance',
            ['Action', 'Romance'], 'Completed', 'Manga'),
        _item('gamma-romance', 'Gamma Romance', ['Romance'], 'Ongoing',
            'Manhua'),
        _item('delta-comedy', 'Delta Comedy', ['Comedy'], 'Ongoing',
            'Manga'),
      ];

  @override
  Future<List<ListItem>> latest({int page = 1}) async =>
      page == 1 ? _latest : [];
  @override
  Future<List<ListItem>> popular() async => _latest;
  @override
  Future<List<ListItem>> completed({int page = 1}) async =>
      _latest.where((i) => i.status == 'Completed').toList();
  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async => _latest;
  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async {
    if (page != 1) return [];
    return _latest
        .where((i) => i.genres
            .map((g) => g.toLowerCase())
            .contains(genre.toLowerCase()))
        .toList();
  }

  @override
  Future<List<Genre>> genreList() async => [
        Genre(
            id: 'katana--action',
            name: 'Action',
            slug: 'action',
            partition: 'safe',
            isAdult: false),
        Genre(
            id: 'katana--romance',
            name: 'Romance',
            slug: 'romance',
            partition: 'safe',
            isAdult: false),
        Genre(
            id: 'katana--comedy',
            name: 'Comedy',
            slug: 'comedy',
            partition: 'safe',
            isAdult: false),
      ];
  @override
  Future<MangaDetail> detail(String detailUrl) async => MangaDetail(
        manga: makeManga(
            source: key, sourceUrl: detailUrl, title: 'Alpha Action'),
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

/// AppStore whose catalog is the fake above.
class _FilterCatalogStore extends AppStore {
  final CatalogService _fake;

  _FilterCatalogStore()
      : _fake = CatalogService(
          safeSources: [_FilterSource()],
          adultSources: [_FilterSource()],
        );

  @override
  CatalogService get catalog => _fake;
}

Manga _manga(String title, List<String> genres,
    {String status = 'Ongoing', String type = 'Manga'}) {
  return Manga(
    id: 'katana--${title.toLowerCase().replaceAll(' ', '-')}',
    slug: title.toLowerCase().replaceAll(' ', '-'),
    title: title,
    coverUrl: '',
    status: status,
    type: type,
    isAdult: false,
    genres: genres,
  );
}

void main() {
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
    // MaterialIcons (vendored in test/fonts/): without it every Icon
    // renders as a tofu box in goldens (the tune/chevron icons in
    // the filter row). On a phone the system icon font renders them.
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

  group('browseFilterMatches (predicate)', () {
    test('no facets passes everything', () {
      expect(browseFilterMatches(_manga('A', ['Action'])), isTrue);
      expect(browseFilterMatches(_manga('B', [])), isTrue);
    });

    test('exclude hides any title carrying an excluded genre', () {
      expect(
        browseFilterMatches(_manga('Beta', ['Action', 'Romance']),
            excluded: {'romance'}),
        isFalse,
      );
      expect(
        browseFilterMatches(_manga('Alpha', ['Action']),
            excluded: {'romance'}),
        isTrue,
      );
      // Genre match is by slug: display names match chip slugs.
      expect(
        browseFilterMatches(_manga('Big', ['Big Breasts']),
            excluded: {'big-breasts'}),
        isFalse,
      );
    });

    test('include guard drops genre-carrying non-matches, passes '
        'genre-less items', () {
      expect(
        browseFilterMatches(_manga('Gamma', ['Romance']),
            included: {'action'}),
        isFalse,
      );
      expect(
        browseFilterMatches(_manga('Alpha', ['Action']),
            included: {'action'}),
        isTrue,
      );
      expect(
        browseFilterMatches(_manga('NoGenres', []), included: {'action'}),
        isTrue,
        reason: 'genre-less items were placed by the source-side '
            'genre listing; the predicate must not drop them',
      );
    });

    test('combined include + exclude', () {
      expect(
        browseFilterMatches(
          _manga('Beta', ['Action', 'Romance']),
          included: {'action'},
          excluded: {'romance'},
        ),
        isFalse,
        reason: 'carries the included genre AND the excluded one',
      );
      expect(
        browseFilterMatches(
          _manga('Alpha', ['Action']),
          included: {'action'},
          excluded: {'romance'},
        ),
        isTrue,
      );
    });

    test('status + type facets', () {
      expect(
        browseFilterMatches(_manga('Beta', ['Action'], status: 'Completed'),
            status: 'Completed'),
        isTrue,
      );
      expect(
        browseFilterMatches(_manga('Alpha', ['Action'], status: 'Ongoing'),
            status: 'Completed'),
        isFalse,
      );
      expect(
        browseFilterMatches(
            _manga('Gamma', ['Romance'], type: 'Manhua'),
            type: 'Manhua'),
        isTrue,
      );
      expect(
        browseFilterMatches(_manga('Alpha', ['Action'], type: 'Manga'),
            type: 'Manhua'),
        isFalse,
      );
    });
  });

  group('BrowseScreen filter hub (widget)', () {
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

    Future<AppStore> pumpBrowse(WidgetTester tester) async {
      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = _FilterCatalogStore();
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
        if (find.byType(MangaCard).evaluate().isNotEmpty) break;
      }
      expect(find.text('Alpha Action'), findsWidgets);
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

    /// Open the sheet, tap a genre chip [taps] times (1 = include,
    /// 2 = exclude), then Apply; pump until the grid settles. All
    /// sheet taps are scoped to the sheet subtree: card meta lines
    /// behind the sheet show the same words ('Completed', 'Ongoing').
    Future<void> applyGenre(
        WidgetTester tester, String genre, int taps) async {
      await tester.tap(find.byKey(const Key('browse-filter-button')));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
      final sheet = find.byKey(const Key('browse-filter-sheet'));
      expect(
        find.descendant(of: sheet, matching: find.text(genre)),
        findsOneWidget,
        reason: 'sheet must list the $genre genre chip',
      );
      for (var i = 0; i < taps; i++) {
        await tester.tap(
            find.descendant(of: sheet, matching: find.text(genre)));
        await tester.pump(const Duration(milliseconds: 200));
      }
      await tester.tap(find.descendant(
          of: sheet, matching: find.textContaining('Apply')));
      // The fake catalog answers instantly; fixed pumps cover the
      // Apply -> reload -> grid rebuild (no early-break: the
      // pre-filter grid already contains most titles).
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      // Let Entrance animations finish so goldens/asserts are stable.
      await tester.pump(const Duration(seconds: 2));
    }

    Finder sheetFinder() => find.byKey(const Key('browse-filter-sheet'));

    Finder badgeFinder(String count) => find.descendant(
          of: find.byKey(const Key('browse-filter-button')),
          matching: find.text(count),
        );

    testWidgets('include: Action only', (tester) async {
      final store = await pumpBrowse(tester);
      expect(find.text('Gamma Romance'), findsWidgets);
      await applyGenre(tester, 'Action', 1);
      // Badge + summary show the active include.
      expect(badgeFinder('1'), findsOneWidget);
      expect(find.textContaining('+Action'), findsOneWidget);
      // Grid: only the two Action titles (union of the Action
      // listing), the others are gone.
      expect(find.text('Alpha Action'), findsWidgets);
      expect(find.text('Beta Action Romance'), findsWidgets);
      expect(find.text('Gamma Romance'), findsNothing);
      expect(find.text('Delta Comedy'), findsNothing);
      await settleStore(tester, store);
    }, timeout: const Timeout(Duration(minutes: 2)));

    testWidgets('exclude: Romance hidden', (tester) async {
      final store = await pumpBrowse(tester);
      await applyGenre(tester, 'Romance', 2);
      expect(badgeFinder('1'), findsOneWidget);
      expect(find.textContaining('-Romance'), findsOneWidget);
      expect(find.text('Alpha Action'), findsWidgets);
      expect(find.text('Delta Comedy'), findsWidgets);
      expect(find.text('Beta Action Romance'), findsNothing);
      expect(find.text('Gamma Romance'), findsNothing);
      await settleStore(tester, store);
    }, timeout: const Timeout(Duration(minutes: 2)));

    testWidgets('combined include Action + exclude Romance',
        (tester) async {
      final store = await pumpBrowse(tester);
      await tester.tap(find.byKey(const Key('browse-filter-button')));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(
          find.descendant(of: sheetFinder(), matching: find.text('Action')));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(
          find.descendant(of: sheetFinder(), matching: find.text('Romance')));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(
          find.descendant(of: sheetFinder(), matching: find.text('Romance')));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.descendant(
          of: sheetFinder(), matching: find.textContaining('Apply')));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      await tester.pump(const Duration(seconds: 2));
      expect(badgeFinder('2'), findsOneWidget,
          reason: 'badge counts 1 include + 1 exclude');
      expect(find.text('Alpha Action'), findsWidgets);
      expect(find.text('Beta Action Romance'), findsNothing,
          reason: 'in the Action listing but carries excluded Romance');
      expect(find.text('Gamma Romance'), findsNothing);
      expect(find.text('Delta Comedy'), findsNothing);
      await settleStore(tester, store);
    }, timeout: const Timeout(Duration(minutes: 2)));

    testWidgets('clear restores the full grid and drops the badge',
        (tester) async {
      final store = await pumpBrowse(tester);
      await applyGenre(tester, 'Action', 1);
      expect(find.text('Gamma Romance'), findsNothing);
      // Reopen, Clear all, Apply.
      await tester.tap(find.byKey(const Key('browse-filter-button')));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.descendant(
          of: sheetFinder(), matching: find.text('Clear all')));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.descendant(
          of: sheetFinder(), matching: find.textContaining('Apply')));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 200));
        if (find.text('Gamma Romance').evaluate().isNotEmpty) break;
      }
      await tester.pump(const Duration(seconds: 2));
      expect(find.text('Alpha Action'), findsWidgets);
      expect(find.text('Beta Action Romance'), findsWidgets);
      expect(find.text('Gamma Romance'), findsWidgets);
      expect(find.text('Delta Comedy'), findsWidgets);
      // No badge, summary back to the plain sort label.
      expect(find.text('Latest'), findsOneWidget);
      await settleStore(tester, store);
    }, timeout: const Timeout(Duration(minutes: 2)));

    testWidgets('status facet: Completed only', (tester) async {
      final store = await pumpBrowse(tester);
      await tester.tap(find.byKey(const Key('browse-filter-button')));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.descendant(
          of: sheetFinder(), matching: find.text('Completed')));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.descendant(
          of: sheetFinder(), matching: find.textContaining('Apply')));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      await tester.pump(const Duration(seconds: 2));
      expect(find.text('Beta Action Romance'), findsWidgets);
      expect(find.text('Alpha Action'), findsNothing);
      expect(find.text('Gamma Romance'), findsNothing);
      expect(find.text('Delta Comedy'), findsNothing);
      await settleStore(tester, store);
    }, timeout: const Timeout(Duration(minutes: 2)));

    testWidgets('golden: open filter sheet', (tester) async {
      final store = await pumpBrowse(tester);
      await tester.tap(find.byKey(const Key('browse-filter-button')));
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pump(const Duration(milliseconds: 800));
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('goldens/v149_filter_sheet.png'),
      );
      await settleStore(tester, store);
    }, timeout: const Timeout(Duration(minutes: 2)));

    testWidgets('golden: grid with Action included', (tester) async {
      final store = await pumpBrowse(tester);
      await applyGenre(tester, 'Action', 1);
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('goldens/v149_filter_grid_action.png'),
      );
      await settleStore(tester, store);
    }, timeout: const Timeout(Duration(minutes: 2)));
  });
}
