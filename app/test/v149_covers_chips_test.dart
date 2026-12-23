// v1.4.9 regressions — Issue 7 (Continue Reading cover) + Issue 8
// (adult Browse chips show author names).
//
// Issue 7 — "THE YOUNG MAS…" COVER FAILS IN CONTINUE READING
// (seq066–seq068): one Continue Reading card shows the branded X
// fallback tile. The card's title is one of the "The Young Mas*"
// titles; every candidate's cover was verified live 2026-11-10
// with the app's exact headers (all 200 — see the live test
// below), so the stored snapshot cover was stale/empty, not the
// live extraction. The source-level fix in this version hardens
// the cover path that feeds those snapshots:
// - MangaKatana serves covers as `lazy-src` on its homepage
//   (35/73 covers) and search pages (35/41) — the shared cover
//   reader only ever looked at data-src/src, so a lazy-src cover
//   resolved only by accident (the src regex matches inside
//   `lazy-src="..."`) and a tag carrying BOTH a placeholder src
//   and a real lazy-src returned the placeholder.
// - `imgUrlFromTag` now reads data-src -> lazy-src -> src
//   explicitly, `pageImages` harvests lazy-src too, and Katana's
//   detail cover uses the same priority instead of a src-only read.
// These tests pin that: a lazy-src-only cover, and a placeholder
// src + real lazy-src, both resolve to the real image URL — never
// a data: URI, never empty.
//
// Issue 8 — ADULT BROWSE FILTER CHIPS SHOW AUTHOR NAMES (seq036):
// chips read "All, 0 Shift, 0.72mm Gatling-Hou, 04matsuko".
// Root cause: nhentai + HentaiFox genreList() scraped the sites'
// /tags/ index — an ALPHABETICAL tag cloud, not a genre list.
// Page 1 alone is sections `#` + `A` (nhentai: 116 tags, median
// gallery count 1, max 652; HentaiFox: 51 tags, same shape), so
// the first chips alphabetically are one-gallery artist handles
// and one-off tags. Fix (v1.4.9): both sources returned the curated
// 24-tag [adultGalleryGenres] list — and the user then reported
// that list was far too short. Fix (v1.5.0, Item 4a): nhentai
// returns the 98-tag live-verified list [verifiedAdultGalleryGenres]
// (HentaiFox top-100 by gallery count, each slug verified live
// 2026-11-11 on nhentai.to) and HentaiFox scrapes its
// popularity-ranked /tags/popular/ index live. These tests pin the
// verified list: 98 real genres, none of the reported author-name
// chips; nhentai builds it with no network call.
//
// Run with: flutter test test/v149_covers_chips_test.dart
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/image_scraper.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/sources/hentaifox.dart';
import 'package:xcomix/sources/katana.dart';
import 'package:xcomix/sources/nhentai.dart';

/// Katana listing fragment in the shape of the live homepage/search
/// pages (2026-11-10): the cover anchor wraps only the <img> and the
/// title anchor follows under the same URL. One cover is lazy-src
/// only; the other carries a data: placeholder src AND a real
/// lazy-src.
const _katanaLazyListing = '''
<div class="list">
  <div class="item">
    <a href="https://mangakatana.com/manga/the-young-master-and-the-maid.1518"><img lazy-src="https://mangakatana.com/imgs/cover/04e/08/98a13.webp" alt="[Cover]"/></a>
    <a href="https://mangakatana.com/manga/the-young-master-and-the-maid.1518">The Young Master and The Maid</a>
  </div>
  <div class="item">
    <a href="https://mangakatana.com/manga/when-trying-to-get-back-at-the-hometown-bullies-another-battle-began.26780"><img src="data:image/svg+xml,%3Csvg%3E%3C/svg%3E" lazy-src="https://mangakatana.com/imgs/cover/09c/22/0519f.webp" alt="[Cover]"/></a>
    <a href="https://mangakatana.com/manga/when-trying-to-get-back-at-the-hometown-bullies-another-battle-began.26780">When Trying to Get Back at the Hometown Bullies, Another Battle Began</a>
  </div>
</div>
''';

