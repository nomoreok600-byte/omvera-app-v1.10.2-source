// MangaKatana on the Mihon contract + Cloudflare Worker (v1.6.0).
//
// No live network is used here: the Worker and the site are both
// scripted through a MockClient injected via the @visibleForTesting
// hook (`testSourceHttpClient`), with per-host call counters so the
// tests can prove which path answered (Worker vs on-phone scrape).
//
// Fixtures are the LIVE shapes, verified 2026-12-01:
// - Worker JSON: the exact response the deployed Worker returned
//   for ?op=latest at ~22:53 (TSUYOSHI ch. 372, 373; "Please Don't
//   Call Me Queen!" ch. 21).
// - /latest HTML: MangaKatana's `<div class="media">` cards (cover
//   picture, title link, "- Update chapter N, N" span, status,
//   genres, /cNNN chapter links).
// - Detail HTML: h1.heading, cover div, author, status, genres,
//   updateAt, /cNNN chapter links.
// - Chapter HTML: the `var thzq = [...]` tokenised image array.
//
// Run with: flutter test test/v160_katana_contract_test.dart
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/sources/katana.dart';
import 'package:xcomix/sources/katana_worker.dart';
import 'package:xcomix/sources/manga_source.dart';
import 'package:xcomix/sources/registry.dart';

/// Worker ?op=latest response, live shape (2026-12-01 ~22:53).
const _workerLatestJson = '''
{"op":"latest","page":1,"count":2,"fetch_ok":true,"source_status":200,
"html_bytes":126283,"json_bytes":6590,"fetch_ms":1136,"parse_ms":0,
"items":[
{"title":"TSUYOSHI","url":"https://mangakatana.com/manga/tsuyoshi.24449",
"cover":"https://mangakatana.com/imgs/cover/09c/17/ef68f.webp",
"latestChapter":"372, 373","status":"Ongoing","updatedAgo":"18 minutes ago",
"genres":["Action","Adventure","Drama","Sports","Martial Arts","Comedy","Shounen","Overpowered MC"]},
{"title":"Please Don't Call Me Queen!","url":"https://mangakatana.com/manga/please-dont-call-me-queen.24806",
"cover":"https://mangakatana.com/imgs/cover/09c/19/15174.webp",
"latestChapter":"21","status":"Ongoing","updatedAgo":"19 minutes ago",
"genres":["Comedy","Fantasy","Historical","Romance","Shoujo","Harem"]}
]}
''';

/// MangaKatana /latest page, live shape. Titles here deliberately
/// differ from the Worker fixture (One Piece vs Queen) so a test can
/// tell which path answered.
const _latestHtml = '''
<html><body>
<div class="media">
<a href="https://mangakatana.com/manga/tsuyoshi.24449"><picture><source srcset="https://mangakatana.com/imgs/cover/09c/17/ef68f.webp"><img src="https://mangakatana.com/imgs/cover/09c/17/ef68f.jpg" alt="[Cover]"></picture></a>
<h3 class="title"><a href="https://mangakatana.com/manga/tsuyoshi.24449">TSUYOSHI</a><span>- Update chapter 372, 373</span></h3>
<div class="status Ongoing">Ongoing</div>
<div class="date">18 minutes ago</div>
<div class="genres"><a href="https://mangakatana.com/genre/action">Action</a><a href="https://mangakatana.com/genre/adventure">Adventure</a></div>
<a href="https://mangakatana.com/manga/tsuyoshi.24449/c372">Chapter 372</a>
<a href="https://mangakatana.com/manga/tsuyoshi.24449/c373">Chapter 373</a>
</div>
<div class="media">
<a href="https://mangakatana.com/manga/one-piece.49"><img src="https://mangakatana.com/imgs/cover/09c/01/onepiece.jpg" alt="[Cover]"></a>
<h3 class="title"><a href="https://mangakatana.com/manga/one-piece.49">One Piece</a><span>- Update chapter 1110</span></h3>
<div class="status Completed">Completed</div>
<div class="date">2 hours ago</div>
<div class="genres"><a href="https://mangakatana.com/genre/action">Action</a></div>
<a href="https://mangakatana.com/manga/one-piece.49/c1110">Chapter 1110</a>
</div>
</body></html>
''';

