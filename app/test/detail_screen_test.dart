/// Visual verification for the Detail screen (v1.4.1).
///
/// The user sent a screenshot of "Berserk of Gluttony" with three
/// defects: (1) the hero was a huge black void with a tiny logo tile
/// (the cover had failed to load); (2) "Download series (1/96)" was
/// clipped at the right edge; (3) the two big buttons were cyan→
/// magenta gradients ("shabby").
///
/// What changed:
/// - The cover failure was the http:// cleartext bug (the title is a
///   MangaTown title; its cover is an fmcdn URL that was http:// on
///   v1.3.2 and is upgraded to https:// by v1.4.1). The probe in
///   probe_berserk_test.dart verified it fetches HTTP 200 live.
/// - The hero now has a deliberate branded fallback (_heroFallback):
///   a dark panel with a giant watermark initial + large logo mark
///   filling the whole 400px hero, so the screen looks designed with
///   or without a cover.
/// - The download label is shorter ("Download 1/96") and NeonButton
///   ellipsizes instead of clipping.
/// - NeonButton / NeonPill / nav / badges are solid crimson now —
///   the gradient chrome was removed app-wide (see fx.dart).
///
/// This test renders the detail screen twice and goldens it:
/// (a) with an empty cover URL — the hero fallback must fill the
///     hero, the download button must read "Download 1/96", and
///     the primary buttons must be solid crimson;
/// (b) with the real cover URL — the cover must actually load (real
///     HTTP via HttpOverrides.runZoned; the test binding stubs
///     HttpClient to 400 by default), the fallback must NOT appear,
///     and the buttons must be solid crimson.
///
/// Goldens are viewed with human eyes before the release is called
/// done — a golden passing only means the pixels didn't change.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/downloads.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/detail.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';
import 'package:xcomix/fx.dart';
import 'package:xcomix/image_scraper.dart';

/// The real Berserk of Gluttony cover (MangaTown / fmcdn) — verified
/// HTTP 200 live from the VM. Used only by the with-cover test.
const _berserkCover =
    'https://fmcdn.mangahere.com/store/manga/29411/ocover.jpg?token=16335c4f4a3f632f9b5fb04fb9a04d39dd9b4f3c&ttl=1794243600&v=1548054889';

MangaDetail _berserkDetail({required String coverUrl}) {
  final manga = makeManga(
    source: 'mangatown',
    sourceUrl: 'https://www.mangatown.com/manga/berserk_of_gluttony',
    title: 'Berserk of Gluttony',
    coverUrl: coverUrl,
    status: 'Ongoing',
    type: 'Manga',
    genres: ['Action', 'Adventure', 'Fantasy'],
  );
  final chapters = List<Chapter>.generate(
    96,
    (i) => Chapter(
      id: '${manga.sourceUrl}/c${(i + 1).toString().padLeft(3, '0')}',
      mangaId: manga.id,
      number: '${i + 1}',
      title: 'Chapter ${i + 1}',
    ),
  );
  return MangaDetail(
    manga: manga,
    genres: const [],
    chapters: chapters,
    author: 'Daisuke Takino',
    synopsis: 'Fate Graphite has a skill that everyone calls useless: '
        'Gluttony. It makes him constantly hungry — and when he kills, '
        'he devours the souls of his victims and grows stronger.',
    ratingCount: 0,
  );
}

class _DetailSource implements SourceClient {
  final MangaDetail canned;
  _DetailSource(this.canned);

  @override
  String get key => 'mangatown';
  @override
  String get origin => 'https://www.mangatown.com';
  @override
  bool get isAdult => false;
  @override
  String get defaultType => 'Manga';

  @override
  Future<List<ListItem>> latest({int page = 1}) async => [];
  @override
  Future<List<ListItem>> popular() async => [];
  @override
  Future<List<ListItem>> completed({int page = 1}) async => [];
  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async => [];
  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async =>
      [];
  @override
  Future<List<Genre>> genreList() async => [];
  @override
  Future<MangaDetail> detail(String detailUrl) async => canned;
  @override
  Future<List<String>> chapterPages(String chapterUrl, String mangaUrl) async =>
      [];
}

class _DetailStore extends AppStore {
  final CatalogService _fake;
  _DetailStore(MangaDetail canned)
      : _fake = CatalogService(
          safeSources: [_DetailSource(canned)],
          adultSources: [_DetailSource(canned)],
        );

  @override
  CatalogService get catalog => _fake;
}

class _FakePathProvider extends PathProviderPlatform {
  final String docsPath;
  _FakePathProvider(this.docsPath);

  @override
  Future<String?> getApplicationDocumentsPath() async => docsPath;

  @override
  Future<String?> getTemporaryPath() async => docsPath;
}

