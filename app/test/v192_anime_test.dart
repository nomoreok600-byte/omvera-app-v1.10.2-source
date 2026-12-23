// v1.9.2 LEGAL ANIME: 3-way compact switcher persistence/no-18+/
// restore, AniList/Jikan/Muse parsing fixtures, episode matching,
// library partition, unavailable state, phone-width goldens.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/anime/anime_api.dart';
import 'package:xcomix/anime/anime_detail.dart';
import 'package:xcomix/anime/anime_library.dart';
import 'package:xcomix/anime/anime_models.dart';
import 'package:xcomix/anime/anime_player.dart';
import 'package:xcomix/anime/anime_screens.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/fx.dart';
import 'package:xcomix/main.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/home.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/novels/media_switcher.dart';
import 'package:xcomix/screens/you.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

import 'audit_part2_harness.dart';

AnimeTitle _anime(String id, String title, {int score = 86}) => AnimeTitle(
      id: id,
      title: title,
      romaji: title,
      description: 'A hero rises in a world of magic and monsters, fighting to '
          'protect the people he loves while a hidden power awakens.',
      genres: const ['Action', 'Fantasy', 'Adventure'],
      score: score,
      episodes: 24,
      durationMin: 24,
      format: 'TV',
      season: 'FALL',
      seasonYear: 2026,
      status: 'RELEASING',
      studio: 'Studio Example',
      trailerYoutubeId: 'dQw4w9WgXcQ',
      characters: const ['Jin Mori', 'Ha-eun', 'Baek'],
    );

final _catalog = [
  _anime('anilist:1', 'Solo Leveling Season 2'),
  _anime('anilist:2', 'Frieren: Beyond Journey End', score: 91),
  _anime('anilist:3', 'Spy x Family', score: 84),
  _anime('anilist:4', 'One Punch Man', score: 83),
  _anime('anilist:5', 'Re:ZERO Starting Life', score: 85),
  _anime('anilist:6', 'Mushoku Tensei', score: 87),
  _anime('anilist:7', 'Attack on Titan', score: 89),
  _anime('anilist:8', 'Jujutsu Kaisen', score: 86),
  _anime('anilist:9', 'Demon Slayer', score: 84),
];

class _FakeAnimeApi extends AnimeApi {
  @override
  Future<AnimePage> trending({int page = 1}) async =>
      AnimePage(_catalog, false);
  @override
  Future<AnimePage> seasonal({int page = 1}) async =>
      AnimePage(_catalog.reversed.toList(), false);
  @override
  Future<AnimePage> topRated({int page = 1}) async =>
      AnimePage(_catalog, false);
  @override
  Future<AnimePage> latest({int page = 1}) async => AnimePage.empty;
  @override
  Future<List<AnimeGenreItem>> genresCatalog() async =>
      const [];
  @override
  Future<List<MuseVideo>> museLatest() async => const [
        MuseVideo(
            videoId: 'abc123XYZ09', title: '《Spy x Family》EP12 [Muse Asia]'),
        MuseVideo(
            videoId: 'def456XYZ09',
            title: '《One Punch Man Season 3》EP05 [Muse Asia]'),
      ];
  @override
  Future<List<AiringItem>> scheduleForDay(DateTime day) async =>
      [
        AiringItem(
            title: _catalog[0],
            episode: 7,
            airingAt: DateTime(day.year, day.month, day.day, 21, 30)),
        AiringItem(
            title: _catalog[2],
            episode: 12,
            airingAt: DateTime(day.year, day.month, day.day, 23, 0)),
      ];
}

class _SwitchSource implements SourceClient {
  _SwitchSource(this.key, this.prefix, this.defaultType);
  @override
  final String key;
  final String prefix;
  @override
  final String defaultType;
  @override
  String get origin => 'https://example.invalid';
  @override
  bool get isAdult => false;
  List<ListItem> _items() => [
        for (var i = 0; i < 14; i++)
          ListItem(
            url: 'https://example.invalid/$key-$i',
            title: '$prefix Title $i',
            status: 'Ongoing',
            genres: const ['Action'],
            latestChapter: '${10 + i}',
          ),
      ];
  @override
  Future<List<ListItem>> latest({int page = 1}) async => _items();
  @override
  Future<List<ListItem>> popular() async => _items();
  Future<List<ListItem>> popularPage(int page) async => _items();
  @override
  Future<List<ListItem>> completed({int page = 1}) async => _items();
  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async => _items();
  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async =>
      _items();
  @override
  Future<List<Genre>> genreList() async => [
        Genre(
            id: 'a',
            name: 'Action',
            slug: 'Action',
            partition: 'safe',
            isAdult: false),
      ];
  @override
  Future<MangaDetail> detail(String detailUrl) async =>
      throw UnimplementedError();
  @override
  Future<List<String>> chapterPages(String chapterUrl, String mangaUrl) async =>
      const [];
  String detailUrlForSlug(String slug) => 'https://example.invalid/$slug';
}

