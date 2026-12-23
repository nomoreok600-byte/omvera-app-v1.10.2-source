// v1.7.8 downloads UI organization (user verdict on v1.7.7: "These
// things are not organized perfect, the download screen look so
// small the buttons are not organized").
//
// Renders at true phone width (390x844) in BOTH Safe and Adult
// accents: Downloads tab populated, detail selection mode. Goldens
// under test/goldens/v178/ — VIEW them after --update-goldens.
// Also asserts the organization mechanically: selection chips are
// equal height and equal width per row, storage-card buttons are
// equal height, the Download action sits in a sticky bottom bar,
// and the Library Downloads tab no longer shows Continue Reading
// squeezing it from above.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/downloads.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/detail.dart';
import 'package:xcomix/screens/downloads.dart';
import 'package:xcomix/screens/library.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

import 'audit_part2_harness.dart';

Widget _shell(AppStore store, Widget home, {required bool adult}) {
  return ChangeNotifierProvider<AppStore>.value(
    value: store,
    child: MaterialApp(
      theme: XcomixTheme.themeFor(adult),
      home: home,
    ),
  );
}

Future<void> _golden(WidgetTester tester, String name, Finder finder) async {
  // Asset-backed fallback covers decode in real async.
  await tester.runAsync(() async {
    await Future<void>.delayed(const Duration(milliseconds: 300));
  });
  await tester.pump();
  await auditSettleFrames(tester);
  await expectLater(finder, matchesGoldenFile('goldens/v178/$name.png'));
}

DownloadedChapter _ch({
  required String mangaId,
  required String title,
  required String slug,
  required String chapterId,
  required String number,
  required int mb,
  required DateTime at,
  bool adult = false,
}) {
  return DownloadedChapter(
    mangaId: mangaId,
    mangaTitle: title,
    mangaSlug: slug,
    coverUrl: '',
    chapterId: chapterId,
    chapterNumber: number,
    chapterTitle: '$title $number',
    bytes: mb * 1024 * 1024,
    downloadedAt: at,
    pageCount: 40,
    isAdult: adult,
    mangaSource: 'katana',
    mangaSourceUrl: 'https://example.invalid/manga/$slug',
  );
}

