// v1.5.0 — QA-gate visual proof (390 dp, true phone width).
//
// Renders every fixed screen and captures a golden the gate VIEWED
// (test/goldens/v150/*.png). These are renders, not just assertions:
// each test also asserts the state the render must show.
//
// 1. Safe-mode filter sheet: each real genre exactly once, no type
//    labels, no adult genres (items 1-3).
// 2. Adult-mode filter sheet: the full merged adult genre list,
//    and NO Type section at all (v1.6.1: TYPE does nothing in adult
//    mode, so the whole section is hidden — it used to offer
//    Gallery / Manhwa / Manga / Manhua).
// 3. Just-read title's detail when the live fetch fails: the saved
//    copy opens with the "Showing your saved copy" banner + a
//    "Resume reading" button, no raw exception text (item 5).
// 4. Adult chapter fully loaded: a 21-page chapter (nhentai ch 694949
//    shape) renders all pages in order with no chapter-level error
//    and no manual retry (item 6). Page images are served by a
//    MockClient through ImageScraper.testClient, so the render shows
//    real decoded pages, not error tiles.
//
// Run with: flutter test --update-goldens test/v150_visual_qa_test.dart
// (goldens are generated on first run; re-run without the flag to
// compare). flutter test test/v150_visual_qa_test.dart
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus_platform_interface/wakelock_plus_platform_interface.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/downloads.dart';
import 'package:xcomix/fx.dart';
import 'package:xcomix/image_scraper.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/browse.dart';
import 'package:xcomix/screens/detail.dart';
import 'package:xcomix/screens/reader.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';
import 'package:xcomix/widgets.dart';

// ---------------------------------------------------------------------------
// Shared fakes
// ---------------------------------------------------------------------------

class _FakePathProvider extends PathProviderPlatform {
  final String docsPath;
  _FakePathProvider(this.docsPath);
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

/// Fake source with a configurable genre list + listing items +
/// chapter pages. Mirrors the _GenreSource/_ListingSource shapes in
/// the v1.5.0 regression files.
class _VisualSource implements SourceClient {
  final String _key;
  final bool _adult;
  final String _defaultType;
  final List<(String, String)> genres;
  final List<ListItem> items;
  final List<String> Function(String chapterUrl)? chapterPagesFor;
  final Future<MangaDetail> Function(String detailUrl)? detailFor;

  _VisualSource(
    this._key, {
    required bool adult,
    required String defaultType,
    this.genres = const [],
    this.items = const [],
    this.chapterPagesFor,
    this.detailFor,
  })  : _adult = adult,
        _defaultType = defaultType;

  @override
  String get key => _key;
  @override
  String get origin => 'https://visual-fake-$_key.invalid';
  @override
  bool get isAdult => _adult;
  @override
  String get defaultType => _defaultType;

  @override
  Future<List<ListItem>> latest({int page = 1}) async => items;
  @override
  Future<List<ListItem>> popular() async => items;
  @override
  Future<List<ListItem>> completed({int page = 1}) async => [];
  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async => items;
  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async =>
      items;
  @override
  Future<List<Genre>> genreList() async => [
        for (final (name, slug) in genres)
          Genre(
            id: '$_key--$slug',
            name: name,
            slug: slug,
            partition: _adult ? 'adult' : 'safe',
            isAdult: _adult,
          ),
      ];
  @override
  Future<MangaDetail> detail(String detailUrl) async {
    if (detailFor != null) return detailFor!(detailUrl);
    return MangaDetail(
      manga: makeManga(source: key, sourceUrl: detailUrl, title: 'One'),
      genres: [],
      chapters: [],
      author: '',
      synopsis: '',
      ratingCount: 0,
    );
  }

  @override
  Future<List<String>> chapterPages(String chapterUrl, String mangaUrl) async =>
      chapterPagesFor?.call(chapterUrl) ?? ['$origin/pages/1.jpg'];
}

class _VisualStore extends AppStore {
  final CatalogService _fake;
  _VisualStore(this._fake);
  @override
  CatalogService get catalog => _fake;
}

Future<void> _loadFonts() async {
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
      ByteData.view(
          (await File('test/fonts/MaterialIcons-Regular.otf').readAsBytes())
              .buffer),
    ),
  );
  await iconLoader.load();
}