class _SwitchStore extends AppStore {
  final _mangaCatalog = CatalogService(
      safeSources: [_SwitchSource('katana', 'MangaHero', 'Manga')],
      adultSources: const []);
  final _novelCatalog = CatalogService(
      safeSources: [_SwitchSource('fwn-net', 'NovelTale', 'Novel')],
      adultSources: const []);
  @override
  CatalogService get catalog => isNovel ? _novelCatalog : _mangaCatalog;
  @override
  void noteLoadFailed() {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    for (final family in ['Roboto', 'MaterialIcons']) {
      final loader = FontLoader(family);
      final files = family == 'Roboto'
          ? [
              'test/fonts/Roboto-Regular.ttf',
              'test/fonts/Roboto-Medium.ttf',
              'test/fonts/Roboto-Bold.ttf',
            ]
          : ['test/fonts/MaterialIcons-Regular.otf'];
      for (final file in files) {
        final bytes = await File(file).readAsBytes();
        loader.addFont(Future.value(ByteData.view(bytes.buffer)));
      }
      await loader.load();
    }
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null,
    );
    AnimeApi.instance = _FakeAnimeApi();
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AnimeLibrary.instance.resetForTest();
  });

  group('3-way switcher', () {
    test('anime persists and stays Safe while manga keeps 18+ mode', () async {
      SharedPreferences.setMockInitialValues({'xcomix_adult': '1'});
      final store = AppStore();
      await store.init();
      expect(store.adult, isTrue);
      await store.setMediaMode(MediaMode.anime);
      expect(store.isAnime, isTrue);
      expect(store.adult, isFalse, reason: 'anime is Safe-only');
      expect(store.mangaAdult, isTrue, reason: 'manga 18+ mode preserved');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('xcomix_media_mode'), 'anime');
      await store.setMediaMode(MediaMode.manga);
      expect(store.adult, isTrue, reason: 'manga mode restored');

      SharedPreferences.setMockInitialValues(
          {'xcomix_adult': '1', 'xcomix_media_mode': 'anime'});
      final store2 = AppStore();
      await store2.init();
      expect(store2.isAnime, isTrue);
      expect(store2.adult, isFalse);
      expect(store2.mangaAdult, isTrue);
    });

    testWidgets('three compact boxes, tap switches', (tester) async {
      final store = AppStore();
      await tester.runAsync(() => store.init());
      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: store,
          child: MaterialApp(
            theme: XcomixTheme.themeFor(false),
            home: const Scaffold(
              body:
                  Padding(padding: EdgeInsets.all(16), child: MediaSwitcher()),
            ),
          ),
        ),
      );
      expect(find.text('Manga'), findsOneWidget);
      expect(find.text('Novels'), findsOneWidget);
      expect(find.text('Anime'), findsOneWidget);
      // Compact (user): whole switcher well under the old big boxes.
      expect(tester.getSize(find.byType(MediaSwitcher)).height, lessThan(84));
      await tester.tap(find.text('Anime'));
      await tester.pump(const Duration(milliseconds: 400));
      expect(store.isAnime, isTrue);
      await tester.tap(find.text('Novels'));
      await tester.pump(const Duration(milliseconds: 400));
      expect(store.isNovel, isTrue);
      await tester.tap(find.text('Manga'));
      await tester.pump(const Duration(milliseconds: 400));
      expect(store.media, MediaMode.manga);
    });
  });

  group('parsing fixtures', () {
    test('AniList media: fields, HTML strip, YouTube-only episodes', () {
      final a = parseAniListMedia({
        'id': 21,
        'title': {'english': 'One Piece', 'romaji': 'ONE PIECE'},
        'coverImage': {'large': 'https://img/cover.jpg'},
        'description': 'Luffy &amp; crew<br>sail on.',
        'genres': ['Action', 'Adventure'],
        'averageScore': 88,
        'episodes': 1100,
        'duration': 24,
        'format': 'TV',
        'season': 'FALL',
        'seasonYear': 1999,
        'status': 'RELEASING',
        'trailer': {'id': 'trailer1234', 'site': 'youtube'},
        'studios': {
          'nodes': [
            {'name': 'Toei Animation'}
          ]
        },
        'streamingEpisodes': [
          {
            'title': 'Episode 1 - Romance Dawn',
            'url': 'https://www.youtube.com/watch?v=ep1video123',
            'thumbnail': 'https://img/ep1.jpg',
            'site': 'YouTube',
          },
          {
            'title': 'Episode 2',
            'url': 'https://unofficial.example/watch/2',
            'site': 'Other',
          },
        ],
        'characters': {
          'nodes': [
            {
              'name': {'full': 'Monkey D. Luffy'}
            }
          ]
        },
      });
      expect(a.id, 'anilist:21');
      expect(a.title, 'One Piece');
      expect(a.description, 'Luffy & crew\nsail on.');
      expect(a.studio, 'Toei Animation');
      expect(a.trailerYoutubeId, 'trailer1234');
      expect(a.characters, ['Monkey D. Luffy']);
      expect(a.streamingEpisodes.length, 1,
          reason: 'non-YouTube streaming links are dropped');
      expect(a.streamingEpisodes.single.number, 1);
    });

    test('Jikan list: score scale, hentai dropped', () {
      final list = parseJikanList({
        'data': [
          {
            'mal_id': 52991,
            'title': 'Sousou no Frieren',
            'title_english': 'Frieren',
            'images': {
              'jpg': {'large_image_url': 'https://img/f.jpg'}
            },
            'synopsis': 'An elf mage reflects.',
            'score': 9.3,
            'episodes': 28,
            'duration': '24 min per ep',
            'type': 'TV',
            'season': 'fall',
            'year': 2023,
            'genres': [
              {'name': 'Adventure'}
            ],
            'studios': [
              {'name': 'Madhouse'}
            ],
            'trailer': {'youtube_id': 'frieren1234'},
          },
          {
            'mal_id': 999,
            'title': 'Adult Thing',
            'genres': [
              {'name': 'Hentai'}
            ],
          },
        ],
      });
      expect(list.length, 1);
      expect(list.single.score, 93);
      expect(list.single.durationMin, 24);
      expect(list.single.season, 'FALL');
    });

    test('Muse RSS parse + episode matching by title', () {
      const xml = '''
<feed><entry><yt:videoId>vid00000001</yt:videoId>
<title>《Spy x Family》EP12 [Muse Asia]</title>
<published>2026-12-13T12:00:00+00:00</published>
<media:group><media:thumbnail url="https://i.ytimg.com/vi/vid00000001/hqdefault.jpg"/></media:group>
</entry><entry><yt:videoId>vid00000002</yt:videoId>
<title>《Spy x Family》EP11 [Muse Asia]</title>
<published>2026-12-06T12:00:00+00:00</published>
</entry><entry><yt:videoId>vid00000003</yt:videoId>
<title>《Other Show》EP01 [Muse Asia]</title>
<published>2026-12-06T12:00:00+00:00</published>
</entry></feed>''';
      final videos = parseMuseRss(xml);
      expect(videos.length, 3);
      final matched =
          matchMuseEpisodes(_anime('anilist:3', 'Spy x Family'), videos);
      expect(matched.map((e) => e.number), [11, 12]);
      expect(matched.first.site, contains('Muse Asia'));
    });

    test('youtube id extraction rejects non-YouTube', () {
      expect(youtubeIdFromUrl('https://youtu.be/abc123XYZ09'), 'abc123XYZ09');
      expect(youtubeIdFromUrl('https://www.youtube.com/embed/abc123XYZ09'),
          'abc123XYZ09');
      expect(youtubeIdFromUrl('https://example.com/watch?v=abc'), '');
      expect(episodeNumberFromTitle('Episode 1089'), 1089);
      expect(stripHtml('<p>Hi &quot;there&quot;</p>'), 'Hi "there"');
    });
  });

  group('library partition', () {
    test('watchlist/history separate, one history entry per series', () async {
      final lib = AnimeLibrary.instance;
      await lib.toggleWatchlist(_catalog[0]);
      await lib.recordWatch(_catalog[0],
          episodeNumber: 1, youtubeId: 'ep1video123');
      await lib.recordWatch(_catalog[0],
          episodeNumber: 2, youtubeId: 'ep2video123', positionSec: 300);
      expect(lib.watchlistCount, 1);
      expect(lib.historyCount, 1, reason: 'one entry per series');
      expect(lib.history.single.episodeNumber, 2);
      expect(lib.history.single.positionSec, 300);

      // Manga/novel partitions stay empty in anime mode.
      SharedPreferences.setMockInitialValues({});
      final store = AppStore();
      await store.init();
      await store.setMediaMode(MediaMode.anime);
      expect(store.guestBookmarkMangas(), isEmpty);
      expect(store.libraryBookmarkCount, 0);
      expect(store.libraryHistoryCount, 0);
    });
  });

  group('unavailable state', () {
    testWidgets('no official episode shows honest state + watchlist',
        (tester) async {
      auditSetPhone(tester);
      final store = AppStore();
      await tester.runAsync(() => store.init());
      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: store,
          child: MaterialApp(
            theme: XcomixTheme.themeFor(false),
            home: AnimeDetailScreen(
              anime: _anime('anilist:99', 'Obscure Gem'),
              episodesOverride: const [],
              loadRemote: false,
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.scrollUntilVisible(
          find.text('No episodes available'), 300,
          scrollable: find.byType(Scrollable).first);
      expect(find.text('No episodes available'), findsOneWidget);
      // v1.9.4: bookmark is icon-only in the action row.
      expect(find.byIcon(Icons.bookmark_border), findsOneWidget);
    });
  });

  group('instant media switch (user bug)', () {
    testWidgets('shell tabs rebuild in new media, both directions',
        (tester) async {
      auditSetPhone(tester);
      clearHomeModeCacheForTest();
      final store = _SwitchStore();
      await tester.runAsync(() => store.init());
      await tester.pumpWidget(
        ChangeNotifierProvider<AppStore>.value(
          value: store,
          child: MaterialApp(
            theme: XcomixTheme.themeFor(false),
            home: const MainShell(),
          ),
        ),
      );
      Future<void> settle() async {
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 300));
        }
      }

      await settle();
      expect(find.textContaining('MangaHero'), findsWidgets,
          reason: 'manga home first');
      expect(find.text('SAFE'), findsOneWidget);

      // You tab -> Novels: Home/Browse must show novels instantly.
      await tester.tap(find.descendant(
          of: find.byType(GlassNavBar), matching: find.text('You')));
      await settle();
      await tester.scrollUntilVisible(find.text('Novels'), 200);
      await tester.tap(find.text('Novels'));
      await settle();
      expect(store.isNovel, isTrue);
      expect(find.text('SAFE'), findsNothing, reason: 'no 18+ pill in novels');
      await tester.tap(find.descendant(
          of: find.byType(GlassNavBar), matching: find.text('Home')));
      await settle();
      expect(find.textContaining('NovelTale'), findsWidgets,
          reason: 'novel home without manual refresh');
      expect(find.textContaining('MangaHero'), findsNothing,
          reason: 'no stale manga on novel home');
      await tester.tap(find.descendant(
          of: find.byType(GlassNavBar), matching: find.text('Browse')));
      await settle();
      expect(find.textContaining('NovelTale'), findsWidgets,
          reason: 'novel browse without manual refresh');
      expect(find.textContaining('MangaHero'), findsNothing);

      // Anime: home/browse/library switch, Safe/18+ pill hidden.
      await tester.tap(find.descendant(
          of: find.byType(GlassNavBar), matching: find.text('You')));
      await settle();
      await tester.scrollUntilVisible(find.text('Anime'), 200);
      await tester.tap(find.text('Anime'));
      await settle();
      expect(store.isAnime, isTrue);
      expect(find.text('SAFE'), findsNothing);
      await tester.tap(find.descendant(
          of: find.byType(GlassNavBar), matching: find.text('Home')));
      await settle();
      expect(find.textContaining('NovelTale'), findsNothing,
          reason: 'no stale novels on anime home');
      expect(find.textContaining('MangaHero'), findsNothing);

      // Back to Manga: manga content returns instantly, pill back.
      await tester.tap(find.descendant(
          of: find.byType(GlassNavBar), matching: find.text('You')));
      await settle();
      await tester.scrollUntilVisible(find.text('Manga'), 200);
      await tester.tap(find.text('Manga'));
      await settle();
      expect(find.text('SAFE'), findsOneWidget);
      await tester.tap(find.descendant(
          of: find.byType(GlassNavBar), matching: find.text('Home')));
      await settle();
      expect(find.textContaining('MangaHero'), findsWidgets,
          reason: 'manga home restored without refresh');
      expect(find.textContaining('NovelTale'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('goldens (phone width)', () {
    setUp(() {
      // v1.9.3: detail/player now embed comments; serve canned ones.
      HttpOverrides.global = AuditHttpOverrides();
      AuditHttpOverrides.routeOverride = (method, uri, body) {
        if (method == 'GET' && uri.path == '/api/comments') {
          return (200, {
            'data': [
              {
                'id': 1,
                'user': {'username': 'manga_fan'},
                'body': 'This season is going crazy.',
                'created_at': DateTime.now()
                    .subtract(const Duration(seconds: 30))
                    .toIso8601String(),
                'likes': 4,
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
    Future<void> shot(WidgetTester tester, String name, Widget home,
        {bool signedIn = true}) async {
      auditSetPhone(tester);
      SharedPreferences.setMockInitialValues({});
      AnimeLibrary.instance.resetForTest();
      final store = AuditStore(
        signedIn: signedIn,
        adult: false,
        user: signedIn
            ? const {
                'id': 'me',
                'username': 'rifat',
                'email': 'rifat@example.com',
              }
            : null,
      );
      await tester.runAsync(() async {
        await store.init();
        await store.setMediaMode(MediaMode.anime);
        await AnimeLibrary.instance.toggleWatchlist(_catalog[1]);
        await AnimeLibrary.instance.recordWatch(_catalog[0],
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
      await expectLater(find.byType(MaterialApp),
          matchesGoldenFile('goldens/v192/$name.png'));
    }

    testWidgets('you 3-box signed in', (tester) async {
      await shot(
          tester, 'you-3box-signed-in', const Scaffold(body: YouScreen()));
    });
    testWidgets('you 3-box signed out', (tester) async {
      await shot(
          tester, 'you-3box-signed-out', const Scaffold(body: YouScreen()),
          signedIn: false);
    });
    testWidgets('anime home', (tester) async {
      await shot(tester, 'anime-home',
          Scaffold(body: AnimeHomeScreen(onGoBrowse: () {})));
    });
    testWidgets('anime browse', (tester) async {
      await shot(tester, 'anime-browse',
          Scaffold(body: AnimeBrowseScreen(itemsOverride: _catalog)));
    });
    testWidgets('anime detail', (tester) async {
      await shot(
          tester,
          'anime-detail',
          AnimeDetailScreen(
            anime: _catalog[0],
            loadRemote: false,
            episodesOverride: const [
              AnimeEpisode(
                  number: 1,
                  title: 'Episode 1',
                  youtubeId: 'ep1video123',
                  site: 'Muse Asia on YouTube'),
              AnimeEpisode(
                  number: 2,
                  title: 'Episode 2',
                  youtubeId: 'ep2video123',
                  site: 'Muse Asia on YouTube'),
            ],
          ));
    });
    testWidgets('anime player', (tester) async {
      await shot(
          tester,
          'anime-player',
          AnimePlayerScreen(
            anime: _catalog[0],
            embedEnabled: false,
            episodes: const [
              AnimeEpisode(
                  number: 7,
                  title: 'Episode 7',
                  youtubeId: 'ep7video123',
                  site: 'Muse Asia on YouTube'),
              AnimeEpisode(
                  number: 8,
                  title: 'Episode 8',
                  youtubeId: 'ep8video123',
                  site: 'Muse Asia on YouTube'),
            ],
          ));
    });
    testWidgets('anime library', (tester) async {
      await shot(tester, 'anime-library',
          Scaffold(body: AnimeLibraryScreen(onGoBrowse: () {})));
    });
  });
}
