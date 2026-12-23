// v1.9.4 ANIME PLAYER + LIBRARY + CAST FIX (user screenshots):
// duplicate Watching library tile replaced by Stats, highlight/PV
// clips no longer labelled official episodes, clean player titles,
// embed-blocked (152) fallback state, round cast slider parsing,
// synopsis episode-list junk stripped, phone-width goldens.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/anime/anime_detail.dart';
import 'package:xcomix/anime/anime_library.dart';
import 'package:xcomix/anime/anime_models.dart';
import 'package:xcomix/anime/anime_player.dart';
import 'package:xcomix/anime/anime_screens.dart';
import 'package:xcomix/fx.dart';
import 'package:xcomix/screens/onboarding.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

import 'audit_part2_harness.dart';

AnimeTitle _anime(String id, String title) => AnimeTitle(
      id: id,
      title: title,
      romaji: title,
      description: 'A hero rises in a world of magic and monsters.\n'
          '- Team Formation! Save Chopper (Episode 542)\n'
          "- History's Strongest Collaboration (Episode 590)\n"
          '- 20th Anniversary! Special Romance Dawn (Episode 907)',
      genres: const ['Action', 'Fantasy'],
      score: 87,
      episodes: 24,
      durationMin: 24,
      format: 'TV',
      season: 'FALL',
      seasonYear: 1999,
      status: 'RELEASING',
      studio: 'Toei Animation',
      cast: const [
        AnimeCharacter(
            name: 'Monkey D. Luffy',
            role: 'MAIN',
            voiceActor: 'Mayumi Tanaka'),
        AnimeCharacter(
            name: 'Roronoa Zoro', role: 'MAIN', voiceActor: 'Kazuya Nakai'),
        AnimeCharacter(
            name: 'Nami', role: 'MAIN', voiceActor: 'Akemi Okamura'),
        AnimeCharacter(
            name: 'Sanji', role: 'MAIN', voiceActor: 'Hiroaki Hirata'),
        AnimeCharacter(
            name: 'Tony Tony Chopper',
            role: 'MAIN',
            voiceActor: 'Ikue Otani'),
      ],
    );

const _episodes = [
  AnimeEpisode(
      number: 1,
      title: '《The Detective Is Already Dead Season 2》EP01 [Muse Asia]',
      youtubeId: 'ep1video123',
      site: 'Muse Asia on YouTube'),
  AnimeEpisode(
      number: 2,
      title: '《The Detective Is Already Dead Season 2》EP02 [Muse Asia]',
      youtubeId: 'ep2video123',
      site: 'Muse Asia on YouTube'),
  AnimeEpisode(
      number: 3,
      title: '《The Detective Is Already Dead Season 2》EP03 [Muse Asia]',
      youtubeId: 'ep3video123',
      site: 'Muse Asia on YouTube'),
];

