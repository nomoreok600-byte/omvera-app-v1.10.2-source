import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/anime/anime_api.dart';
import 'package:xcomix/anime/anime_extensions.dart';
import 'package:xcomix/anime/anime_local_proxy.dart';
import 'package:xcomix/anime/anime_models.dart';
import 'package:xcomix/anime/anime_player.dart';
import 'package:xcomix/anime/anime_source.dart';
import 'package:xcomix/anime/anime_sources.dart';
import 'package:xcomix/anime/anime_widgets.dart';

class _FakeAnimeSource extends AnimeHttpSource {
  _FakeAnimeSource({
    required this.id,
    required this.name,
    required this.streamUrl,
    this.priority = 10,
  });

  @override
  final String id;
  @override
  final String name;
  @override
  String get pkg => 'test.source.$id';
  @override
  String get baseUrl => 'https://$id.example.com';
  @override
  final int priority;

  final String streamUrl;

  @override
  Future<AnimesPage> getPopularAnime(int page) async => AnimesPage.empty;

  @override
  Future<AnimesPage> getLatestUpdates(int page) async => AnimesPage.empty;

  @override
  Future<AnimesPage> getSearchAnime(int page, String query) async =>
      AnimesPage.empty;

  @override
  Future<SAnime> getAnimeDetails(SAnime anime) async => anime;

  @override
  Future<List<SEpisode>> getEpisodeList(SAnime anime) async => const [
        SEpisode(url: '/ep/1', name: 'Episode 1', episodeNumber: 1),
      ];

  @override
  Future<List<AnimeVideo>> getVideoList(
    SEpisode episode, {
    String audio = 'sub',
  }) async =>
      [
        AnimeVideo(
          url: streamUrl,
          quality: '$name HD',
          audio: audio,
          type: 'hls',
        ),
      ];

  @override
  Future<List<SEpisode>> resolveEpisodesForTitle({
    required AnimeTitle anime,
    List<String> titles = const [],
    int? expectedEpisodes,
    int? malId,
    int prequelOffset = 0,
  }) async =>
      const [
        SEpisode(url: '/ep/1', name: 'Episode 1', episodeNumber: 1),
      ];
}

