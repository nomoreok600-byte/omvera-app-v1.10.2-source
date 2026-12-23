// Browse Type options per mode (v1.5.0, Item 4b).
//
// What was wrong (user report): the adult Type section showed only
// All / Gallery / Manhwa, and safe was missing Manhwa.
// Root cause: _typeOptions listed only the listing defaultTypes
// (safe: Katana/Manganato/MangaTown 'Manga', ManhuaHot 'Manhua';
// adult: galleries 'Gallery', Buddy 'Manhwa'). But titles also carry
// DETAIL-parsed types, so the complete sets are wider:
// - Safe: Manga, Manhua, Manhwa — Katana details derive Manhwa from
//   a title's genres (live 2026-11-11: "The Regressed Mercenary's
//   Machinations" carries Manhwa + Webtoon genres, so its detail
//   type is Manhwa).
// - Adult: Gallery, Manhwa, Manga, Manhua — Buddy details derive
//   Manga/Manhua from a title's genre block (buddy.dart _meta); the
//   gallery sites' category (e.g. doujinshi) is never parsed into
//   the type field, so 'Doujinshi' is deliberately NOT an option.
//
// These tests drive the real Browse screen with a fake catalog and
// open the filter sheet, asserting the Type pills shown per mode.
// v1.6.1: the adult TYPE section is GONE — the user reported it does
// nothing in adult mode, so the whole section (label + chips) is
// hidden there, and a safe-mode type never filters adult results
// (see test/v161_adult_type_filter_test.dart). The adult test below
// now asserts the absence; the per-mode type vocabulary is kept in
// browse.dart as documentation, and the safe section is unchanged.
//
// Run with: flutter test test/browse_type_options_v150_test.dart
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

/// A fake source answering instantly with two canned titles.
class _FakeSource implements SourceClient {
  final bool adult;
  _FakeSource({this.adult = false});
  @override
  String get key => adult ? 'buddy' : 'katana';
  @override
  String get origin => 'https://fake.invalid';
  @override
  bool get isAdult => adult;
  @override
  String get defaultType => adult ? 'Manhwa' : 'Manga';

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
  Future<List<Genre>> genreList() async => [];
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

/// AppStore whose catalog is the fake above.
class _FakeCatalogStore extends AppStore {
  final CatalogService _fake;

  _FakeCatalogStore()
      : _fake = CatalogService(
          safeSources: [_FakeSource()],
          adultSources: [_FakeSource(adult: true)],
        );

  @override
  CatalogService get catalog => _fake;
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
  });

  Widget shell(Widget child) {
    return MaterialApp(
      theme: XcomixTheme.themeFor(false),
      home: Scaffold(body: child),
    );
  }

  Future<AppStore> pumpBrowse(
    WidgetTester tester,
    Map<String, String> prefsMap,
  ) async {
    // Prefs are process-global in the mock: clear + set per test so
    // the safe test and the adult test cannot leak into each other.
    final prefs = await SharedPreferences.getInstance();
    await prefs.clear();
    for (final entry in prefsMap.entries) {
      await prefs.setString(entry.key, entry.value);
    }
    final AppStore store = _FakeCatalogStore();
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
    // Fake catalog answers instantly; a few pumps for the async load
    // to land and the grid to build.
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 200));
      if (find.byType(MangaCard).evaluate().isNotEmpty) break;
    }
    expect(find.byType(MangaCard), findsWidgets);
    // The caller disposes the store: AppStore.init starts a periodic
    // view-event flush timer, and a pending timer fails the test at
    // teardown (see browse_screen_test.dart).
    return store;
  }

  Future<void> openFilterSheet(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('browse-filter-button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const Key('browse-filter-sheet')), findsOneWidget);
  }

  testWidgets('safe mode: Type offers Manga, Manhua, Manhwa',
      (tester) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final store = await pumpBrowse(tester, {});
    await openFilterSheet(tester);
    // The TYPE section: All + the three safe types.
    expect(find.text('Manga'), findsOneWidget);
    expect(find.text('Manhua'), findsOneWidget);
    expect(find.text('Manhwa'), findsOneWidget);
    expect(find.text('Gallery'), findsNothing);
    store.dispose();
  });

  testWidgets('adult mode: no TYPE section at all (v1.6.1)',
      (tester) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final store = await pumpBrowse(tester, {
      'xcomix_adult': '1',
      'xcomix_browse_content': 'adult',
    });
    await openFilterSheet(tester);
    // v1.6.1: the whole TYPE section is hidden in adult mode — the
    // label and every type chip are gone, never just disabled.
    final sheet = find.byKey(const Key('browse-filter-sheet'));
    expect(
        find.descendant(of: sheet, matching: find.text('TYPE')),
        findsNothing);
    expect(find.text('Gallery'), findsNothing);
    expect(find.text('Manhwa'), findsNothing);
    expect(find.text('Manga'), findsNothing);
    expect(find.text('Manhua'), findsNothing);
    // The other sections are still there.
    expect(
        find.descendant(of: sheet, matching: find.text('GENRES')),
        findsOneWidget);
    expect(
        find.descendant(of: sheet, matching: find.text('STATUS')),
        findsOneWidget);
    store.dispose();
  });

  testWidgets('browseFilterMatches honours the new types', (tester) async {
    final manhwa = makeManga(
      source: 'katana',
      sourceUrl: 'https://fake.invalid/manga/x',
      title: 'X',
      type: 'Manhwa',
    );
    final manga = makeManga(
      source: 'katana',
      sourceUrl: 'https://fake.invalid/manga/y',
      title: 'Y',
      type: 'Manga',
    );
    expect(browseFilterMatches(manhwa, type: 'Manhwa'), isTrue);
    expect(browseFilterMatches(manga, type: 'Manhwa'), isFalse);
    expect(browseFilterMatches(manga, type: 'Manga'), isTrue);
    expect(browseFilterMatches(manhwa, type: 'all'), isTrue);
  });
}