MangaDetail _detail({required bool adult}) {
  final manga = Manga(
    id: adult ? 'm-adult-series' : 'm-seventh-prince',
    slug: adult ? 'adult-series' : 'the-seventh-prince-wants-to-bail',
    title: adult ? 'Ember Court Chronicles' : 'The Seventh Prince Wants to Bail',
    coverUrl: '',
    status: 'Ongoing',
    type: 'Manhwa',
    isAdult: adult,
  );
  return MangaDetail(
    manga: manga,
    genres: const [],
    chapters: [
      for (var i = 1; i <= 34; i++)
        Chapter(
          id: '${manga.id}-ch-$i',
          mangaId: manga.id,
          number: '$i',
          title: '${manga.title} $i',
        ),
    ],
    author: '',
    synopsis: 'A short synopsis for the render.',
    ratingCount: 0,
  );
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

    tmpDocs = await Directory.systemTemp.createTemp('xcomix-v178-');
    PathProviderPlatform.instance = AuditPathProvider(tmpDocs.path);
    HttpOverrides.global = AuditHttpOverrides();

    // Seed BEFORE any DownloadsScreen pumps (manager caches init).
    // One Safe series like the user's screenshot (1 chapter, ~17 MB)
    // plus a multi-chapter Safe series, and one Adult series.
    await seedDownloads(tmpDocs.path, [
      _ch(
        mangaId: 'm-hero',
        title: 'The Hero Cannot Rest',
        slug: 'the-hero-cannot-rest',
        chapterId: 'hero-ch-1',
        number: '1',
        mb: 17,
        at: DateTime(2026, 12, 12, 10),
      ),
      for (var i = 1; i <= 3; i++)
        _ch(
          mangaId: 'm-seventh-prince',
          title: 'The Seventh Prince Wants to Bail',
          slug: 'the-seventh-prince-wants-to-bail',
          chapterId: 'm-seventh-prince-ch-$i',
          number: '$i',
          mb: 9,
          at: DateTime(2026, 12, 12, 9, i),
        ),
      for (var i = 1; i <= 2; i++)
        _ch(
          mangaId: 'm-adult-series',
          title: 'Ember Court Chronicles',
          slug: 'adult-series',
          chapterId: 'm-adult-series-ch-$i',
          number: '$i',
          mb: 11,
          at: DateTime(2026, 12, 12, 11, i),
          adult: true,
        ),
    ]);
  });

  tearDownAll(() {
    HttpOverrides.global = null;
  });

  Future<void> pumpDownloads(WidgetTester tester, {required bool adult}) async {
    auditSetPhone(tester);
    await initDownloadsForTest(tester);
    await tester.pumpWidget(_shell(
      AuditStore(adult: adult),
      const Scaffold(body: DownloadsScreen()),
      adult: adult,
    ));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    // Local cover files decode in real async; give them windows so
    // the golden shows the cover, not the empty slot.
  }

  testWidgets('v178 downloads populated — safe', (tester) async {
    await pumpDownloads(tester, adult: false);
    expect(find.text('The Hero Cannot Rest'), findsOneWidget);
    expect(find.text('DOWNLOADED SERIES'), findsOneWidget);
    // Storage actions: equal height, organized pair.
    final deleteRead = tester.getSize(find
        .ancestor(of: find.text('Delete read'), matching: find.byType(InkWell))
        .first);
    final deleteAll = tester.getSize(find
        .ancestor(of: find.text('Delete all'), matching: find.byType(InkWell))
        .first);
    expect(deleteRead.height, 44);
    expect(deleteAll.height, deleteRead.height);
    expect(deleteAll.width, closeTo(deleteRead.width, 1));
    await _golden(tester, 'downloads-populated-safe',
        find.byType(DownloadsScreen));
  });

  testWidgets('v178 downloads populated — adult', (tester) async {
    await pumpDownloads(tester, adult: true);
    expect(find.text('Ember Court Chronicles'), findsOneWidget);
    expect(find.text('The Hero Cannot Rest'), findsNothing);
    await _golden(tester, 'downloads-populated-adult',
        find.byType(DownloadsScreen));
  });

  testWidgets('v178/v186 library downloads tab: header stays, no slider',
      (tester) async {
    auditSetPhone(tester);
    await initDownloadsForTest(tester);
    final store = AuditStore(
      bookmarks: [auditBookmark('One Piece')],
      history: [(manga: auditBookmark('One Piece'), chapterId: 'ch-1')],
    );
    await tester.runAsync(() => store.init());
    await tester.pumpWidget(_shell(
      store,
      const Scaffold(body: LibraryScreen()),
      adult: false,
    ));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    // v1.8.6: no Continue Reading slider anywhere in Library;
    // header buttons switch tabs and stay on Downloads.
    expect(find.text('Continue Reading'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('library-tab-Downloads')));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(seconds: 11));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    await tester.pump();
    expect(find.text('Continue Reading'), findsNothing);
    expect(find.byKey(const ValueKey('library-tab-Bookmarks')),
        findsOneWidget);
    expect(find.text('DOWNLOADED SERIES'), findsOneWidget);
    await _golden(
        tester, 'library-downloads-tab-safe', find.byType(LibraryScreen));
  });

  Future<void> pumpSelection(WidgetTester tester,
      {required bool adult}) async {
    auditSetPhone(tester);
    await initDownloadsForTest(tester);
    final detail = _detail(adult: adult);
    final store = AuditStore(adult: adult);
    await tester.runAsync(() => store.init());
    await tester.pumpWidget(_shell(
      store,
      DetailScreen(manga: detail.manga, initialDetail: detail),
      adult: adult,
    ));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.scrollUntilVisible(
      find.byKey(const Key('detail-select-chapters')),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byKey(const Key('detail-select-chapters')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  void expectChipGrid(WidgetTester tester) {
    Size chipSize(String label) => tester.getSize(find
        .ancestor(of: find.text(label), matching: find.byType(InkWell))
        .first);
    final row1 = ['Select all', 'Deselect all', 'Unread only']
        .map(chipSize)
        .toList();
    final row2 = ['Not downloaded', 'Range'].map(chipSize).toList();
    for (final s in [...row1, ...row2]) {
      expect(s.height, 44, reason: 'every chip the same height');
    }
    expect(row1[1].width, closeTo(row1[0].width, 1));
    expect(row1[2].width, closeTo(row1[0].width, 1));
    expect(row2[1].width, closeTo(row2[0].width, 1));
    // Sticky bottom bar carries the action, disabled with no selection.
    expect(find.text('No chapters selected'), findsOneWidget);
    expect(find.text('Download'), findsOneWidget);
  }

  testWidgets('v178 selection mode — safe', (tester) async {
    await pumpSelection(tester, adult: false);
    expect(find.text('Select chapters to download'), findsOneWidget);
    expectChipGrid(tester);
    await tester.tap(find.text('Select all'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    // 34 chapters, 3 already downloaded -> 31 selectable.
    expect(find.text('Download (31)'), findsOneWidget);
    await _golden(
        tester, 'selection-mode-safe', find.byType(DetailScreen));
  });

  testWidgets('v178 selection mode — adult', (tester) async {
    await pumpSelection(tester, adult: true);
    expect(find.text('Select chapters to download'), findsOneWidget);
    expectChipGrid(tester);
    await tester.tap(find.text('Unread only'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.textContaining('Download ('), findsOneWidget);
    await _golden(
        tester, 'selection-mode-adult', find.byType(DetailScreen));
  });
}