/// MangaKatana detail page, live shape (One Piece, 2 chapters).
const _detailHtml = '''
<html><head>
<meta property="og:title" content="One Piece">
<meta property="og:description" content="Summary: Pirates sail the seas.">
<meta property="og:image" content="https://mangakatana.com/imgs/cover/09c/01/onepiece.jpg">
</head><body>
<h1 class="heading">One Piece</h1>
<div class="cover"><img src="https://mangakatana.com/imgs/cover/09c/01/onepiece.jpg" alt="[Cover]"></div>
<div class="alt_name">ONE PIECE</div>
<a class="author" href="https://mangakatana.com/author/eiichiro-oda">Eiichiro Oda</a>
<div class="status">Ongoing</div>
<div class="genres"><a href="https://mangakatana.com/genre/action">Action</a><a href="https://mangakatana.com/genre/adventure">Adventure</a></div>
<div class="meta">Status: Ongoing Latest chapter(s): Chapter 1110 <div class="value updateAt">Mar-06-2020</div></div>
<a href="https://mangakatana.com/manga/one-piece.49/c1109">Chapter 1109: Test</a> Mar-01-2020
<a href="https://mangakatana.com/manga/one-piece.49/c1110">Chapter 1110: Test</a> Mar-06-2020
</body></html>
''';

/// MangaKatana chapter page, live shape: the thzq token array.
const _chapterHtml = '''
<html><head><title>Chapter 1110</title></head><body>
<script>var thzq = ["https://i1.mangakatana.com/imgs/pages/a.jpg","https://i1.mangakatana.com/imgs/pages/b.jpg","https://i1.mangakatana.com/imgs/pages/c.jpg"];</script>
</body></html>
''';

/// MangaKatana homepage, live shape for the genre index.
const _homeHtml = '''
<html><body>
<a href="https://mangakatana.com/genre/action">Action</a>
<a href="https://mangakatana.com/genre/adventure">Adventure</a>
<a href="https://mangakatana.com/genre/romance">Romance</a>
</body></html>
''';

http.Response _ok(String body) => http.Response(body, 200);
http.Response _fail(int code) => http.Response('error', code);

/// Scripted client: the Worker host and mangakatana.com are served
/// from per-key scripts; anything else 500s. [calls] records how
/// many times each key was fetched, so tests prove which path
/// answered (Worker vs scrape).
class _ScriptedClient {
  _ScriptedClient({
    http.Response? workerLatest,
    http.Response? workerSearch,
    http.Response? latest,
    http.Response? search,
    http.Response? detail,
    http.Response? chapter,
    http.Response? home,
    http.Response? genre,
  })  : _workerLatest = workerLatest,
        _workerSearch = workerSearch,
        _latest = latest,
        _search = search,
        _detail = detail,
        _chapter = chapter,
        _home = home,
        _genre = genre;

  final http.Response? _workerLatest;
  final http.Response? _workerSearch;
  final http.Response? _latest;
  final http.Response? _search;
  final http.Response? _detail;
  final http.Response? _chapter;
  final http.Response? _home;
  final http.Response? _genre;

  final Map<String, int> calls = {};

  MockClient get client => MockClient((request) async {
        final url = request.url;
        final host = url.host;
        String key;
        http.Response? res;
        if (host.contains('workers.dev')) {
          final op = url.queryParameters['op'];
          if (op == 'search') {
            key = 'worker:search';
            res = _workerSearch;
          } else {
            key = 'worker:latest';
            res = _workerLatest;
          }
        } else if (host.contains('mangakatana.com')) {
          final path = url.path;
          if (path == '/latest' || path.startsWith('/latest/')) {
            key = 'katana:latest';
            res = _latest;
          } else if (path == '/' &&
              url.queryParameters.containsKey('search')) {
            key = 'katana:search';
            res = _search;
          } else if (path == '/manga/one-piece.49') {
            key = 'katana:detail';
            res = _detail;
          } else if (path == '/manga/one-piece.49/c1110') {
            key = 'katana:chapter';
            res = _chapter;
          } else if (path == '/' || path.isEmpty) {
            // Home: genreList() fetches the bare origin, whose
            // path is '' (no trailing slash in the URL).
            key = 'katana:home';
            res = _home;
          } else if (path.startsWith('/genre/')) {
            key = 'katana:genre';
            res = _genre;
          } else {
            key = 'katana:other:$path';
            res = null;
          }
        } else {
          key = 'other:$host';
          res = null;
        }
        calls[key] = (calls[key] ?? 0) + 1;
        return res ?? _fail(500);
      });

