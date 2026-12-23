// v1.9.3 ANIME PARITY: watch statuses lifecycle + per-account
// partition, library counts, comment keys, multi-genre
// include/exclude query building (AniList + Jikan), related-series
// parsing (adult filtered), new-episode detection baseline rules,
// and phone-width goldens (library statuses, detail
// comments/related, browse filter sheet).
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/anime/anime_api.dart';
import 'package:xcomix/anime/anime_detail.dart';
import 'package:xcomix/anime/anime_library.dart';
import 'package:xcomix/anime/anime_models.dart';
import 'package:xcomix/anime/anime_screens.dart';
import 'package:xcomix/fx.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

import 'audit_part2_harness.dart';

AnimeTitle _anime(String id, String title, {List<AnimeTitle> related = const []}) =>
    AnimeTitle(
      id: id,
      title: title,
      romaji: title,
      description: 'A hero rises in a world of magic and monsters, fighting '
          'to protect the people he loves while a hidden power awakens.',
      genres: const ['Action', 'Fantasy', 'Adventure'],
      score: 86,
      episodes: 24,
      durationMin: 24,
      format: 'TV',
      season: 'FALL',
      seasonYear: 2026,
      status: 'RELEASING',
      studio: 'Studio Example',
      trailerYoutubeId: 'dQw4w9WgXcQ',
      characters: const ['Jin Mori', 'Ha-eun', 'Baek'],
      related: related,
    );

final _related = [
  _anime('anilist:11', 'Solo Leveling Season 1'),
  _anime('anilist:12', 'Solo Leveling: Ragnarok'),
  _anime('anilist:13', 'The God of High School'),
];