void main() {
  group('Aniyomi extension repo catalog & manager', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      AnimeExtensionManager.instance.resetForTest();
    });

    test('pre-configures official yuzono/anime-repo index.min.json URL', () {
      expect(
        kDefaultAniyomiRepoUrl,
        'https://raw.githubusercontent.com/yuzono/anime-repo/repo/index.min.json',
      );
      expect(
        AnimeExtensionManager.instance.repos.first.url,
        kDefaultAniyomiRepoUrl,
      );
      expect(AnimeExtensionManager.instance.repos.first.isDefault, isTrue);
    });

    test('parseAniyomiRepoIndex & normalizeAniyomiRepoUrl handle Aniyomi repo payloads', () {
      expect(
        normalizeAniyomiRepoUrl(
            'https://github.com/yuzono/anime-repo/blob/repo/index.min.json'),
        kDefaultAniyomiRepoUrl,
      );
      expect(
        normalizeAniyomiRepoUrl('https://example.com/repo/'),
        'https://example.com/repo/index.min.json',
      );

      final rawIndex = jsonEncode([
        {
          'name': 'Aniyomi: AniKoto',
          'pkg': 'eu.kanade.tachiyomi.animeextension.en.anikoto',
          'apk': 'anikoto-v1.apk',
          'lang': 'en',
          'code': 10,
          'version': '14.10',
          'nsfw': 0,
          'sources': [
            {
              'name': 'AniKoto',
              'lang': 'en',
              'id': 'anikoto',
              'baseUrl': 'https://anikototv.bz',
            }
          ],
        },
        {
          'name': 'Aniyomi: Adult Only Source',
          'pkg': 'eu.kanade.tachiyomi.animeextension.en.nsfw',
          'lang': 'en',
          'nsfw': 1,
          'sources': [
            {'name': 'Adult', 'lang': 'en', 'id': '999'}
          ],
        },
      ]);

      final pkgs = parseAniyomiRepoIndex(rawIndex, repoUrl: kDefaultAniyomiRepoUrl);
      expect(pkgs.length, 2);
      expect(pkgs.first.cleanName, 'AniKoto');
      expect(pkgs.first.hasNativeSupport, isTrue);
      expect(pkgs.first.builtInSourceId, 'anikoto');
      expect(
        pkgs.first.iconUrl,
        'https://raw.githubusercontent.com/yuzono/anime-repo/repo/icon/eu.kanade.tachiyomi.animeextension.en.anikoto.png',
      );
      expect(pkgs.last.isNsfw, isTrue);
    });

    test('AnimeExtensionManager filters packages & persists enabled/primary sources', () async {
      final repoJson = jsonEncode([
        {
          'name': 'Aniyomi: KickAssAnime',
          'pkg': 'eu.kanade.tachiyomi.animeextension.en.kickassanime',
          'lang': 'en',
          'nsfw': 0,
          'sources': [
            {'name': 'KickAssAnime', 'lang': 'en', 'id': '2081771513481539599'}
          ],
        },
      ]);
      final client = MockClient((req) async {
        expect(req.url.toString(), kDefaultAniyomiRepoUrl);
        return http.Response(repoJson, 200);
      });
      final mgr = AnimeExtensionManager(client: client);
      await mgr.refreshRepos(force: true);

      expect(mgr.filterPackages(query: 'kickass').length, 1);
      expect(mgr.filterPackages(builtInOnly: true).length, 1);
      expect(mgr.filterPackages(lang: 'jp').length, 0);

      await mgr.toggleSource('anikoto', false);
      expect(mgr.isSourceEnabled('anikoto'), isFalse);
      await mgr.setPrimarySource('2081771513481539599');
      expect(mgr.primarySourceId, '2081771513481539599');
      expect(mgr.isSourceEnabled('2081771513481539599'), isTrue);
    });
  });

  group('Pure-Dart AES-256-CBC & MegaPlay extractor', () {
    test('aes256CbcDecrypt & decryptMegaPlayEnc decrypt real OpenSSL ciphertext', () {
      final key = Uint8List.fromList(utf8.encode('megaplay-secret-key-32bytes-1234'));
      final iv = Uint8List.fromList(utf8.encode('1234567890abcdef'));
      const encB64Url =
          'EfHKAVXNRagIgOnTX7a9lah94DbvH6sLViaeaVB08yEmeVC-VoWYgrZDrHkCl3Ja';
      final ciphertext = base64Url.decode(base64Url.normalize(encB64Url));

      final plain = aes256CbcDecrypt(ciphertext, key, iv);
      expect(plain, isNotNull);
      expect(
        utf8.decode(plain!),
        '{"file":"https://cdn.example.com/master.m3u8"}',
      );

      // Corrupt padding returns null
      final bad = Uint8List.fromList(ciphertext)..[ciphertext.length - 1] ^= 0xff;
      expect(aes256CbcDecrypt(bad, key, iv), isNull);

      // decryptMegaPlayEnc scans JS script literals
      const jsBundle = '''
        const cfg = { k: "megaplay-secret-key-32bytes-1234", i: "1234567890abcdef" };
      ''';
      expect(
        decryptMegaPlayEnc(encB64Url, jsBundle),
        'https://cdn.example.com/master.m3u8',
      );
    });

    test('signMegaPlayUrl appends HMAC-SHA256 token query parameter', () {
      const rawUrl =
          'https://megaplay.buzz/a1b2c3d4e5f6a1b2c3d4e5f6a1b2c3d4/0123456789abcdef0123456789abcdef/master.m3u8';
      final signed = signMegaPlayUrl(rawUrl, 'test-hmac-secret');
      final uri = Uri.parse(signed);
      expect(uri.queryParameters['token'], isNotNull);
      expect(uri.queryParameters['token']!.split('.').length, 2);
    });
  });

  group('Pure-Dart Aniyomi source parsers & title matching', () {
    test('KickAssAnime, AnimeHeaven, AnimeSalt, AniZone & AniKoto parsers work accurately', () {
      final kaa = KickAssAnimeSource().parseSearchItems([
        {
          'slug': 'frieren-beyond',
          'title_en': 'Frieren: Beyond Journey\'s End',
          'year': 2023,
          'episode_count': 28,
          'poster': {'hq': 'poster123', 'formats': ['webp']},
        }
      ]);
      expect(kaa.length, 1);
      expect(kaa.first.url, '/api/show/frieren-beyond');
      expect(kaa.first.thumbnailUrl, 'https://kaa.al/image/poster/poster123.webp');

      const ahSearchHtml = '''
        <div class="info">
          <a href="/anime.php?abc123" class="c"><img src="/posters/1.jpg" alt="Frieren"></a>
          <div class="fastname">Frieren</div>
        </div>
      ''';
      final ahSearch = AnimeHeavenSource.parseSearchHtml(ahSearchHtml);
      expect(ahSearch.length, 1);
      expect(ahSearch.first.url, '/anime.php?abc123');

      const ahEpHtml = '''
        <a onmouseover="gateh('key_ep_1')" href="gate.php">
          <div class="watch2">1</div>
        </a>
      ''';
      final ahEps = AnimeHeavenSource.parseEpisodesHtml(ahEpHtml, '/anime.php?abc123');
      expect(ahEps.length, 1);
      expect(ahEps.first.intNumber, 1);
      expect(ahEps.first.url, 'gate:key_ep_1|/anime.php?abc123');

      const ahGateHtml = '''
        <video><source src="https://cdn.ah.test/ep1.mp4" type="video/mp4"></video>
      ''';
      expect(
        AnimeHeavenSource.parseGateSourcesHtml(ahGateHtml),
        ['https://cdn.ah.test/ep1.mp4'],
      );

      const asSearchHtml = '''
        <article>
          <a href="https://animesalt.cx/series/solo-leveling/" title="Solo Leveling">
            <img data-src="https://animesalt.cx/img/sl.jpg">
          </a>
          <h2>Solo Leveling</h2>
        </article>
      ''';
      final asSearch = AnimeSaltSource.parseSearchHtml(asSearchHtml);
      expect(asSearch.length, 1);
      expect(asSearch.first.url, '/series/solo-leveling/');

      const asSeasonHtml = '<a class="season-btn" data-season="1" data-post="42">S1</a>';
      final seasons = AnimeSaltSource.parseSeasonOptionsHtml(asSeasonHtml);
      expect(seasons.length, 1);
      expect(seasons.first.post, '42');

      const asEpHtml = '<a href="/episode/solo-leveling-1x3/" title="Ep 3">Ep 3</a>';
      final asEps = AnimeSaltSource.parseEpisodeLinksHtml(asEpHtml, 'https://animesalt.cx');
      expect(asEps.length, 1);
      expect(asEps.first.intNumber, 3);

      const azHtml = '''
        items: JSON.parse('[{"slug":"dandadan","main_title":"Dan Da Dan","start_year":2024,"episode_count":12}]'),
        vidstackPlayer(JSON.parse('{"src":"https://cdn.az.test/master.m3u8","tracks":[{"file":"https://cdn.az.test/en.vtt","label":"English","kind":"captions","default":true}]}'))
      ''';
      final azSearch = AniZoneSource.parseSearchItemsHtml(azHtml);
      expect(azSearch.length, 1);
      expect(azSearch.first.title, 'Dan Da Dan');
      final azPlayer = AniZoneSource.parsePlayerDataHtml(azHtml);
      expect(azPlayer?['src'], 'https://cdn.az.test/master.m3u8');

      const akSearchHtml = '<a class="d-title" href="/watch/bleach-tybw-abc12">Bleach TYBW</a>';
      final akSearch = AniKotoSource.parseSearchAnchorsHtml(akSearchHtml);
      expect(akSearch.length, 1);
      expect(akSearch.first.url, '/watch/bleach-tybw-abc12');

      const akEpHtml = '''
        <a data-id="101" data-num="5" data-ids="srvA" data-sub="1" data-dub="1" data-mal="52991" data-slug="ep-5" data-timestamp="1700000">
          <span class="d-title">The Gathering</span>
        </a>
      ''';
      final akEps = AniKotoSource.parseEpisodeRowsHtml(akEpHtml, 'frieren');
      expect(akEps.length, 1);
      expect(akEps.first.intNumber, 5);
      expect(akEps.first.hasDub, isTrue);
      expect(akEps.first.name, 'The Gathering');
    });

    test('titleScore distinguishes seasons & parts accurately', () {
      expect(titleMarkersConflict('Jujutsu Kaisen', 'Jujutsu Kaisen Season 2'), isTrue);
      expect(titleMarkersConflict('Oshi no Ko Season 2', 'Oshi no Ko Season 2'), isFalse);

      final exactScore = titleScore(
        queryTitles: const ['Frieren: Beyond Journey\'s End'],
        candidateTitle: 'Frieren Beyond Journeys End',
        targetYear: 2023,
        candidateYear: 2023,
      );
      final wrongSeason = titleScore(
        queryTitles: const ['Jujutsu Kaisen'],
        candidateTitle: 'Jujutsu Kaisen Season 2',
      );
      expect(exactScore, greaterThan(0.85));
      expect(wrongSeason, lessThan(0.55));
    });
  });

  group('Local Loopback Stream Proxy helpers', () {
    test('rewriteM3u8Manifest rewrites URIs & subtitleToWebVtt converts SRT/ASS', () {
      const m3u8 = '''
#EXTM3U
#EXT-X-KEY:METHOD=AES-128,URI="enc.key"
#EXTINF:6.0,
seg-001.ts
''';
      final rewritten = rewriteM3u8Manifest(
        m3u8,
        Uri.parse('https://cdn.example.com/hls/ep1/master.m3u8'),
        (u) => 'http://127.0.0.1:9999/hls?t=${Uri.encodeQueryComponent(u.toString())}',
      );
      expect(
        rewritten,
        contains('URI="http://127.0.0.1:9999/hls?t=https%3A%2F%2Fcdn.example.com%2Fhls%2Fep1%2Fenc.key"'),
      );
      expect(
        rewritten,
        contains('http://127.0.0.1:9999/hls?t=https%3A%2F%2Fcdn.example.com%2Fhls%2Fep1%2Fseg-001.ts'),
      );

      const srt = '''
1
00:00:01,250 --> 00:00:04,500
Hello world!
''';
      final vttFromSrt = subtitleToWebVtt(srt, 'srt');
      expect(vttFromSrt, startsWith('WEBVTT'));
      expect(vttFromSrt, contains('00:00:01.250 --> 00:00:04.500'));

      const ass = '''
[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
Dialogue: 0,0:00:02.50,0:00:05.75,Default,,0,0,0,,{\\i1}First\\NLine{\\i0}
''';
      final vttFromAss = subtitleToWebVtt(ass, 'ass');
      expect(vttFromAss, startsWith('WEBVTT'));
      expect(vttFromAss, contains('00:00:02.500 --> 00:00:05.750'));
      expect(vttFromAss, contains('First\nLine'));
      expect(vttFromAss, isNot(contains('{\\i1}')));
    });

    test('AnimeLocalProxy serves registered player HTML over loopback HTTP', () async {
      final playerUrl = await AnimeLocalProxy.instance.registerPlayerHtml(
        '<!doctype html><html><body>OK</body></html>',
      );
      expect(playerUrl, startsWith('http://127.0.0.1:'));
      final res = await http.get(Uri.parse(playerUrl));
      expect(res.statusCode, 200);
      expect(res.body, contains('OK'));
    });
  });

  group('stream classification & player HTML', () {
    test('AnimeStreamSource classifies embed, hls, and mp4/mkv/webm accurately', () {
      const embed = AnimeStreamSource(
        server: 'VOE',
        type: 'embed',
        url: 'https://voe.sx/e/abc?hls=1',
      );
      expect(embed.isEmbed, isTrue);
      expect(embed.isHls, isFalse);
      expect(embed.isVideoFile, isFalse);
      expect(embed.isPlayableDirect, isFalse);
      expect(embed.bestUrl, 'https://voe.sx/e/abc?hls=1');

      const mkv = AnimeStreamSource(
        server: 'Direct',
        type: 'video',
        url: 'https://cdn.example.com/ep1.mkv',
      );
      expect(mkv.isEmbed, isFalse);
      expect(mkv.isHls, isFalse);
      expect(mkv.isVideoFile, isTrue);
      expect(mkv.isPlayableDirect, isTrue);

      const hls = AnimeStreamSource(
        server: 'AniKoto',
        type: 'hls',
        url: 'https://cdn.example.com/master.m3u8',
        proxyUrl: 'http://127.0.0.1:9999/hls?t=sig',
      );
      expect(hls.isHls, isTrue);
      expect(hls.bestUrl, 'http://127.0.0.1:9999/hls?t=sig');
    });

    test('buildHlsPlayerHtml & buildEmbedPlayerHtml generate full controls', () {
      final noSubHtml = buildHlsPlayerHtml(
        streamUrl: 'http://127.0.0.1:8080/hls?t=ep1.mp4',
        isHls: false,
      );
      expect(noSubHtml, contains('<video id="v" playsinline autoplay preload="auto"></video>'));
      expect(noSubHtml, contains('cdnjs.cloudflare.com/ajax/libs/hls.js/1.5.17/hls.min.js'));
      expect(noSubHtml, contains('scrubWrap'));
      expect(noSubHtml, contains('-10s'));
      expect(noSubHtml, contains('+10s'));
      expect(noSubHtml, contains('Lock'));
      expect(noSubHtml, contains('setPlaybackSpeed'));
      expect(noSubHtml, contains('setVideoFit'));
      expect(noSubHtml, contains('setSubtitleSize'));
      expect(noSubHtml, contains('setHlsLevel'));

      final embedHtml = buildEmbedPlayerHtml('https://voe.sx/e/test?a=1&b=2');
      expect(embedHtml, contains('<iframe id="embedFrame"'));
      expect(embedHtml, contains('allowfullscreen'));
      expect(embedHtml, contains('https://voe.sx/e/test?a=1&amp;b=2'));
    });
  });

  group('On-device AnimeApi home, caching & extension failover', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      AnimeExtensionManager.instance.resetForTest(
        enabledSourceIds: {'srcA', 'srcB'},
      );
    });

    test('parseScheduleForDayList parses AniList airing schedule entries', () {
      final day = DateTime(2026, 6, 1, 14, 0);
      final items = parseScheduleForDayList(
        [
          {
            'episode': 1100,
            'airingAt': day.millisecondsSinceEpoch ~/ 1000,
            'media': {
              'id': 21,
              'title': {'english': 'One Piece'},
              'status': 'RELEASING',
              'format': 'TV',
            },
          },
        ],
        day,
      );
      expect(items.length, 1);
      expect(items.first.episode, 1100);
      expect(items.first.title.title, 'One Piece');
    });

    test('resolveWatch fails over across on-device sources when excludeProviders is passed', () async {
      final reg = AnimeSourceRegistry(
        sourcesOverride: [
          _FakeAnimeSource(
            id: 'srcA',
            name: 'SourceA',
            streamUrl: 'https://cdn.example.com/a.m3u8',
            priority: 100,
          ),
          _FakeAnimeSource(
            id: 'srcB',
            name: 'SourceB',
            streamUrl: 'https://cdn.example.com/b.m3u8',
            priority: 90,
          ),
        ],
      );
      final api = AnimeApi(
        client: MockClient((_) async => http.Response('{}', 404)),
        registry: reg,
      );
      const anime = AnimeTitle(
        id: 'anilist:154587',
        title: 'Frieren',
        status: 'FINISHED',
        format: 'TV',
      );

      final first = await api.resolveWatch(anime: anime, episodeNumber: 1);
      expect(first.payload?.provider, 'SourceA');
      expect(first.payload?.streams.first.url, 'https://cdn.example.com/a.m3u8');

      final failover = await api.resolveWatch(
        anime: anime,
        episodeNumber: 1,
        excludeProviders: const ['SourceA'],
      );
      expect(failover.payload?.provider, 'SourceB');
      expect(failover.payload?.streams.first.url, 'https://cdn.example.com/b.m3u8');
    });

    test('AnimeApi.home() populates SharedPreferences & preserves cache on empty refresh', () async {
      var callCount = 0;
      final mockClient = MockClient((req) async {
        if (req.url.host == 'graphql.anilist.co') {
          callCount += 1;
          if (callCount == 1) {
            return http.Response(
              jsonEncode({
                'data': {
                  'trending': {
                    'media': [
                      {
                        'id': 154587,
                        'title': {'english': 'Frieren'},
                        'status': 'FINISHED',
                        'format': 'TV',
                        'episodes': 28,
                      }
                    ],
                  },
                  'seasonal': {'media': []},
                  'popular': {'media': []},
                  'airing': {'airingSchedules': []},
                },
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          return http.Response(
            jsonEncode({
              'data': {
                'trending': {'media': []},
                'seasonal': {'media': []},
                'popular': {'media': []},
                'airing': {'airingSchedules': []},
              },
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response('{}', 404);
      });

      final reg = AnimeSourceRegistry(sourcesOverride: const []);
      final api = AnimeApi(client: mockClient, registry: reg);

      final res = await api.home();
      expect(res.ok, isTrue);
      expect(res.data?.trending.length, 1);

      await Future<void>.delayed(const Duration(milliseconds: 20));
      final cached = await api.cachedHome();
      expect(cached.home.trending.length, 1);

      final emptyRefresh = await api.home();
      expect(emptyRefresh.ok, isFalse);

      final stillCached = await api.cachedHome();
      expect(stillCached.home.trending.length, 1);
    });
  });

  group('episode search, sorting, and pagination helpers', () {
    final sampleEpisodes = List.generate(
      60,
      (i) => AnimeEpisode(
        number: i + 1,
        title: i == 11
            ? 'The Elven Mage Awakens'
            : (i == 29 ? 'Journey to Ende' : 'Episode ${i + 1}'),
        anilistId: '154587',
        filler: i == 4 || i == 25,
      ),
    );

    test('filterAndOrderEpisodes preserves originalIndex across search, sort, and filler filters', () {
      final byNum = filterAndOrderEpisodes(sampleEpisodes, query: '#12');
      expect(byNum.length, 1);
      expect(byNum.first.originalIndex, 11);
      expect(byNum.first.episode.number, 12);

      final byTitle = filterAndOrderEpisodes(sampleEpisodes, query: 'ende');
      expect(byTitle.length, 1);
      expect(byTitle.first.originalIndex, 29);

      final noFiller = filterAndOrderEpisodes(
        sampleEpisodes,
        hideFiller: true,
        newestFirst: true,
      );
      expect(noFiller.length, 58);
      expect(noFiller.first.episode.number, 60);
      expect(noFiller.first.originalIndex, 59);
      expect(noFiller.any((e) => e.episode.filler), isFalse);
    });

    test('paginateEpisodeList, range labels, and current-episode page lookup', () {
      final asc = filterAndOrderEpisodes(sampleEpisodes);
      final page0 = paginateEpisodeList(asc, page: 0, pageSize: 25);
      expect(page0.totalPages, 3);
      expect(page0.items.length, 25);
      expect(episodePageRangeLabel(asc, 0, 25), '1\u201325');
      expect(episodePageRangeLabel(asc, 1, 25), '26\u201350');
      expect(episodePageRangeLabel(asc, 2, 25), '51\u201360');

      expect(pageIndexForOriginalEpisode(asc, 0, pageSize: 25), 0);
      expect(pageIndexForOriginalEpisode(asc, 29, pageSize: 25), 1);
      expect(pageIndexForOriginalEpisode(asc, 59, pageSize: 25), 2);

      final desc = filterAndOrderEpisodes(sampleEpisodes, newestFirst: true);
      expect(episodePageRangeLabel(desc, 0, 25), '60\u201336');
      expect(pageIndexForOriginalEpisode(desc, 59, pageSize: 25), 0);
      expect(pageIndexForOriginalEpisode(desc, 0, pageSize: 25), 2);
    });
  });
}