/// Katana detail page in the live shape, except the cover <img>
/// carries lazy-src (the case the old src-only detail read missed).
const _katanaLazyDetail = '''
<html><head>
<title>The Young Master and The Maid - MangaKatana</title>
<meta property="og:title" content="The Young Master and The Maid">
<meta property="og:description" content="A young master and his maid.">
<meta property="og:image" content="https://mangakatana.com/imgs/cover/04e/08/98a13.avif">
</head><body>
<h1 class="heading">The Young Master and The Maid</h1>
<div class="cover">
  <picture><source srcset="https://mangakatana.com/imgs/cover/04e/08/98a13.avif" type="image/avif"><source srcset="https://mangakatana.com/imgs/cover/04e/08/98a13.webp" type="image/webp"><img lazy-src="https://mangakatana.com/imgs/cover/04e/08/98a13.webp" alt="[Cover]"></picture>
</div>
<div class="genres"><a>Comedy</a><a>Romance</a></div>
</body></html>
''';

const _expectedAdultSlugs = {
  'big-breasts',
  'sole-female',
  'sole-male',
  'nakadashi',
  'anal',
  'blowjob',
  'group',
  'stockings',
  'full-color',
  'rape',
  'schoolgirl-uniform',
  'ahegao',
  'glasses',
  'multi-work-series',
  'shotacon',
  'incest',
  'x-ray',
  'milf',
  'yaoi',
  'mosaic-censorship',
  'defloration',
  'bondage',
  'males-only',
  'big-penis',
  'paizuri',
  'femdom',
  'dark-skin',
  'netorare',
  'uncensored',
  'impregnation',
  'double-penetration',
  'sex-toys',
  'rough-translation',
  'hairy',
  'big-ass',
  'cheating',
  'ffm-threesome',
  'mind-break',
  'futanari',
  'sweating',
  'twintails',
  'collar',
  'muscle',
  'dilf',
  'ponytail',
  'kissing',
  'yuri',
  'swimsuit',
  'sister',
  'full-censorship',
  'bbm',
  'masturbation',
  'mind-control',
  'kemonomimi',
  'exhibitionism',
  'anal-intercourse',
  'schoolboy-uniform',
  'bikini',
  'huge-breasts',
  'mother',
  'tomgirl',
  'crossdressing',
  'story-arc',
  'teacher',
  'pantyhose',
  'unusual-pupils',
  'mmf-threesome',
  'handjob',
  'lactation',
  'fingering',
  'tentacles',
  'females-only',
  'cunnilingus',
  'condom',
  'urination',
  'harem',
  'pregnant',
  'drugs',
  'virginity',
  'prostitution',
  'beauty-mark',
  'lingerie',
  'small-breasts',
  'tankoubon',
  'gloves',
  'big-areolae',
  'filming',
  'blackmail',
  'horns',
  'maid',
  'stomach-deformation',
  'bbw',
  'rimjob',
  'demon-girl',
  'squirting',
  'footjob',
  'bukkake',
  'deepthroat',
};


/// HentaiFox /tags/popular/ pages in the live shape (2026-11-11):
/// tag anchors carry `<h3 class="list_tag">name</h3>` + a count
/// badge; one name carries an " | alias" part. Page 1 is the top
/// tags by gallery count; page 2 continues the ranking.
const _hfPopularPage1 = """
<div class="tags">
<a class="tag_btn" href="/tag/big-breasts/"><h3 class="list_tag">big breasts</h3> <span class="badge">62979</span></a>
<a class="tag_btn" href="/tag/anal/"><h3 class="list_tag">anal</h3> <span class="badge">34016</span></a>
<a class="tag_btn" href="/tag/kemonomimi/"><h3 class="list_tag">kemonomimi <span class='split_tag'> |  animal ears</span></h3> <span class="badge">6811</span></a>
</div>
""";

const _hfPopularPage2 = """
<div class="tags">
<a class="tag_btn" href="/tag/ahegao/"><h3 class="list_tag">ahegao</h3> <span class="badge">20384</span></a>
<a class="tag_btn" href="/tag/group/"><h3 class="list_tag">group</h3> <span class="badge">31659</span></a>
</div>
""";

/// MockClient serving the HentaiFox popular-tag fixtures above (page
/// 1 and page 2) and 404 for anything else. Slugs in the fixtures
/// are all inside [_expectedAdultSlugs], so a merged catalog list
/// stays at 98 unique slugs.
http.Client hfPopularMockClient() => MockClient((request) async {
      final path = request.url.path;
      if (path.contains('/tags/popular/pag/1/')) {
        return http.Response(_hfPopularPage1, 200);
      }
      if (path.contains('/tags/popular/pag/2/')) {
        return http.Response(_hfPopularPage2, 200);
      }
      return http.Response('not found', 404);
    });

