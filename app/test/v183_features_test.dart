// v1.8.3 feature tests: similar-series ranking, reading stats,
// reader settings/zoom logic, and the chapter-comments sheet.
//
// Pure-logic groups pin the rules that must never regress:
//  - similar series never crosses the Safe/Adult partition, never
//    repeats the current series or a duplicate title, and ranks
//    shared genres first;
//  - the streak counts consecutive days ending today/yesterday and
//    breaks honestly; stats are account-keyed and per-flush capped;
//  - brightness/gap/speed clamp to their ranges; double-tap zoom
//    keeps the tapped point stationary.
// The widget test drives the real chapter-comments sheet layout
// (pinned header/composer, scrolling list) against a mock backend.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/comments.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/reader_settings.dart';
import 'package:xcomix/reading_stats.dart';
import 'package:xcomix/similar_series.dart';
import 'package:xcomix/social_api.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

Manga _manga(
  String id,
  String title, {
  bool adult = false,
  String type = 'Manga',
  List<String> genres = const [],
  String cover = 'https://example.com/c.jpg',
}) =>
    Manga(
      id: id,
      slug: id,
      title: title,
      coverUrl: cover,
      status: 'Ongoing',
      type: type,
      isAdult: adult,
      genres: genres,
    );

class _LoggedInStore extends AppStore {
  @override
  bool get loggedIn => true;
}