void main() {
  group('highlight filtering + title cleaning', () {
    test('classifies highlight/trailer/preview vs episode', () {
      expect(classifyAnimeVideo('《Firefly Wedding》 Anime Highlight'),
          kVideoHighlight);
      expect(
          classifyAnimeVideo(
              'Mia Soars Into Action 《Detective Season 2》 Anime Highlight'),
          kVideoHighlight);
      expect(classifyAnimeVideo('《Spy x Family》EP12 [Muse Asia]'),
          kVideoEpisode);
      expect(classifyAnimeVideo('Official Trailer 2'), kVideoTrailer);
      expect(classifyAnimeVideo('Teaser PV'), kVideoTrailer);
      expect(classifyAnimeVideo('2nd PV'), kVideoPreview);
      // Highlight marker wins over an episode number.
      expect(classifyAnimeVideo('EP5 Highlight'), kVideoHighlight);
    });

    test('matchMuseEpisodes kinds + episodes sort first', () {
      final matched = matchMuseEpisodes(
        _anime('anilist:9', 'Firefly Wedding'),
        const [
          MuseVideo(
              videoId: 'hl000000001',
              title: '《Firefly Wedding》 Anime Highlight'),
          MuseVideo(
              videoId: 'ep000000001', title: '《Firefly Wedding》EP01'),
          MuseVideo(
              videoId: 'ep000000002', title: '《Firefly Wedding》EP02'),
        ],
      );
      expect(matched.map((e) => e.effectiveKind),
          [kVideoEpisode, kVideoEpisode, kVideoHighlight]);
      expect(matched.where((e) => e.isEpisode).length, 2);
      expect(matched.last.label, 'Highlight');
    });

    test('clean titles: descriptive part only, never raw mess', () {
      expect(
        cleanVideoTitle(
            'Mia Soars Into Action 《The Detective Is Already Dead Season 2》 Anime Highlight',
            seriesTitle: 'The Detective Is Already Dead Season 2'),
        'Mia Soars Into Action',
      );
      expect(cleanVideoTitle('《Firefly Wedding》 Anime Highlight'), '');
      expect(cleanVideoTitle('《Spy x Family》EP12 [Muse Asia]'), '');
      const ep = AnimeEpisode(
          number: 12,
          title: '《Spy x Family》EP12 [Muse Asia]',
          youtubeId: 'x');
      expect(ep.label, 'Episode 12');
      expect(ep.isEpisode, isTrue);
    });

    test('embed-blocked error codes', () {
      expect(isEmbedBlockedError(152), isTrue);
      expect(isEmbedBlockedError(150), isTrue);
      expect(isEmbedBlockedError(101), isTrue);
      expect(isEmbedBlockedError(2), isFalse);
    });
  });

  group('cast parsing + synopsis cleanup', () {
    test('AniList cast edges: image, role, voice actor', () {
      final title = parseAniListMedia({
        'id': 21,
        'title': {'english': 'One Piece'},
        'description': 'Pirates sail the Grand Line.<br><br>'
            '- Team Formation! Save Chopper (Episode 542)<br>'
            '- 20th Anniversary! Special (Episode 907)',
        'characters': {
          'edges': [
            {
              'role': 'MAIN',
              'node': {
                'name': {'full': 'Monkey D. Luffy'},
                'image': {'large': 'https://img.example/luffy.jpg'},
              },
              'voiceActors': [
                {
                  'name': {'full': 'Mayumi Tanaka'},
                  'image': {'large': 'https://img.example/tanaka.jpg'},
                }
              ],
            },
            {
              'role': 'SUPPORTING',
              'node': {
                'name': {'full': 'Nami'},
                'image': {'medium': 'https://img.example/nami.jpg'},
              },
              'voiceActors': [],
            },
          ],
        },
      });
      expect(title.cast.length, 2);
      expect(title.cast.first.name, 'Monkey D. Luffy');
      expect(title.cast.first.imageUrl, 'https://img.example/luffy.jpg');
      expect(title.cast.first.role, 'MAIN');
      expect(title.cast.first.voiceActor, 'Mayumi Tanaka');
      expect(title.characters, ['Monkey D. Luffy', 'Nami']);
      expect(title.description, 'Pirates sail the Grand Line.');
    });

    test('cleanSynopsis strips episode lists and markdown', () {
      expect(
        cleanSynopsis('A **great** story. [Source](https://x.example)\n'
            '- Something Happens (Episode 12)\n'
            'Episode 13: Next Thing\n'),
        'A great story. Source',
      );
      expect(cleanSynopsis(null), '');
    });

    test('cast survives library snapshot round-trip', () {
      final back = AnimeTitle.fromJson(_anime('anilist:21', 'One Piece').toJson());
      expect(back.cast.length, 5);
      expect(back.cast.first.voiceActor, 'Mayumi Tanaka');
    });
  });

  group('library stats tile logic', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      AnimeLibrary.instance.resetForTest();
    });

    test('stats breakdown counts every status + history', () async {
      final lib = AnimeLibrary.instance;
      await lib.setStatus(_anime('anilist:1', 'Alpha'), 'watching');
      await lib.setStatus(_anime('anilist:2', 'Beta'), 'plan');
      await lib.setStatus(_anime('anilist:3', 'Gamma'), 'complete');
      await lib.setStatus(_anime('anilist:4', 'Delta'), 'dropped');
      await lib.recordWatch(_anime('anilist:1', 'Alpha'),
          episodeNumber: 7, youtubeId: 'ep7video123');
      final st = lib.stats;
      expect(st.bookmarks, 4);
      expect(st.watching, 1);
      expect(st.plan, 1);
      expect(st.completed, 1);
      expect(st.dropped, 1);
      expect(st.historySeries, 1);
      expect(st.episodesWatched, 7);
      expect(lib.hasWatchedVideo('ep7video123'), isTrue);
      expect(lib.hasWatchedVideo('nope'), isFalse);
    });
  });

  group('youtube playback setup (v1.9.4 root-cause fix)', () {
    test('embed html: own origin, jsapi, autoplay, error channel', () {
      final html = buildYoutubeEmbedHtml('TciJSVQzPns', 42);
      expect(html, contains("videoId:'TciJSVQzPns'"));
      expect(html, contains("origin:'https://xcomix.top'"));
      expect(html, contains('enablejsapi:1'));
      expect(html, contains('autoplay:1'));
      expect(html, contains('playsinline:1'));
      expect(html, contains('start:42'));
      expect(html, contains('onError'));
      expect(html, isNot(contains("origin:'https://www.youtube.com'")));
      expect(kAnimePlayerUserAgent, isNot(contains('; wv')));
      expect(kAnimePlayerOrigin, 'https://xcomix.top');
    });

    test('new-episode detection ignores highlights', () {
      final out = detectNewAnimeEpisodes(
        watchlist: [_anime('anilist:9', 'Firefly Wedding')],
        latestVideos: const [
          MuseVideo(
              videoId: 'hl000000001',
              title: '《Firefly Wedding》 Anime Highlight'),
        ],
        seenYoutubeIds: {'someOldVideo1'},
      );
      expect(out, isEmpty);
    });

    test('isReleasedAndPlayable filters upcoming, music, and 0-ep anime', () {
      expect(
        const AnimeTitle(
          id: 'anilist:10',
          title: 'Active Show',
          status: 'RELEASING',
          format: 'TV',
          seasonYear: 2026,
        ).isReleasedAndPlayable,
        isTrue,
      );
      expect(
        const AnimeTitle(
          id: 'anilist:11',
          title: 'Mashle 2027',
          status: 'NOT_YET_RELEASED',
          format: 'TV',
          seasonYear: 2027,
        ).isReleasedAndPlayable,
        isFalse,
      );
      expect(
        const AnimeTitle(
          id: 'anilist:12',
          title: 'Music Video',
          status: 'FINISHED',
          format: 'MUSIC',
        ).isReleasedAndPlayable,
        isFalse,
      );
      expect(
        const AnimeTitle(
          id: 'anilist:13',
          title: 'Zero Eps',
          status: 'FINISHED',
          format: 'TV',
          episodes: 0,
        ).isReleasedAndPlayable,
        isFalse,
      );
    });

    test('HLS player HTML exposes speed, fit, subtitle size, quality, duration', () {
      final html = buildHlsPlayerHtml(
        streamUrl: 'http://127.0.0.1:8080/hls?t=abc',
        isHls: true,
        startSec: 15,
        initialSpeed: 1.5,
        initialFit: 'cover',
        initialSubtitleSize: 18,
        preferredQualityHeight: 720,
      );
      expect(html, contains('setPlaybackSpeed'));
      expect(html, contains('setVideoFit'));
      expect(html, contains('setSubtitleSize'));
      expect(html, contains('setHlsLevel'));
      expect(html, contains("notify('levels:'"));
      expect(html, contains("notify('dur:'"));
      expect(html, contains('object-fit:cover'));
      expect(html, contains('font-size:18px'));
    });
  });

  group('onboarding guide version', () {
    test('existing user gets whats-new once, then seen', () async {
      SharedPreferences.setMockInitialValues(
          {'xcomix_onboarding_seen': '1'});
      final store = AppStore();
      await store.init();
      expect(store.onboardingSeen, isFalse);
      expect(store.onboardingWhatsNew, isTrue);
      await store.markOnboardingSeen();
      expect(store.onboardingSeen, isTrue);
      expect(store.onboardingWhatsNew, isFalse);
    });
  });

  group('goldens (phone width)', () {
    setUp(() {
      HttpOverrides.global = AuditHttpOverrides();
      AuditHttpOverrides.routeOverride = (method, uri, body) {
        if (method == 'GET' && uri.path == '/api/comments') {
          return (200, {'data': []});
        }
        return null;
      };
    });
    tearDown(() {
      HttpOverrides.global = null;
      AuditHttpOverrides.routeOverride = null;
    });

    Future<void> pumpApp(WidgetTester tester, Widget home) async {
      auditSetPhone(tester);
      SharedPreferences.setMockInitialValues({});
      AnimeLibrary.instance.resetForTest();
      final store = AuditStore(
        signedIn: true,
        adult: false,
        user: const {
          'id': 'me',
          'username': 'rifat100',
          'email': 'rifat@example.com',
        },
      );
      await tester.runAsync(() async {
        await store.init();
        await store.setMediaMode(MediaMode.anime);
        final lib = AnimeLibrary.instance;
        await lib.setStatus(
            _anime('anilist:1', 'Gintama: THE VERY FINAL'), 'watching');
        await lib.recordWatch(_anime('anilist:1', 'Gintama: THE VERY FINAL'),
            episodeNumber: 1, youtubeId: 'ep1video123');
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
    }

    testWidgets('library: Stats tile, no duplicate Watching tile',
        (tester) async {
      await pumpApp(
          tester, Scaffold(body: AnimeLibraryScreen(onGoBrowse: () {})));
      expect(find.byKey(const ValueKey('anime-library-tab-Stats')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('anime-library-tab-Watching')),
          findsNothing);
      // The Watching status chip still exists below.
      expect(find.textContaining('Watching ('), findsOneWidget);
      await expectLater(find.byType(MaterialApp),
          matchesGoldenFile('goldens/v194/anime-library-stats-tile.png'));
    });

    testWidgets('player: clean title, episode cards, comments header',
        (tester) async {
      await pumpApp(
        tester,
        AnimePlayerScreen(
          anime: _anime('anilist:5', 'The Detective Is Already Dead Season 2'),
          episodes: _episodes,
          startIndex: 1,
          embedEnabled: false,
        ),
      );
      expect(find.text('Episode 2'), findsWidgets);
      expect(find.text('NOW PLAYING'), findsOneWidget);
      expect(find.text('Watched'), findsOneWidget);
      // Raw YouTube title never shown.
      expect(find.textContaining('《'), findsNothing);
      expect(find.textContaining('[Muse Asia]'), findsNothing);
      await expectLater(find.byType(MaterialApp),
          matchesGoldenFile('goldens/v194/anime-player-clean.png'));
    });

    testWidgets('player: embed-blocked fallback, not raw YouTube error',
        (tester) async {
      await pumpApp(
        tester,
        AnimePlayerScreen(
          anime: _anime('anilist:6', 'Firefly Wedding'),
          episodes: const [
            AnimeEpisode(
                title: '《Firefly Wedding》 Anime Highlight',
                youtubeId: 'hl000000001',
                site: 'Muse Asia on YouTube'),
            AnimeEpisode(
                number: 1,
                title: '《Firefly Wedding》EP01',
                youtubeId: 'ep000000001',
                site: 'Muse Asia on YouTube'),
          ],
          embedEnabled: false,
          embedErrorOverride: 152,
        ),
      );
      expect(find.byKey(const Key('anime-player-embed-error')),
          findsOneWidget);
      expect(find.text('This video cannot play inside the app'),
          findsOneWidget);
      expect(find.text('Watch on YouTube'), findsOneWidget);
      expect(find.text('Next: Episode 1'), findsOneWidget);
      // Highlight is labelled honestly, never "Official episode".
      expect(find.textContaining('Official highlight'), findsOneWidget);
      expect(find.textContaining('Official episode'), findsNothing);
      await expectLater(find.byType(MaterialApp),
          matchesGoldenFile('goldens/v194/anime-player-embed-blocked.png'));
    });

    testWidgets('detail: round cast slider + clean synopsis + extras',
        (tester) async {
      await pumpApp(
        tester,
        AnimeDetailScreen(
          anime: _anime('anilist:21', 'One Piece'),
          loadRemote: false,
          episodesOverride: const [
            AnimeEpisode(
                title: '《One Piece》 Anime Highlight',
                youtubeId: 'hl000000009',
                site: 'Muse Asia on YouTube'),
          ],
        ),
      );
      // Synopsis junk gone.
      expect(find.textContaining('Save Chopper'), findsNothing);
      await tester.scrollUntilVisible(find.text('Cast'), 300,
          scrollable: find.byType(Scrollable).first);
      await tester.pump(const Duration(milliseconds: 400));
      await auditSettleFrames(tester);
      expect(find.text('Monkey D. Luffy'), findsOneWidget);
      expect(find.byType(CircleAvatar), findsWidgets);
      await expectLater(find.byType(MaterialApp),
          matchesGoldenFile('goldens/v194/anime-detail-cast-slider.png'));
      // No episodes available, highlight in its own honest section.
      await tester.scrollUntilVisible(
          find.text('Highlights & trailers'), 300,
          scrollable: find.byType(Scrollable).first);
      await tester.pump(const Duration(milliseconds: 400));
      await auditSettleFrames(tester);
      expect(find.text('No episodes available'), findsOneWidget);
      expect(find.text('Highlight'), findsWidgets);
      await expectLater(find.byType(MaterialApp),
          matchesGoldenFile('goldens/v194/anime-detail-cast-extras.png'));
    });

    testWidgets('onboarding: manga+novels+anime, skippable, whats-new',
        (tester) async {
      auditSetPhone(tester);
      SharedPreferences.setMockInitialValues({});
      final store = AuditStore();
      await tester.runAsync(() => store.init());
      await tester.pumpWidget(
        ChangeNotifierProvider<AppStore>.value(
          value: store,
          child: MaterialApp(
            theme: XcomixTheme.themeFor(false),
            home: const OnboardingScreen(firstRun: false, whatsNew: true),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text("What's new in Omvera"), findsOneWidget);
      expect(find.text('Skip'), findsOneWidget);
      expect(find.text('Manga'), findsOneWidget);
      expect(find.text('Anime'), findsOneWidget);
      await expectLater(find.byType(MaterialApp),
          matchesGoldenFile('goldens/v194/onboarding-whats-new.png'));
      // Swipe through to the switcher page.
      await tester.drag(find.byType(PageView), const Offset(-300, 0));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('One switch changes everything'), findsOneWidget);
    });
  });
}