void _setPhoneSize(WidgetTester tester) {
  tester.view.physicalSize = const Size(390 * 3, 844 * 3);
  tester.view.devicePixelRatio = 3.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

/// Labels of the genre chips in the open sheet (GENRES section only).
List<String> _sheetGenreLabels(WidgetTester tester) {
  final chips = find.byWidgetPredicate(
      (w) => w.runtimeType.toString() == '_TriStateGenreChip');
  return [
    for (final e in chips.evaluate()) (e.widget as dynamic).label as String,
  ];
}

Future<void> _settleStore(WidgetTester tester, AppStore store) async {
  await tester.runAsync(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  await tester.pump(const Duration(seconds: 6));
  await tester.runAsync(() async {
    await Future<void>.delayed(const Duration(milliseconds: 300));
  });
  store.dispose();
}

/// Solid PNG bytes of exactly [width]x[height] (drawn with dart:ui).
/// Must run inside runAsync: rasterization is real async work.
Future<Uint8List> _solidPng(int width, int height, ui.Color color) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    ui.Paint()..color = color,
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  return bytes!.buffer.asUint8List();
}

// ---------------------------------------------------------------------------
// Item 5 fixtures (same shapes as detail_snapshot_fallback_test.dart)
// ---------------------------------------------------------------------------

const _longTitle =
    'Harem King\'s Journey in Another World: The Strongest Warrior Uncle '
    'Takes Wives from All Races';
const _buddyDetailUrl = 'https://manhwabuddy.com/manhwa/harem-king/';
const _buddyChapterUrl =
    'https://manhwabuddy.com/manhwa/harem-king/chapter-60/';

Manga _historyRowManga() => Manga(
      id: 'buddy--harem-king',
      slug: 'harem-king',
      title: _longTitle,
      coverUrl: 'https://example.invalid/cover.jpg',
      status: '',
      type: '',
      isAdult: true,
      source: 'buddy',
    );

Manga _snapshotManga() => makeManga(
      source: 'buddy',
      sourceUrl: _buddyDetailUrl,
      title: 'Harem King',
      coverUrl: 'https://example.invalid/cover.jpg',
      status: 'Completed',
      type: 'Manhwa',
      isAdult: true,
    );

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
    tmpDocs = await Directory.systemTemp.createTemp('xcomix-v150-visual-');
    PathProviderPlatform.instance = _FakePathProvider(tmpDocs.path);
    await DownloadManager.instance.init();
    await _loadFonts();
  });

  tearDown(() {
    ImageScraper.instance.testClient = null;
  });

  Future<AppStore> _readyStore(
    WidgetTester tester, {
    required CatalogService fake,
    Map<String, String> prefs = const {},
  }) async {
    final p = await SharedPreferences.getInstance();
    await p.clear();
    for (final e in prefs.entries) {
      await p.setString(e.key, e.value);
    }
    final store = _VisualStore(fake);
    await store.init();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    return store;
  }

  Future<void> _pumpBrowse(
    WidgetTester tester,
    AppStore store,
  ) async {
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: Scaffold(
            appBar: AppBar(
              backgroundColor: Colors.transparent,
              elevation: 0,
              title: const Text('Browse'),
            ),
            body: const BrowseScreen(),
          ),
        ),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 200));
      if (find.byType(MangaCard).evaluate().isNotEmpty) break;
    }
    expect(find.byType(MangaCard), findsWidgets);
  }

  Future<void> _openFilterSheet(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('browse-filter-button')));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byKey(const Key('browse-filter-sheet')), findsOneWidget);
  }

  testWidgets('1 — safe filter sheet: each genre once, no type labels, '
      'no adult genres', (tester) async {
    _setPhoneSize(tester);
    final fake = CatalogService(
      safeSources: [
        _VisualSource('katana', adult: false, defaultType: 'Manga',
            items: [const ListItem(url: 'https://visual-fake-katana.invalid/manga/one', title: 'One')],
            genres: [
              ('Action', 'action'),
              ('Adventure', 'adventure'),
              ('Comedy', 'comedy'),
              ('Romance', 'romance'),
              ('Manga', 'manga'),
              ('Manhua', 'manhua'),
              ('Manhwa', 'manhwa'),
              ('Webtoon', 'webtoon'),
              ('Adult', 'adult'),
              ('Ecchi', 'ecchi'),
              ('Erotica', 'erotica'),
              ('Hentai', 'hentai'),
              ('Loli', 'loli'),
              ('Shota', 'shota'),
              ('Pornographic', 'pornographic'),
              ('Sexual Violence', 'sexual-violence'),
              ('Smut', 'smut'),
              ('Sm Bdsm', 'sm-bdsm'),
              ('Netorare', 'netorare'),
              ('Gender Bender', 'gender-bender'),
              ('Full Color', 'full-color'),
            ]),
        _VisualSource('manganato', adult: false, defaultType: 'Manga',
            items: [const ListItem(url: 'https://visual-fake-manganato.invalid/manga/two', title: 'Two')],
            genres: [
              ('Action', 'action-2'),
              ('Adventure', 'adventure-2'),
              ('Comedy', 'comedy-2'),
              ('Romance', 'romance-2'),
              ('Manga', 'manga-2'),
              ('Manhua', 'manhua-2'),
              ('Manhwa', 'manhwa-2'),
              ('Webtoons', 'webtoons'),
              ('Adult', 'adult-2'),
              ('Ecchi', 'ecchi-2'),
            ]),
      ],
      adultSources: [
        _VisualSource('buddy', adult: true, defaultType: 'Manhwa',
            genres: [('Action', 'action')]),
      ],
    );
    final store = await _readyStore(tester, fake: fake);
    await _pumpBrowse(tester, store);
    await _openFilterSheet(tester);

    final labels = _sheetGenreLabels(tester);
    expect(labels, ['Action', 'Adventure', 'Comedy', 'Romance']);
    for (final t in ['Manga', 'Manhua', 'Manhwa', 'Webtoon', 'Webtoons']) {
      expect(labels, isNot(contains(t)), reason: '$t chip in Genres');
    }
    // Type section offers the three safe types (proves the sheet is
    // the safe one and the types live in TYPE, not in the chips).
    expect(find.text('Manhwa'), findsOneWidget);
    expect(find.text('Gallery'), findsNothing);

    await expectLater(
      find.byKey(const Key('browse-filter-sheet')),
      matchesGoldenFile('goldens/v150/safe_filter_sheet.png'),
    );
    await _settleStore(tester, store);
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('2 — adult filter sheet: full merged genre list, no '
      'TYPE section (v1.6.1)', (tester) async {
    _setPhoneSize(tester);
    final fake = CatalogService(
      safeSources: [
        _VisualSource('katana', adult: false, defaultType: 'Manga',
            items: [const ListItem(url: 'https://visual-fake-katana.invalid/manga/one', title: 'One')]),
      ],
      adultSources: [
        _VisualSource('nhentai-to', adult: true, defaultType: 'Gallery',
            items: [const ListItem(url: 'https://visual-fake-nhentai-to.invalid/g/1/', title: 'G One')],
            genres: [
              for (final g in adultGalleryGenreList('nhentai-to'))
                (g.name, g.slug),
            ]),
        _VisualSource('hentaifox', adult: true, defaultType: 'Gallery',
            items: [const ListItem(url: 'https://visual-fake-hentaifox.invalid/gallery/1/', title: 'G Two')],
            genres: [
              for (final g in adultGalleryGenreList('hentaifox'))
                (g.name, g.slug),
            ]),
        _VisualSource('buddy', adult: true, defaultType: 'Manhwa',
            items: [const ListItem(url: 'https://visual-fake-buddy.invalid/manhwa/some-title/', title: 'Some Title')],
            genres: [
              ('Action', 'action'),
              ('Adventure', 'adventure'),
              ('Drama', 'drama'),
              ('Romance', 'romance'),
              ('Smut', 'smut'),
              ('Martial Arts', 'martial-arts'),
            ]),
      ],
    );
    // The merged adult list the sheet must offer, in full.
    final merged = await fake.genres(adult: true);
    expect(merged.length, greaterThan(100),
        reason: '98 verified gallery genres + Buddy extras');
    final store = await _readyStore(
      tester,
      fake: fake,
      prefs: {'xcomix_adult': '1', 'xcomix_browse_content': 'adult'},
    );
    await _pumpBrowse(tester, store);
    await _openFilterSheet(tester);

    final labels = _sheetGenreLabels(tester);
    expect(labels.length, merged.length,
        reason: 'sheet offers every merged adult genre, once each');
    expect(labels, containsAll(['Big Breasts', 'Smut', 'Action', 'Ahegao']));
    // v1.6.1: NO Type section in adult mode — the label and every
    // type chip are gone, never just disabled. (The sheet used to
    // offer Gallery / Manhwa / Manga / Manhua here; the user
    // reported the section does nothing in adult mode.)
    expect(find.text('TYPE'), findsNothing);
    expect(find.text('Gallery'), findsNothing);
    expect(find.text('Manhwa'), findsNothing);
    expect(find.text('Manga'), findsNothing);
    expect(find.text('Manhua'), findsNothing);

    await expectLater(
      find.byKey(const Key('browse-filter-sheet')),
      matchesGoldenFile('goldens/v150/adult_filter_sheet.png'),
    );
    // v1.6.1: the old second capture scrolled the sheet to the TYPE
    // section to prove the four Type options visually — that section
    // no longer exists, so there is nothing to scroll to and the
    // golden goldens/v150/adult_filter_sheet_type.png is orphaned
    // (left on disk, unused; it depicts the removed section). The
    // first golden above still covers the sheet's visible top
    // (genres), which is unchanged: TYPE sat below ~104 genre
    // chips, off-screen at open.
    await _settleStore(tester, store);
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('3 — just-read title detail: saved copy opens when the '
      'live fetch fails', (tester) async {
    _setPhoneSize(tester);
    final p = await SharedPreferences.getInstance();
    await p.clear();
    await p.setString('xcomix_adult', '1');
    await p.setString(
      'xcomix_continue_reading',
      jsonEncode({
        'buddy--harem-king': {
          'manga': _snapshotManga().toJson(),
          'chapter_id': _buddyChapterUrl,
          'at': DateTime.now().toIso8601String(),
        },
      }),
    );
    final throwingBuddy = _VisualSource(
      'buddy',
      adult: true,
      defaultType: 'Manhwa',
      detailFor: (_) async => throw StateError('Title not found: $_longTitle'),
    );
    final fake = CatalogService(
      safeSources: [throwingBuddy],
      adultSources: [throwingBuddy],
    );
    final store = _VisualStore(fake);
    await store.init();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });

    await tester.pumpWidget(
      MaterialApp(
        home: ChangeNotifierProvider<AppStore>.value(
          value: store,
          child: DetailScreen(manga: _historyRowManga()),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 2));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(seconds: 2));
    });
    await tester.pump(const Duration(seconds: 5));

    // The saved copy opens: banner + Resume, friendly text only.
    expect(find.textContaining('Showing your saved copy'), findsOneWidget);
    expect(find.text('Resume reading'), findsOneWidget);
    expect(find.textContaining('Bad state'), findsNothing);
    expect(find.textContaining('Title not found'), findsNothing);
    expect(find.textContaining('StateError'), findsNothing);
    expect(find.text('Harem King'), findsWidgets);

    await expectLater(
      find.byType(DetailScreen),
      matchesGoldenFile('goldens/v150/detail_snapshot_fallback.png'),
    );
    await _settleStore(tester, store);
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('4 — adult chapter fully loaded: all 21 pages, no retry',
      (tester) async {
    _setPhoneSize(tester);
    // 21 pages, the nhentai ch 694949 shape Agent B verified live.
    const pageCount = 21;
    final pageUrls = [
      for (var i = 1; i <= pageCount; i++)
        'https://pages.invalid/nh/694949/$i.jpg',
    ];
    final fake = CatalogService(
      safeSources: [
        _VisualSource('buddy', adult: true, defaultType: 'Manhwa',
            chapterPagesFor: (_) => pageUrls),
      ],
      adultSources: [
        _VisualSource('buddy', adult: true, defaultType: 'Manhwa',
            chapterPagesFor: (_) => pageUrls),
      ],
    );
    // The catalog really returns all 21 pages, in order.
    final manga = makeManga(
      source: 'buddy',
      sourceUrl: _buddyDetailUrl,
      title: 'Harem King',
      isAdult: true,
    );
    final chapter = Chapter(
      id: 'https://manhwabuddy.com/manhwa/harem-king/chapter-1/',
      mangaId: manga.id,
      number: '1',
      title: 'Chapter 1',
    );
    final loaded = await fake.pages(manga, chapter);
    expect(loaded.pages.length, pageCount);
    expect(
      loaded.pages.map((p) => p.pageNumber).toList(),
      List.generate(pageCount, (i) => i + 1),
    );

    // Serve real decodable page images so the render shows loaded
    // pages, not error tiles. Three solid colours, cycled by page.
    final pngs = await tester.runAsync(() async => [
          await _solidPng(390, 585, const ui.Color(0xFF0F766E)),
          await _solidPng(390, 585, const ui.Color(0xFF92400E)),
          await _solidPng(390, 585, const ui.Color(0xFF6B21A8)),
        ]);
    final pageImages = pngs!;
    ImageScraper.instance.testClient = MockClient((request) async {
      final seg = request.url.pathSegments.last;
      final n = int.tryParse(seg.split('.').first) ?? 1;
      return http.Response.bytes(
        pageImages[(n - 1) % pageImages.length],
        200,
        headers: {'content-type': 'image/png'},
      );
    });

    final store = await _readyStore(
      tester,
      fake: fake,
      prefs: {'xcomix_adult': '1', 'xcomix_reader_mode': 'webtoon'},
    );
    await tester.runAsync(() async {
      await DownloadManager.instance.init();
    });
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: ReaderScreen(
            manga: manga,
            chapter: chapter,
            allChapters: [chapter],
          ),
        ),
      ),
    );
    // Settle the page loads: alternate real-time windows and fake
    // pumps. The load chain (platform channel, file IO, MockClient
    // fetch, image decode) has stages gated on each zone in turn —
    // one big runAsync window leaves the capture showing an empty
    // black page area (same lesson as
    // landing_screenshots_test.dart's reader shot, which alternates
    // the same way). Stop as soon as page 1 is decoded + cached
    // (ImageCache keepAlive) AND the background loader has finished:
    // v1.6.2 shows "Loaded X / Y" in the bottom bar while pages are
    // still arriving, and this golden is named "fully loaded" — the
    // capture must wait for the label to disappear (all 21 pages
    // loaded, bar back to its unlabelled layout) or the shot bakes
    // the in-progress label in. Cap at 120 rounds so a stuck load
    // still ends the test instead of hanging it (the loader moves
    // ~1 page per 3 rounds through the zone alternation, so 21 pages
    // need ~70 rounds).
    const firstPage = ScrapedImageProvider(
        'https://pages.invalid/nh/694949/1.jpg');
    var painted = false;
    var fullyLoaded = false;
    for (var i = 0; i < 120 && !fullyLoaded; i++) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      await tester.pump(const Duration(milliseconds: 500));
      painted = PaintingBinding.instance.imageCache
          .statusForKey(firstPage)
          .keepAlive;
      fullyLoaded = painted &&
          find.textContaining('Loaded').evaluate().isEmpty;
    }
    expect(painted, isTrue,
        reason: 'page 1 must decode before the golden is captured');

    // Loaded, not errored: pages render, no chapter-level Retry.
    expect(find.byType(ReaderPageImage), findsWidgets);
    expect(find.widgetWithText(NeonButton, 'Retry'), findsNothing);
    expect(find.textContaining("Couldn't load this chapter"), findsNothing);
    expect(find.textContaining('Loading timed out'), findsNothing);

    await expectLater(
      find.byType(ReaderScreen),
      matchesGoldenFile('goldens/v150/adult_chapter_loaded.png'),
    );
    await _settleStore(tester, store);
  }, timeout: const Timeout(Duration(minutes: 2)));
}