void main() {
  group('rankSimilarSeries', () {
    final current = _manga('a--one', 'One Piece-ish',
        genres: ['Action', 'Adventure']);

    test('partition is absolute in both directions', () {
      final safe = rankSimilarSeries(
        current: current,
        currentGenres: ['Action'],
        candidates: [
          _manga('b--adult', 'Adult Twin', adult: true, genres: ['Action']),
          _manga('b--safe', 'Safe Twin', genres: ['Action']),
        ],
      );
      expect(safe.map((m) => m.id), ['b--safe']);

      final adultCurrent =
          _manga('a--adult', 'Adult One', adult: true, genres: ['Action']);
      final adult = rankSimilarSeries(
        current: adultCurrent,
        currentGenres: ['Action'],
        candidates: [
          _manga('b--safe', 'Safe Twin', genres: ['Action']),
          _manga('b--adult', 'Adult Twin', adult: true, genres: ['Action']),
        ],
      );
      expect(adult.map((m) => m.id), ['b--adult']);
    });

    test('excludes current series and duplicate titles/ids', () {
      final ranked = rankSimilarSeries(
        current: current,
        currentGenres: ['Action', 'Adventure'],
        candidates: [
          _manga('a--one', 'One Piece-ish', genres: ['Action']),
          _manga('x--copy', 'one piece-ish', genres: ['Action']),
          _manga('x--two', 'Two', genres: ['Action']),
          _manga('x--two', 'Two Again', genres: ['Action']),
          _manga('x--three', 'Two', genres: ['Action']),
        ],
      );
      expect(ranked.map((m) => m.id), ['x--two']);
    });

    test('shared genres outrank type-only matches; noise dropped', () {
      final ranked = rankSimilarSeries(
        current: current,
        currentGenres: ['Action', 'Adventure'],
        candidates: [
          _manga('x--type', 'Type Only', genres: ['Romance']),
          _manga('x--both', 'Both Genres',
              genres: ['Action', 'Adventure']),
          _manga('x--one', 'One Genre', type: 'Novel', genres: ['Action']),
          _manga('x--noise', 'Noise', type: 'Novel', genres: ['Romance'],
              cover: ''),
        ],
      );
      expect(ranked.map((m) => m.id), ['x--both', 'x--one', 'x--type']);
    });
  });

  group('ReadingStats', () {
    test('streak: today, yesterday-grace, broken', () {
      final now = DateTime(2026, 12, 13, 10);
      ReadingStats withDays(List<String> days) =>
          ReadingStats(activeDays: days.toSet());
      expect(
          withDays(['2026-12-11', '2026-12-12', '2026-12-13'])
              .streak(now: now),
          3);
      expect(withDays(['2026-12-11', '2026-12-12']).streak(now: now), 2);
      expect(withDays(['2026-12-10', '2026-12-11']).streak(now: now), 0);
      expect(withDays([]).streak(now: now), 0);
    });

    test('formatTotal', () {
      expect(ReadingStats.formatTotal(0), '0m');
      expect(ReadingStats.formatTotal(30), '<1m');
      expect(ReadingStats.formatTotal(45 * 60), '45m');
      expect(ReadingStats.formatTotal(3 * 3600 + 20 * 60), '3h 20m');
      expect(ReadingStats.formatTotal(2 * 86400 + 4 * 3600), '2d 4h');
    });

    test('account keying never mixes accounts', () {
      expect(ReadingStatsStore.accountKey(null, false), 'guest');
      expect(
          ReadingStatsStore.accountKey({'id': 7, 'email': 'a@b.c'}, true),
          'u:7');
      expect(ReadingStatsStore.accountKey({'email': 'A@B.c'}, true),
          'e:a@b.c');
      expect(ReadingStatsStore.accountKey({'username': 'Rifat'}, true),
          'n:rifat');
      expect(ReadingStatsStore.accountKey({'id': 7}, false), 'guest');
    });

    test('record/load round-trip with per-flush cap', () async {
      SharedPreferences.setMockInitialValues({});
      final now = DateTime(2026, 12, 13, 10);
      await ReadingStatsStore.record('u:1',
          seconds: 99999, chapterId: 'ch-1', now: now);
      await ReadingStatsStore.record('u:1',
          seconds: 60, chapterId: 'ch-1', now: now);
      final stats = await ReadingStatsStore.load('u:1');
      expect(stats.totalSeconds, 660); // 600 cap + 60
      expect(stats.chaptersTracked, 1);
      expect(stats.streak(now: now), 1);
      final other = await ReadingStatsStore.load('u:2');
      expect(other.totalSeconds, 0);
    });
  });

  group('ReaderSettings + ReaderZoom', () {
    test('clamps and defaults', () {
      expect(ReaderSettings.clampBrightness(null), 1.0);
      expect(ReaderSettings.clampBrightness(0.01), 0.25);
      expect(ReaderSettings.clampBrightness(2), 1.0);
      expect(ReaderSettings.clampPageGap(null), 0);
      expect(ReaderSettings.clampPageGap(99), 32);
      expect(ReaderSettings.clampAutoScrollSpeed(null), 60);
      expect(ReaderSettings.clampAutoScrollSpeed(1), 20);
      expect(ReaderSettings.clampAutoScrollSpeed(999), 200);
      expect(ReaderSettings.dimOpacity(1.0), 0);
      expect(ReaderSettings.dimOpacity(0.25), closeTo(0.615, 0.001));
    });

    test('paged auto-advance interval: slow ~12s, fast ~3s', () {
      expect(ReaderSettings.autoAdvanceInterval(20).inSeconds, 12);
      expect(ReaderSettings.autoAdvanceInterval(200).inSeconds, 3);
    });

    test('double-tap zoom keeps the tapped point stationary', () {
      const focal = Offset(120, 300);
      final m = ReaderZoom.doubleTapMatrix(
          currentScale: 1, tap: focal, viewport: const Size(390, 844));
      expect(ReaderZoom.scaleOf(m), ReaderZoom.doubleTapScale);
      final mapped = MatrixUtils.transformPoint(m, focal);
      expect(mapped.dx, closeTo(focal.dx, 0.001));
      expect(mapped.dy, closeTo(focal.dy, 0.001));
      // Second double-tap returns to 1x identity.
      final back = ReaderZoom.doubleTapMatrix(
          currentScale: ReaderZoom.doubleTapScale,
          tap: focal,
          viewport: const Size(390, 844));
      expect(ReaderZoom.scaleOf(back), 1);
      expect(ReaderZoom.isZoomed(1), isFalse);
      expect(ReaderZoom.isZoomed(2.5), isTrue);
    });
  });

  testWidgets(
      'chapter comments sheet: chapter header, no title rating, '
      'post carries chapter_key', (tester) async {
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});

    final posted = <Map<String, dynamic>>[];
    final requested = <Uri>[];
    final social = SocialApi(
      tokenProvider: () async => 'test-token',
      client: MockClient((http.Request req) async {
        requested.add(req.url);
        if (req.method == 'POST') {
          posted.add(jsonDecode(req.body) as Map<String, dynamic>);
          return http.Response(jsonEncode({'data': {'id': 'c1'}}), 201,
              headers: {'content-type': 'application/json'});
        }
        return http.Response(jsonEncode({'data': []}), 200,
            headers: {'content-type': 'application/json'});
      }),
    );
    final store = _LoggedInStore();
    addTearDown(store.dispose);
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(20),
              child: CommentsWidget(
                mangaId: 'katana--one',
                chapterId: 'katana--one--ch-12',
                chapterLabel: 'Chapter 12 comments',
                inSheet: true,
                socialApi: social,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(seconds: 2));

    expect(find.text('CHAPTER COMMENTS'), findsOneWidget);
    expect(find.text('Chapter 12 comments'), findsOneWidget);
    expect(
        find.text(
            'Be the first to share your thoughts on this chapter.'),
        findsOneWidget);
    // Rating a title belongs to series comments, not a chapter.
    expect(find.text('RATE THIS TITLE (OPTIONAL)'), findsNothing);
    expect(requested.first.queryParameters['chapter_key'],
        'katana--one--ch-12');

    await tester.enterText(
        find.byType(TextField), 'That twist at the end');
    await tester.tap(find.text('Post'));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(seconds: 2));
    expect(posted, hasLength(1));
    expect(posted.single['manga_key'], 'katana--one');
    expect(posted.single['chapter_key'], 'katana--one--ch-12');
    expect(posted.single['rating'], isNull);
    expect(tester.takeException(), isNull);
  });
}