  int callsTo(String key) => calls[key] ?? 0;
}

Manga _katanaManga() => Manga(
      id: 'katana--one-piece.49',
      slug: 'one-piece.49',
      title: 'One Piece',
      coverUrl: '',
      status: 'Ongoing',
      type: 'Manga',
      isAdult: false,
      source: 'katana',
      sourceUrl: 'https://mangakatana.com/manga/one-piece.49',
    );

void main() {
  tearDown(() {
    testSourceHttpClient = null;
  });

  group('mangaSourceId (Mihon stable ID)', () {
    test('known vectors: MD5 first 64 bits, sign bit cleared', () {
      // echo -n "mangakatana/en/1" | md5sum -> 2c00190052cab6e1...
      expect(mangaSourceId('MangaKatana', 'en', 1), 3170561626848540385);
      // echo -n "manganato/en/1" | md5sum -> 60da12f0f30937a6...
      expect(mangaSourceId('Manganato', 'en', 1), 6978911398642923430);
    });

    test('deterministic, distinct, always positive', () {
      expect(mangaSourceId('MangaKatana', 'en', 1),
          mangaSourceId('MangaKatana', 'en', 1));
      expect(mangaSourceId('MangaKatana', 'en', 1),
          isNot(mangaSourceId('Manganato', 'en', 1)));
      expect(mangaSourceId('MangaKatana', 'en', 1),
          isNot(mangaSourceId('MangaKatana', 'en', 2)));
      for (final key in [
        'katana',
        'manganato',
        'manhuahot',
        'mangatown',
        'nhentai-to',
        'hentaifox',
        'hentaidb',
        'buddy',
      ]) {
        expect(SourceRegistry.idForKey(key), greaterThan(0));
      }
    });
  });

  group('SourceRegistry', () {
    test('all 13 sources, keys unchanged, 4 safe + 4 adult + 5 novel', () {
      expect(
        SourceRegistry.all.map((s) => s.key).toList(),
        [
          'katana',
          'manganato',
          'manhuahot',
          'mangatown',
          'nhentai-to',
          'hentaifox',
          'hentaidb',
          'buddy',
          'fwn-net',
          'novelweb',
          'fwn-org',
          'novelfull',
          'fwn-com',
        ],
      );
      expect(
        SourceRegistry.novelSourcesList.map((s) => s.key).toList(),
        ['fwn-net', 'novelweb', 'fwn-org', 'novelfull', 'fwn-com'],
      );
      expect(
        SourceRegistry.safeSources.map((s) => s.key).toList(),
        ['katana', 'manganato', 'manhuahot', 'mangatown'],
      );
      expect(
        SourceRegistry.adultSources.map((s) => s.key).toList(),
        ['nhentai-to', 'hentaifox', 'hentaidb', 'buddy'],
      );
      for (final s in SourceRegistry.all) {
        expect(s.key, isNotEmpty);
      }
    });

    test('get by id finds katana; unknown id is null', () {
      final katana = SourceRegistry.get(SourceRegistry.idForKey('katana'));
      expect(katana, isA<KatanaSource>());
      expect(katana!.key, 'katana');
      expect(SourceRegistry.get(999999999), isNull);
      expect(SourceRegistry.get(0), isNull);
    });

    test('getOrStub returns a stub that fails safe, never a crash', () async {
      final stub = SourceRegistry.getOrStub(999999999);
      expect(stub, isA<StubMangaSource>());
      expect(
        () => stub.latest(),
        throwsA(isA<StateError>().having(
          (e) => e.message,
          'message',
          'This title is no longer available.',
        )),
      );
    });

    test('enabled() tri-state matches the old _enabled behaviour', () {
      expect(
        SourceRegistry.enabled(adult: true, adultOnly: true)
            .map((s) => s.key)
            .toList(),
        ['nhentai-to', 'hentaifox', 'hentaidb', 'buddy'],
      );
      expect(
        SourceRegistry.enabled(adult: true, adultOnly: false)
            .map((s) => s.key)
            .toList(),
        ['katana', 'manganato', 'manhuahot', 'mangatown'],
      );
      expect(
        SourceRegistry.enabled(adult: true).map((s) => s.key).toList(),
        ['nhentai-to', 'hentaifox', 'hentaidb', 'buddy'],
      );
      expect(
        SourceRegistry.enabled(adult: false).map((s) => s.key).toList(),
        ['katana', 'manganato', 'manhuahot', 'mangatown'],
      );
    });

    test('getByKey resolves every key', () {
      for (final key in [
        'katana',
        'manganato',
        'manhuahot',
        'mangatown',
        'nhentai-to',
        'hentaifox',
        'hentaidb',
        'buddy',
      ]) {
        expect(SourceRegistry.getByKey(key)?.key, key);
      }
      expect(SourceRegistry.getByKey('nope'), isNull);
    });
  });

  group('KatanaSource contract identity', () {
    test('id/name/lang/baseUrl/versionId agree with the registry', () {
      final katana = KatanaSource();
      expect(katana.id, SourceRegistry.idForKey('katana'));
      expect(katana.id, mangaSourceId('MangaKatana', 'en', 1));
      expect(katana.name, 'MangaKatana');
      expect(katana.lang, 'en');
      expect(katana.baseUrl, katana.origin);
      expect(katana.baseUrl, 'https://mangakatana.com');
      expect(katana.versionId, 1);
      expect(katana.supportsLatest, isTrue);
      expect(katana.headers['User-Agent'], isNotEmpty);
    });
  });

  group('KatanaWorkerClient.parseWorkerResponse', () {
    test('live shape maps to ListItems, latestChapter takes the max',
        () {
      final items = KatanaWorkerClient.parseWorkerResponse(
          jsonDecode(_workerLatestJson) as Map<String, dynamic>);
      expect(items, isNotNull);
      expect(items!.length, 2);
      final tsuyoshi = items[0];
      expect(tsuyoshi.title, 'TSUYOSHI');
      expect(tsuyoshi.url,
          'https://mangakatana.com/manga/tsuyoshi.24449');
      expect(tsuyoshi.coverUrl,
          'https://mangakatana.com/imgs/cover/09c/17/ef68f.webp');
      // "372, 373" -> max "373", same rule as the scraper.
      expect(tsuyoshi.latestChapter, '373');
      expect(tsuyoshi.status, 'Ongoing');
      expect(tsuyoshi.genres, contains('Action'));
      final queen = items[1];
      expect(queen.title, "Please Don't Call Me Queen!");
      expect(queen.latestChapter, '21');
    });

    test('fetch_ok false / missing items -> null (caller falls back)',
        () {
      expect(
          KatanaWorkerClient.parseWorkerResponse({'fetch_ok': false}),
          isNull);
      expect(
          KatanaWorkerClient.parseWorkerResponse(
              {'fetch_ok': true, 'op': 'latest'}),
          isNull);
      expect(
          KatanaWorkerClient.parseWorkerResponse(
              {'fetch_ok': true, 'items': 'nope'}),
          isNull);
    });

    test('fetch_ok true with an empty list is a valid empty page', () {
      expect(
          KatanaWorkerClient.parseWorkerResponse(
              {'fetch_ok': true, 'items': []}),
          isEmpty);
    });

    test('malformed items are skipped, not fatal', () {
      final items = KatanaWorkerClient.parseWorkerResponse({
        'fetch_ok': true,
        'items': [
          {'title': '', 'url': 'https://mangakatana.com/manga/x.1'},
          {
            'title': 'Good',
            'url': 'https://mangakatana.com/manga/good.2',
            'cover': '',
            'latestChapter': '7.5',
            'status': 'Completed',
            'genres': ['Action', '', 'genre'],
          },
          {'title': 'NoUrl'},
        ],
      });
      expect(items!.length, 1);
      expect(items[0].title, 'Good');
      expect(items[0].latestChapter, '7.5');
      expect(items[0].status, 'Completed');
      expect(items[0].genres, ['Action']);
    });
  });

  group('KatanaWorkerClient over HTTP (MockClient)', () {
    test('200 JSON -> items; 500 / bad JSON / fetch_ok false -> null',
        () async {
      final ok = _ScriptedClient(workerLatest: _ok(_workerLatestJson));
      testSourceHttpClient = ok.client;
      const client = KatanaWorkerClient(base: 'https://fake.workers.dev');
      final items = await client.fetchLatest();
      expect(items!.length, 2);
      expect(items[0].title, 'TSUYOSHI');

      final failing = _ScriptedClient(workerLatest: _fail(500));
      testSourceHttpClient = failing.client;
      expect(await client.fetchLatest(), isNull);

      final badJson =
          _ScriptedClient(workerLatest: _ok('this is not json'));
      testSourceHttpClient = badJson.client;
      expect(await client.fetchLatest(), isNull);

      final notOk = _ScriptedClient(
          workerLatest: _ok('{"fetch_ok":false,"source_status":403}'));
      testSourceHttpClient = notOk.client;
      expect(await client.fetchLatest(), isNull);
    });
  });

  group('KatanaSource latest/search: Worker first, scrape fallback', () {
    test('Worker success serves Worker items; origin is not fetched',
        () async {
      final scripted = _ScriptedClient(
        workerLatest: _ok(_workerLatestJson),
        workerSearch: _ok(_workerLatestJson),
        latest: _ok(_latestHtml),
        search: _ok(_latestHtml),
      );
      testSourceHttpClient = scripted.client;
      final katana = KatanaSource(
          worker: const KatanaWorkerClient(base: 'https://fake.workers.dev'));

      final latest = await katana.latest();
      expect(
          latest.map((i) => i.title),
          contains("Please Don't Call Me Queen!"),
          reason: 'Worker-only title proves the Worker answered');
      expect(scripted.callsTo('katana:latest'), 0);

      final search = await katana.search('queen');
      expect(search.map((i) => i.title),
          contains("Please Don't Call Me Queen!"));
      expect(scripted.callsTo('katana:search'), 0);
    });

    test('Worker failure falls back to the on-phone scrape', () async {
      final scripted = _ScriptedClient(
        workerLatest: _fail(500),
        workerSearch: _fail(500),
        latest: _ok(_latestHtml),
        search: _ok(_latestHtml),
      );
      testSourceHttpClient = scripted.client;
      final katana = KatanaSource(
          worker: const KatanaWorkerClient(base: 'https://fake.workers.dev'));

      final latest = await katana.latest();
      expect(latest.map((i) => i.title), contains('One Piece'));
      expect(latest.map((i) => i.title),
          isNot(contains("Please Don't Call Me Queen!")));
      expect(scripted.callsTo('katana:latest'), 1);
      // Scraper parity: max chapter of "372, 373" is "373".
      expect(
          latest.firstWhere((i) => i.title == 'TSUYOSHI').latestChapter,
          '373');

      final search = await katana.search('one piece');
      expect(search.map((i) => i.title), contains('One Piece'));
      expect(scripted.callsTo('katana:search'), 1);
    });
  });

  group('KatanaSource getMangaUpdate (detail split)', () {
    test('both halves, details-only, chapters-only, neither', () async {
      final scripted = _ScriptedClient(detail: _ok(_detailHtml));
      testSourceHttpClient = scripted.client;
      final katana = KatanaSource(
          worker: const KatanaWorkerClient(base: 'https://fake.workers.dev'));
      final manga = _katanaManga();

      final both = await katana.getMangaUpdate(manga, const []);
      expect(both.detail, isNotNull);
      expect(both.detail!.manga.title, 'One Piece');
      expect(both.chapters.length, 2);
      expect(both.chapters.last.number, '1110');

      final chaptersOnly =
          await katana.getMangaUpdate(manga, const [], fetchDetails: false);
      expect(chaptersOnly.detail, isNull);
      expect(chaptersOnly.chapters.length, 2);

      final detailsOnly =
          await katana.getMangaUpdate(manga, const [], fetchChapters: false);
      expect(detailsOnly.detail, isNotNull);
      expect(detailsOnly.chapters, isEmpty);

      final callsBefore = scripted.callsTo('katana:detail');
      final neither = await katana.getMangaUpdate(manga, const [],
          fetchDetails: false, fetchChapters: false);
      expect(neither.detail, isNull);
      expect(neither.chapters, isEmpty);
      expect(scripted.callsTo('katana:detail'), callsBefore,
          reason: 'neither half wanted -> no fetch at all');
    });
  });

  group('KatanaSource getPageList / getImageUrl', () {
    test('chapter pages become Ready Pages with index + imageUrl',
        () async {
      final scripted = _ScriptedClient(chapter: _ok(_chapterHtml));
      testSourceHttpClient = scripted.client;
      final katana = KatanaSource(
          worker: const KatanaWorkerClient(base: 'https://fake.workers.dev'));
      final chapter = Chapter(
        id: 'https://mangakatana.com/manga/one-piece.49/c1110',
        mangaId: '',
        number: '1110',
        title: 'Chapter 1110',
      );

      final pages = await katana.getPageList(chapter);
      expect(pages.length, 3);
      expect(pages.map((p) => p.index).toList(), [0, 1, 2]);
      expect(pages[0].imageUrl,
          'https://i1.mangakatana.com/imgs/pages/a.jpg');
      expect(pages[2].imageUrl,
          'https://i1.mangakatana.com/imgs/pages/c.jpg');
      for (final p in pages) {
        expect(p.url, chapter.id);
        expect(p.state, PageLoadState.ready);
      }
      expect(await katana.getImageUrl(pages[0]),
          'https://i1.mangakatana.com/imgs/pages/a.jpg');
    });
  });

  group('KatanaSource getFilterList / getSearchManga', () {
    test('genre filter is All-only until the index is fetched', () async {
      final scripted = _ScriptedClient(home: _ok(_homeHtml));
      testSourceHttpClient = scripted.client;
      final katana = KatanaSource(
          worker: const KatanaWorkerClient(base: 'https://fake.workers.dev'));

      var filters = katana.getFilterList();
      expect(filters.length, 1);
      final empty = filters[0] as FilterSelect<String>;
      expect(empty.values, ['All']);

      final genres = await katana.genreList();
      expect(genres.map((g) => g.slug).toList(),
          ['action', 'adventure', 'romance']);

      filters = katana.getFilterList();
      final select = filters[0] as FilterSelect<String>;
      expect(select.values, ['All', 'Action', 'Adventure', 'Romance']);
    });

    test('a selected genre routes getSearchManga to browseGenre',
        () async {
      final scripted = _ScriptedClient(
        home: _ok(_homeHtml),
        genre: _ok(_latestHtml),
      );
      testSourceHttpClient = scripted.client;
      final katana = KatanaSource(
          worker: const KatanaWorkerClient(base: 'https://fake.workers.dev'));
      await katana.genreList();

      final filters = katana.getFilterList();
      final select = filters[0] as FilterSelect<String>;
      select.selectedIndex = 1; // Action
      final page = await katana.getSearchManga(1, 'ignored', filters);
      expect(scripted.callsTo('katana:genre'), 1);
      expect(page.items.map((i) => i.title), contains('One Piece'));
      expect(page.hasNextPage, isTrue);
    });
  });

  group('CatalogService wiring (v1.6.0)', () {
    test('recent serves katana via the Worker; detail via getMangaUpdate',
        () async {
      final scripted = _ScriptedClient(
        workerLatest: _ok(_workerLatestJson),
        detail: _ok(_detailHtml),
      );
      testSourceHttpClient = scripted.client;
      final catalog = CatalogService();

      final recent = await catalog.recent(limit: 6);
      expect(recent.items, isNotEmpty);
      expect(recent.items.any((m) => m.source == 'katana'), isTrue);
      expect(
          recent.items
              .where((m) => m.source == 'katana')
              .map((m) => m.title),
          contains("Please Don't Call Me Queen!"));

      final detail = await catalog.detail(_katanaManga());
      expect(detail.manga.title, 'One Piece');
      expect(detail.chapters.length, 2);
      expect(detail.manga.coverUrl, isNotEmpty);
      expect(detail.author, 'Eiichiro Oda');
    });
  });
}