const _onePxPngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';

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
    // Seed ONE downloaded chapter (chapter 1) so the action row reads
    // "Download 1/96" — the label that must fit in full (the user's
    // "Download series (1/96)" clipped, "Download (1/96)" ellipsized).
    tmpDocs = await Directory.systemTemp.createTemp('xcomix-detail-test-');
    PathProviderPlatform.instance = _FakePathProvider(tmpDocs.path);
    final detail = _berserkDetail(coverUrl: '');
    final chapter = detail.chapters.first;
    final dirName = sha256.convert(utf8.encode(chapter.id)).toString();
    final chapterDir = Directory(
        '${tmpDocs.path}/downloads/${detail.manga.slug}/$dirName');
    await chapterDir.create(recursive: true);
    final png = base64Decode(_onePxPngBase64);
    await File('${chapterDir.path}/page_001.jpg').writeAsBytes(png);
    final entry = DownloadedChapter(
      mangaId: detail.manga.id,
      mangaTitle: detail.manga.title,
      mangaSlug: detail.manga.slug,
      coverUrl: '',
      chapterId: chapter.id,
      chapterNumber: chapter.number,
      chapterTitle: chapter.title,
      bytes: png.length,
      downloadedAt: DateTime.now(),
      pageCount: 1,
      isAdult: false,
      mangaSource: 'mangatown',
      mangaSourceUrl: detail.manga.sourceUrl,
    );
    final indexFile = File('${tmpDocs.path}/downloads/index.json');
    await indexFile.create(recursive: true);
    await indexFile.writeAsString(jsonEncode({
      'version': 1,
      'chapters': [entry.toJson()],
      'partial': [],
    }));
    await DownloadManager.instance.init();
  });

  Future<AppStore> readyStore(MangaDetail canned) async {
    final store = _DetailStore(canned);
    await store.init();
    return store;
  }

  /// Settle async work so no timer is left pending at teardown:
  /// real time for DNS probes and real network requests, fake time
  /// past their timeouts (the with-cover test runs real HTTP, so the
  /// comments fetch can leave a long timeout timer behind).
  Future<void> settle(WidgetTester tester, AppStore store) async {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(seconds: 2));
    });
    await tester.pump(const Duration(seconds: 20));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(seconds: 2));
    });
    await tester.pump(const Duration(seconds: 20));
    store.dispose();
  }

  /// The primary action buttons must be SOLID crimson — no gradient
  /// fill anywhere on them.
  void expectSolidCrimsonButtons(WidgetTester tester) {
    final buttons = find.byType(NeonButton).evaluate();
    expect(buttons, isNotEmpty, reason: 'detail must show action buttons');
    for (final e in buttons) {
      final boxes = find
          .descendant(of: find.byWidget(e.widget), matching: find.byType(DecoratedBox))
          .evaluate();
      for (final b in boxes) {
        final d = (b.widget as DecoratedBox).decoration;
        if (d is BoxDecoration) {
          expect(d.gradient, isNull,
              reason: 'NeonButton must not use a gradient fill');
        }
      }
    }
    // The wide primary carries the solid crimson fill (v1.8.3: the
    // bookmark/download squares are tinted glass, not NeonButtons).
    var crimsonFills = 0;
    for (final e in buttons) {
      final boxes = find
          .descendant(of: find.byWidget(e.widget), matching: find.byType(DecoratedBox))
          .evaluate();
      for (final b in boxes) {
        final d = (b.widget as DecoratedBox).decoration;
        if (d is BoxDecoration && d.color == XcomixTheme.crimson) {
          crimsonFills++;
        }
      }
    }
    expect(crimsonFills, greaterThanOrEqualTo(1),
        reason: 'the primary action button must be solid crimson');
  }

  testWidgets('detail without a cover: branded hero, fitting label',
      (tester) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final canned = _berserkDetail(coverUrl: '');
    final store = await readyStore(canned);
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: DetailScreen(manga: canned.manga),
        ),
      ),
    );
    var loaded = false;
    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(milliseconds: 200));
      if (find.text('Start Reading').evaluate().isNotEmpty) {
        loaded = true;
        break;
      }
    }
    expect(loaded, isTrue, reason: 'detail must load with 1/96 downloaded');
    // The hero fallback fills the hero deliberately: the branded
    // XCOMIX mark is on screen, and the title is readable.
    expect(find.bySemanticsLabel('Omvera'), findsOneWidget);
    expect(find.text('Berserk of Gluttony'), findsWidgets);
    // v1.8.3 action row: [Start Reading][bookmark][download] in one
    // aligned row; bookmark/download are icon squares carrying
    // their old labels as semantics, download shows a 1/96 badge.
    expect(find.byKey(const Key('detail-action-row')), findsOneWidget);
    expect(find.bySemanticsLabel('Add to library'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp(r'Download 1/96')), findsOneWidget);
    expect(find.text('1/96'), findsOneWidget);
    expect(find.text('Start Reading'), findsOneWidget);
    final readRect =
        tester.getRect(find.byKey(const Key('detail-read-button')));
    final bookmarkRect =
        tester.getRect(find.byKey(const Key('detail-bookmark-button')));
    final downloadRect =
        tester.getRect(find.byKey(const Key('detail-download-button')));
    expect(readRect.height, 56);
    expect(bookmarkRect.size, const Size(56, 56));
    expect(downloadRect.size, const Size(56, 56));
    expect(bookmarkRect.top, readRect.top);
    expect(downloadRect.top, readRect.top);
    expect(bookmarkRect.left - readRect.right, 10);
    expect(downloadRect.left - bookmarkRect.right, 10);
    expect(find.text('96 chapters'), findsOneWidget);
    // No overflow anywhere on the screen.
    expect(tester.takeException(), isNull);
    expectSolidCrimsonButtons(tester);
    await expectLater(
      find.byType(DetailScreen),
      matchesGoldenFile('goldens/detail_no_cover.png'),
    );
    await settle(tester, store);
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('detail with a real cover: cover loads, no fallback',
      (tester) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final canned = _berserkDetail(coverUrl: _berserkCover);
    final store = await readyStore(canned);
    // Real HTTP: the test binding stubs HttpClient to 400 for every
    // request (setupHttpOverrides). Restore the real client for this
    // test by clearing the global overrides — then put the mock back
    // afterwards so later tests in this file keep the stub.
    // (HttpOverrides.runZoned with createHttpClient: (_) => HttpClient()
    // does NOT work: HttpClient() consults the current overrides,
    // which would recurse forever.)
    final mockOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() {
      HttpOverrides.global = mockOverrides;
    });
    // Prime the image cache BEFORE the real tree pumps: a hero image
    // stream created in the fake-async zone stalls its fetch + decode
    // forever (and precacheImage later deadlocks awaiting it). A warm
    // cache makes the hero load synchronously from the cache on its
    // first build.
    late BuildContext warmCtx;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (c) {
            warmCtx = c;
            return const SizedBox();
          },
        ),
      ),
    );
    await tester.runAsync(() async {
      await precacheImage(
          ScrapedImageProvider(_berserkCover, cacheWidth: 720), warmCtx);
    });
    try {
      await tester.pumpWidget(
        ChangeNotifierProvider<AppStore>.value(
          value: store,
          child: MaterialApp(
            theme: XcomixTheme.themeFor(false),
            home: DetailScreen(manga: canned.manga),
          ),
        ),
      );
      var loaded = false;
      for (var i = 0; i < 15; i++) {
        await tester.pump(const Duration(milliseconds: 200));
        if (find.text('Start Reading').evaluate().isNotEmpty) {
          loaded = true;
          break;
        }
      }
      expect(loaded, isTrue, reason: 'detail must load');
      // The cover was warmed into the image cache before the tree
      // pumped, so the hero should show decoded pixels on the first
      // pumps. (Check pixels, not just "no fallback text": the text is
      // also absent while the cover is still loading.)
      bool heroHasPixels() {
        for (final e in find.byType(Image).evaluate()) {
          final img = e.widget as Image;
          if (img.image is ScrapedImageProvider) {
            final raws = find
                .descendant(
                    of: find.byWidget(img), matching: find.byType(RawImage))
                .evaluate();
            return raws.isNotEmpty &&
                (raws.first.widget as RawImage).image != null;
          }
        }
        return false;
      }

      var coverShown = false;
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 500));
        if (heroHasPixels()) {
          coverShown = true;
          break;
        }
      }
      // ignore: avoid_print
      print('DETAIL WITH-COVER: coverShown=$coverShown '
          'images=${find.byType(Image).evaluate().length}');
      expect(coverShown, isTrue,
          reason: 'the real cover must decode and paint');
      // The cover loaded: the branded fallback mark is NOT on screen,
      // and the hero image is in the tree.
      expect(find.bySemanticsLabel('Omvera'), findsNothing);
      expect(find.byType(Image), findsWidgets);
      expect(tester.takeException(), isNull);
      expectSolidCrimsonButtons(tester);
      await expectLater(
        find.byType(DetailScreen),
        matchesGoldenFile('goldens/detail_with_cover.png'),
      );
    } finally {
      HttpOverrides.global = mockOverrides;
    }
    await settle(tester, store);
  }, timeout: const Timeout(Duration(minutes: 2)));
}