void main() {
  group('Issue 7 — lazy-src covers resolve to real image URLs', () {
    test('imgUrlFromTag: lazy-src-only tag returns the real URL', () {
      expect(
        imgUrlFromTag(
            '<img lazy-src="https://mangakatana.com/imgs/cover/04e/08/98a13.webp" alt="[Cover]"/>'),
        'https://mangakatana.com/imgs/cover/04e/08/98a13.webp',
      );
    });

    test('imgUrlFromTag: placeholder src + real lazy-src returns the '
        'real URL, never the placeholder', () {
      expect(
        imgUrlFromTag(
            '<img src="data:image/svg+xml,%3Csvg%3E" lazy-src="https://mangakatana.com/imgs/cover/09c/22/0519f.webp" alt="[Cover]"/>'),
        'https://mangakatana.com/imgs/cover/09c/22/0519f.webp',
      );
    });

    test('imgUrlFromTag: data: placeholder alone never becomes a cover',
        () {
      expect(
        imgUrlFromTag(
            '<img src="data:image/svg+xml,%3Csvg%3E" alt="[Cover]"/>'),
        isNull,
      );
    });

    test('imgUrlFromTag: plain src covers still work', () {
      expect(
        imgUrlFromTag(
            '<img src="https://mangakatana.com/imgs/cover/04e/08/98a13.jpg" alt="[Cover]">'),
        'https://mangakatana.com/imgs/cover/04e/08/98a13.jpg',
      );
    });

    test('pageImages harvests lazy-src between data-src and src', () {
      final urls = pageImages(
        '<img data-src="https://a.example/1.jpg">'
        '<img lazy-src="https://a.example/2.webp">'
        '<img src="https://a.example/3.jpg">',
      );
      expect(urls, [
        'https://a.example/1.jpg',
        'https://a.example/2.webp',
        'https://a.example/3.jpg',
      ]);
    });

    test('parseListItems: Katana lazy-src listing — every item has a '
        'real cover, "The Young Master and The Maid" included', () {
      final items = parseListItems(
        _katanaLazyListing,
        'https://mangakatana.com',
        RegExp(r'^/manga/[^/]+$'),
      );
      expect(items.length, 2);
      for (final it in items) {
        expect(it.coverUrl, isNotEmpty, reason: it.title);
        expect(it.coverUrl, isNot(startsWith('data:')), reason: it.title);
        expect(it.coverUrl, startsWith('https://mangakatana.com/imgs/cover/'),
            reason: it.title);
      }
      final maid = items.firstWhere(
          (i) => i.title == 'The Young Master and The Maid');
      expect(maid.coverUrl,
          'https://mangakatana.com/imgs/cover/04e/08/98a13.webp');
      final bullies = items.firstWhere(
          (i) => i.title.startsWith('When Trying to Get Back'));
      expect(bullies.coverUrl,
          'https://mangakatana.com/imgs/cover/09c/22/0519f.webp');
    });

    test('Katana detail: lazy-src cover div resolves to the real URL',
        () async {
      testSourceHttpClient = MockClient((request) async {
        return http.Response(_katanaLazyDetail, 200);
      });
      try {
        final detail = await KatanaSource().detail(
            'https://mangakatana.com/manga/the-young-master-and-the-maid.1518');
        expect(detail.manga.title, 'The Young Master and The Maid');
        expect(detail.manga.coverUrl,
            'https://mangakatana.com/imgs/cover/04e/08/98a13.webp');
        expect(detail.manga.coverUrl, isNot(startsWith('data:')));
      } finally {
        testSourceHttpClient = null;
      }
    });

    test('live: every "The Young Mas*" candidate cover loads 200 with '
        'the app\'s exact headers', () async {
      // Verified via curl 2026-11-10; these are the covers the
      // Continue Reading snapshot could hold for the failing card
      // (Katana / Manganato / ManhuaHot / MangaTown candidates).
      // MangaTown's fmcdn URL is used WITHOUT its signed query: the
      // token is time-limited (ttl ~24h) and the host serves the
      // same file without it (verified live), so a stored snapshot
      // must never depend on a token.
      const covers = [
        'https://mangakatana.com/imgs/cover/04e/08/98a13.jpg',
        'https://img-r1.2xstorage.com/thumb/the-young-master-relies-on-his-beauty-to-dominate-the-entire-system.webp',
        'https://manhuahot.com/wp-content/uploads/2023/12/The-Young-Master-Relies-on-His-Beauty-to-Dominate-the-Entire-System-193x278.jpg',
        'http://fmcdn.mangahere.com/store/manga/36871/ocover.jpg',
      ];
      final client = http.Client();
      try {
        for (final url in covers) {
          final res = await client
              .get(Uri.parse(url), headers: imageHeaders(url))
              .timeout(const Duration(seconds: 30));
          expect(res.statusCode, 200, reason: url);
          expect(res.bodyBytes, isNotEmpty, reason: url);
          expect(res.headers['content-type'] ?? '', startsWith('image/'),
              reason: url);
        }
      } finally {
        client.close();
      }
    }, timeout: const Timeout(Duration(minutes: 2)));
  });

  group('Issue 8 — adult Browse chips are genres, never author names',
      () {
    test('verified list: 98 real genres, none of the reported chips',
        () {
      final list = adultGalleryGenreList('nhentai-to');
      expect(list.length, 98);
      expect(list.map((g) => g.slug).toSet(), _expectedAdultSlugs);
      for (final g in list) {
        expect(g.partition, 'adult');
        expect(g.isAdult, isTrue);
        expect(g.id, 'nhentai-to--${g.slug}');
      }
      final names = list.map((g) => g.name).toSet();
      expect(names.contains('0 Shift'), isFalse);
      expect(names.contains('0.72mm Gatling-Hou'), isFalse);
      expect(names.contains('04matsuko'), isFalse);
      // No handle-shaped entries at all: no name starts with a digit
      // or looks like a username with a digit prefix.
      for (final name in names) {
        expect(RegExp(r'^[0-9]').hasMatch(name), isFalse, reason: name);
      }
    });

    test('nhentai genreList() returns the verified list with no '
        'network call', () async {
      // In the flutter test env a network attempt fails (HttpClient
      // stubbed to 400), so completing at all proves nhentai
      // genreList no longer scrapes /tags/.
      final nh = await NhentaiSource().genreList();
      expect(nh.map((g) => g.slug).toSet(), _expectedAdultSlugs);
      expect(nh.first.id, startsWith('nhentai-to--'));
      // Slugs that 404 on nhentai.to are left out of the verified
      // list (live 2026-11-11).
      expect(nh.map((g) => g.slug), isNot(contains('lolicon')));
      expect(nh.map((g) => g.slug), isNot(contains('schoolgirl')));
      expect(nh.map((g) => g.slug), isNot(contains('threesome')));
    });

    test('hentaifox genreList() scrapes the popularity-ranked index '
        'live (top tags first, alias stripped)', () async {
      testSourceHttpClient = hfPopularMockClient();
      try {
        final fox = await HentaifoxSource().genreList();
        // Page 1 (3 tags) then page 2 (2 tags), in ranking order.
        expect(
          fox.map((g) => g.slug).toList(),
          ['big-breasts', 'anal', 'kemonomimi', 'ahegao', 'group'],
        );
        expect(
          fox.map((g) => g.name).toList(),
          ['Big Breasts', 'Anal', 'Kemonomimi', 'Ahegao', 'Group'],
        );
        expect(fox.first.id, startsWith('hentaifox--'));
        for (final g in fox) {
          expect(g.partition, 'adult');
          expect(g.isAdult, isTrue);
        }
      } finally {
        testSourceHttpClient = null;
      }
    });

    test('catalog.genres(adult: true) merges to one genre per slug, '
        'alphabetical, starting with real genres', () async {
      // HentaiFox's fixture slugs are all inside the nhentai verified
      // list, so the merge stays at 98 unique slugs.
      testSourceHttpClient = hfPopularMockClient();
      try {
        final catalog = CatalogService(
          safeSources: const [],
          adultSources: [NhentaiSource(), HentaifoxSource()],
        );
        final genres = await catalog.genres(adult: true);
        expect(genres.length, 98, reason: 'one entry per verified slug');
        expect(
          genres.map((g) => g.name).take(3).toList(),
          ['Ahegao', 'Anal', 'Anal Intercourse'],
          reason: 'alphabetical — the numeric junk that used to sort '
              'first ("0 Shift", ...) is gone',
        );
        expect(
          genres.map((g) => g.name),
          containsAll(['Big Breasts', 'Schoolgirl Uniform', 'Nakadashi']),
        );
        expect(genres.map((g) => g.name), isNot(contains('0 Shift')));
        expect(genres.map((g) => g.name), isNot(contains('04matsuko')));
      } finally {
        testSourceHttpClient = null;
      }
    });
  });
}
