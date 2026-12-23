/// v1.8.7 chapter pagination: 25 per page, range chips, resume
/// page targeting, sort flip, selection across pages, short series
/// shows no pagination UI.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/detail.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

MangaDetail _detail(int chapters) {
  final manga = makeManga(
    source: 'mangatown',
    sourceUrl: 'https://www.mangatown.com/manga/long_series',
    title: 'Long Series',
    status: 'Ongoing',
    type: 'Manga',
    genres: const ['Action'],
  );
  return MangaDetail(
    manga: manga,
    genres: const [],
    chapters: List<Chapter>.generate(
      chapters,
      (i) => Chapter(
        id: '${manga.sourceUrl}/c${i + 1}',
        mangaId: manga.id,
        number: '${i + 1}',
        title: 'Chapter ${i + 1}',
      ),
    ),
    author: 'Author',
    synopsis: 'Synopsis.',
    ratingCount: 0,
  );
}

class _Source implements SourceClient {
  final MangaDetail canned;
  _Source(this.canned);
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

class _Store extends AppStore {
  final CatalogService _fake;
  final String lastReadId;
  _Store(MangaDetail canned, {this.lastReadId = ''})
      : _fake = CatalogService(
          safeSources: [_Source(canned)],
          adultSources: [_Source(canned)],
        );
  @override
  CatalogService get catalog => _fake;
  @override
  String lastReadChapterIdForTitle(Manga wanted) => lastReadId;
}

AppStore? _activeStore;

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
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
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null,
    );
  });

  Future<void> pumpDetail(
    WidgetTester tester,
    MangaDetail canned, {
    String lastReadId = '',
  }) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = _Store(canned, lastReadId: lastReadId);
    _activeStore = store;
    await store.init();
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: DetailScreen(manga: canned.manga),
        ),
      ),
    );
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 200));
      if (find.textContaining('chapters').evaluate().isNotEmpty) break;
    }
    await tester.pump(const Duration(milliseconds: 600));
  }

  Future<void> scrollToChapters(WidgetTester tester) async {
    await tester.scrollUntilVisible(
      find.byKey(const Key('detail-chapter-page-slider')),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump(const Duration(milliseconds: 600));
  }

  Future<void> finish(WidgetTester tester) async {
    _activeStore?.dispose();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 90));
  }

  testWidgets('292 chapters: 25/page, range chips, next/prev, jump',
      (tester) async {
    await pumpDetail(tester, _detail(292));
    await scrollToChapters(tester);
    // Newest-first default: page 1 is chapters 292-268.
    expect(find.text('292-268'), findsWidgets);
    expect(find.text('Page 1 of 12'), findsWidgets);
    expect(find.text('Chapter 292'), findsWidgets);
    expect(find.text('Chapter 267'), findsNothing);
    // Next page.
    await tester.tap(find.byKey(const Key('detail-chapter-page-next')).first);
    await tester.pump(const Duration(milliseconds: 700));
    expect(find.text('Page 2 of 12'), findsWidgets);
    expect(find.text('Chapter 267'), findsWidgets);
    expect(find.text('Chapter 292'), findsNothing);
    // Jump to chapter 10 -> last page (newest-first).
    await tester.enterText(
        find.byKey(const Key('detail-chapter-jump')).first, '10');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump(const Duration(milliseconds: 700));
    expect(find.text('Page 12 of 12'), findsWidgets);
    expect(find.text('Chapter 10'), findsWidgets);
    await finish(tester);
  });

  testWidgets('resume opens on the page containing last-read chapter',
      (tester) async {
    final canned = _detail(292);
    // Last read chapter 100: newest-first index 192 -> page 8 (index 7).
    await pumpDetail(tester, canned,
        lastReadId: '${canned.manga.sourceUrl}/c100');
    await scrollToChapters(tester);
    expect(find.text('Page 8 of 12'), findsWidgets);
    await tester.scrollUntilVisible(find.text('Chapter 100'), 300,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('Chapter 100'), findsWidgets);
    await finish(tester);
  });

  testWidgets('sort flip: oldest-first ranges 1-25 and page resets',
      (tester) async {
    await pumpDetail(tester, _detail(292));
    await scrollToChapters(tester);
    await tester.ensureVisible(find.byKey(const Key('detail-chapter-sort')));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byKey(const Key('detail-chapter-sort')));
    await tester.pump(const Duration(milliseconds: 700));
    await scrollToChapters(tester);
    expect(find.text('1-25'), findsWidgets);
    expect(find.text('Page 1 of 12'), findsWidgets);
    expect(find.text('Chapter 1'), findsWidgets);
    expect(find.text('Chapter 26'), findsNothing);
    await finish(tester);
  });

  testWidgets('selection works across pages with honest count',
      (tester) async {
    await pumpDetail(tester, _detail(292));
    await scrollToChapters(tester);
    await tester
        .ensureVisible(find.byKey(const Key('detail-select-chapters')));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byKey(const Key('detail-select-chapters')));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.scrollUntilVisible(find.text('Chapter 292'), 200,
        scrollable: find.byType(Scrollable).first);
    await tester.tap(find.text('Chapter 292').first);
    await tester.pump(const Duration(milliseconds: 400));
    await tester
        .ensureVisible(find.byKey(const Key('detail-chapter-page-next')).first);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byKey(const Key('detail-chapter-page-next')).first);
    await tester.pump(const Duration(milliseconds: 700));
    expect(find.text('Page 2 of 12'), findsWidgets);
    await tester.scrollUntilVisible(find.text('Chapter 267'), 200,
        scrollable: find.byType(Scrollable).first);
    await tester.tap(find.text('Chapter 267').first);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('2 selected'), findsWidgets);
    await finish(tester);
  });

  testWidgets('short series shows no pagination UI', (tester) async {
    await pumpDetail(tester, _detail(20));
    await tester.scrollUntilVisible(
      find.text('Chapter 20'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byKey(const Key('detail-chapter-page-slider')), findsNothing);
    expect(find.byKey(const Key('detail-chapter-jump')), findsNothing);
    await finish(tester);
  });
}