void main() {
  group('watch statuses', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      AnimeLibrary.instance.resetForTest();
    });

    test('status lifecycle: set, change, remove', () async {
      final lib = AnimeLibrary.instance;
      final a = _anime('anilist:1', 'Alpha');
      await lib.setStatus(a, 'plan');
      expect(lib.isWatchlisted(a.id), isTrue);
      expect(lib.statusFor(a.id), 'plan');
      await lib.setStatus(a, 'watching');
      expect(lib.statusFor(a.id), 'watching');
      await lib.setStatus(a, 'complete');
      expect(lib.entriesForStatus('complete').length, 1);
      expect(lib.entriesForStatus('watching'), isEmpty);
      await lib.removeBookmark(a.id);
      expect(lib.isWatchlisted(a.id), isFalse);
      expect(lib.entries, isEmpty);
    });

    test('legacy watchlist entries default to Watching', () async {
      final lib = AnimeLibrary.instance;
      await lib.toggleWatchlist(_anime('anilist:2', 'Beta'));
      expect(lib.statusFor('anilist:2'), 'watching');
      expect(lib.countForStatus('watching'), 1);
    });

    test('counts per status + all', () async {
      final lib = AnimeLibrary.instance;
      await lib.setStatus(_anime('anilist:1', 'A'), 'watching');
      await lib.setStatus(_anime('anilist:2', 'B'), 'watching');
      await lib.setStatus(_anime('anilist:3', 'C'), 'plan');
      await lib.setStatus(_anime('anilist:4', 'D'), 'dropped');
      expect(lib.countForStatus('all'), 4);
      expect(lib.countForStatus('watching'), 2);
      expect(lib.countForStatus('plan'), 1);
      expect(lib.countForStatus('complete'), 0);
      expect(lib.watchlistCount, 4);
    });

    test('statuses persist across reload', () async {
      final lib = AnimeLibrary.instance;
      await lib.setStatus(_anime('anilist:5', 'E'), 'dropped');
      lib.resetForTest();
      await lib.ensureLoaded();
      expect(lib.statusFor('anilist:5'), 'dropped');
    });

    test('per-account partition + one-time guest migration', () async {
      final lib = AnimeLibrary.instance;
      await lib.setStatus(_anime('anilist:1', 'GuestPick'), 'watching');
      await lib.bindAccount('42');
      // Guest library migrated into the first account once.
      expect(lib.isWatchlisted('anilist:1'), isTrue);
      await lib.setStatus(_anime('anilist:2', 'AccountPick'), 'plan');
      // A different account starts empty (no leak, no re-migration).
      await lib.bindAccount('77');
      expect(lib.entries, isEmpty);
      // Back to 42: its own picks only.
      await lib.bindAccount('42');
      expect(lib.entries.map((e) => e.title.id),
          containsAll(['anilist:1', 'anilist:2']));
      // Guest still has the original guest pick, not account picks.
      await lib.bindAccount('guest');
      expect(lib.entries.map((e) => e.title.id), ['anilist:1']);
    });

    test('normalize + labels', () {
      expect(normalizeWatchStatus('completed'), 'complete');
      expect(normalizeWatchStatus('bogus'), 'watching');
      expect(normalizeWatchStatus(null), 'watching');
      expect(watchStatusLabel('plan'), 'Plan to Watch');
      expect(watchStatusLabel('complete'), 'Completed');
    });
  });

  group('comment keys', () {
    test('series + episode keys are stable and distinct', () {
      final a = _anime('anilist:9', 'Keys');
      expect(animeCommentKey(a), 'anime:anilist:9');
      expect(
          animeEpisodeCommentKey(const AnimeEpisode(
              number: 3, title: 'Episode 3', youtubeId: 'vid12345678')),
          'ep:3');
      expect(
          animeEpisodeCommentKey(const AnimeEpisode(
              title: 'Trailer', youtubeId: 'vid12345678')),
          'ep:yt:vid12345678');
      // Series key must not collide with manga keys (raw source ids).
      expect(animeCommentKey(a).startsWith('anime:'), isTrue);
    });
  });

  group('genre include/exclude query building', () {
    test('AniList variables carry genre_in / genre_not_in + Hentai out',
        () {
      final vars = AnimeApi.debugPageVariables(
        page: 2,
        genresIn: {'Action', 'Fantasy'},
        genresOut: {'Romance'},
        sort: 'SCORE_DESC',
      );
      expect(vars['genreIn'], containsAll(['Action', 'Fantasy']));
      expect(vars['genreOut'], containsAll(['Romance', 'Hentai']));
      expect(vars['sort'], ['SCORE_DESC']);
      expect(vars['page'], 2);
    });

    test('search defaults to SEARCH_MATCH only for popularity sort', () {
      final a = AnimeApi.debugPageVariables(search: 'solo');
      expect(a['sort'], ['SEARCH_MATCH']);
      final b = AnimeApi.debugPageVariables(
          search: 'solo', sort: 'START_DATE_DESC');
      expect(b['sort'], ['START_DATE_DESC']);
    });

    test('Jikan query maps genre ids include/exclude', () {
      final q = Uri.splitQueryString(jikanBrowseQuery(
        page: 1,
        genresIn: {'Action', 'Comedy'},
        genresOut: {'Horror'},
        format: 'TV',
        status: 'RELEASING',
        sort: 'SCORE_DESC',
      ));
      expect(q['genres'], '1,4');
      expect(q['genres_exclude'], '14');
      expect(q['type'], 'tv');
      expect(q['status'], 'airing');
      expect(q['order_by'], 'score');
      expect(q['sort'], 'desc');
      expect(q['sfw'], 'true');
    });

    test('Jikan query drops unknown genres honestly', () {
      final q =
          Uri.splitQueryString(jikanBrowseQuery(genresIn: {'Mahou Shoujo'}));
      expect(q.containsKey('genres'), isFalse);
    });
  });

  group('related parsing', () {
    Map<String, dynamic> media(int id, String title,
            {bool adult = false, List<String> genres = const ['Action']}) =>
        {
          'id': id,
          'title': {'english': title, 'romaji': title},
          'isAdult': adult,
          'genres': genres,
          'format': 'TV',
        };

    test('AniList relations+recommendations, adult/hentai dropped', () {
      final related = parseAniListRelated({
        'relations': {
          'edges': [
            {'relationType': 'SEQUEL', 'node': media(2, 'Season 2')},
            {'relationType': 'ADAPTATION', 'node': media(3, 'Manga Source')},
            {
              'relationType': 'SIDE_STORY',
              'node': media(4, 'Adult Spin', adult: true)
            },
            {
              'relationType': 'SPIN_OFF',
              'node': media(5, 'Hentai Spin', genres: ['Hentai'])
            },
          ],
        },
        'recommendations': {
          'nodes': [
            {'mediaRecommendation': media(6, 'Similar Show')},
            {'mediaRecommendation': media(2, 'Season 2')}, // dup
          ],
        },
      });
      expect(related.map((a) => a.id), ['anilist:2', 'anilist:6']);
    });

    test('Jikan recommendations parse', () {
      final related = parseJikanRecommendations({
        'data': [
          {
            'entry': {'mal_id': 10, 'title': 'Rec One', 'images': {}}
          },
          {
            'entry': {'mal_id': 10, 'title': 'Rec One dup', 'images': {}}
          },
          {'entry': null},
        ],
      });
      expect(related.map((a) => a.id), ['jikan:10']);
    });
  });

  group('new episode detection', () {
    final watch = [_anime('anilist:1', 'Spy x Family')];
    const videos = [
      MuseVideo(videoId: 'newEp123456', title: '《Spy x Family》EP13 [Muse Asia]'),
      MuseVideo(videoId: 'other123456', title: '《Other Show》EP01 [Muse Asia]'),
    ];

    test('empty seen set baselines silently', () {
      expect(
          detectNewAnimeEpisodes(
              watchlist: watch, latestVideos: videos, seenYoutubeIds: {}),
          isEmpty);
    });

    test('new unseen episode for watchlist title notifies once', () {
      final fresh = detectNewAnimeEpisodes(
        watchlist: watch,
        latestVideos: videos,
        seenYoutubeIds: {'oldEp123456'},
        historyEpisodeByTitle: {'anilist:1': 12},
      );
      expect(fresh.length, 1);
      expect(fresh.single.episode.number, 13);
    });

    test('already-seen or not-newer episode does not notify', () {
      expect(
          detectNewAnimeEpisodes(
              watchlist: watch,
              latestVideos: videos,
              seenYoutubeIds: {'newEp123456'}),
          isEmpty);
      expect(
          detectNewAnimeEpisodes(
              watchlist: watch,
              latestVideos: videos,
              seenYoutubeIds: {'oldEp123456'},
              historyEpisodeByTitle: {'anilist:1': 13}),
          isEmpty);
    });
  });

  group('goldens (phone width)', () {
    setUp(() {
      HttpOverrides.global = AuditHttpOverrides();
      AuditHttpOverrides.routeOverride = (method, uri, body) {
        if (method == 'GET' && uri.path == '/api/comments') {
          final ts = DateTime.now()
              .subtract(const Duration(seconds: 30))
              .toIso8601String();
          return (200, {
            'data': [
              {
                'id': 1,
                'user': {'username': 'manga_fan'},
                'body': 'This season is going crazy, best episode yet.',
                'created_at': ts,
                'likes': 4,
              },
              {
                'id': 2,
                'user': {'username': 'otaku_rifat'},
                'body': 'The animation quality jumped so much.',
                'created_at': ts,
                'likes': 2,
              },
            ],
          });
        }
        return null;
      };
    });
    tearDown(() {
      HttpOverrides.global = null;
      AuditHttpOverrides.routeOverride = null;
    });

    Future<AppStore> pumpApp(WidgetTester tester, Widget home) async {
      auditSetPhone(tester);
      SharedPreferences.setMockInitialValues({});
      AnimeLibrary.instance.resetForTest();
      final store = AuditStore(
        signedIn: true,
        adult: false,
        user: const {
          'id': 'me',
          'username': 'rifat',
          'email': 'rifat@example.com',
        },
      );
      await tester.runAsync(() async {
        await store.init();
        await store.setMediaMode(MediaMode.anime);
        final lib = AnimeLibrary.instance;
        await lib.setStatus(_anime('anilist:1', 'Solo Leveling Season 2'),
            'watching');
        await lib.setStatus(
            _anime('anilist:2', 'Frieren: Beyond Journey End'), 'plan');
        await lib.setStatus(_anime('anilist:3', 'Spy x Family'), 'complete');
        await lib.setStatus(_anime('anilist:4', 'One Punch Man'), 'dropped');
        await lib.recordWatch(_anime('anilist:1', 'Solo Leveling Season 2'),
            episodeNumber: 7, youtubeId: 'ep7video123');
      });
      await tester.pumpWidget(
        ChangeNotifierProvider<AppStore>.value(
          value: store,
          child: MaterialApp(
            theme: XcomixTheme.themeFor(false),
            home: AuroraBackground(child: home),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      await auditSettleFrames(tester);
      return store;
    }

    testWidgets('anime library statuses', (tester) async {
      await pumpApp(
          tester, Scaffold(body: AnimeLibraryScreen(onGoBrowse: () {})));
      expect(find.text('rifat'), findsOneWidget);
      expect(find.textContaining('Plan to Watch'), findsWidgets);
      await expectLater(find.byType(MaterialApp),
          matchesGoldenFile('goldens/v193/anime-library-statuses.png'));
    });

    testWidgets('anime detail comments + related', (tester) async {
      await pumpApp(
        tester,
        AnimeDetailScreen(
          anime: _anime('anilist:1', 'Solo Leveling Season 2',
              related: _related),
          loadRemote: false,
          episodesOverride: const [
            AnimeEpisode(
                number: 1,
                title: 'Episode 1',
                youtubeId: 'ep1video123',
                site: 'Muse Asia on YouTube'),
          ],
        ),
      );
      // Scroll to the related rail + comments.
      await tester.scrollUntilVisible(
          find.text('Related series'), 300,
          scrollable: find.byType(Scrollable).first);
      await tester.pump(const Duration(milliseconds: 400));
      await auditSettleFrames(tester);
      expect(find.text('Related series'), findsOneWidget);
      await expectLater(find.byType(MaterialApp),
          matchesGoldenFile('goldens/v193/anime-detail-related-comments.png'));
    });

    testWidgets('anime browse filter sheet', (tester) async {
      await pumpApp(
        tester,
        Scaffold(
            body: AnimeBrowseScreen(itemsOverride: [
          _anime('anilist:1', 'Solo Leveling Season 2'),
          _anime('anilist:2', 'Frieren: Beyond Journey End'),
          _anime('anilist:3', 'Spy x Family'),
        ])),
      );
      await tester.tap(find.byKey(const Key('anime-browse-filters')));
      await tester.pump(const Duration(milliseconds: 500));
      await auditSettleFrames(tester);
      // Include Action, exclude Romance (two taps).
      await tester.tap(find.byKey(const Key('anime-genre-Action')));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.ensureVisible(find.byKey(const Key('anime-genre-Romance')));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byKey(const Key('anime-genre-Romance')));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byKey(const Key('anime-genre-Romance')));
      await tester.pump(const Duration(milliseconds: 300));
      await auditSettleFrames(tester);
      expect(find.textContaining('exclude'), findsWidgets);
      await expectLater(find.byType(MaterialApp),
          matchesGoldenFile('goldens/v193/anime-browse-filters.png'));
    });
  });
}
