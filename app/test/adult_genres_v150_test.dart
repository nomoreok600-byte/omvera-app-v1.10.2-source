// Adult genre lists (v1.5.0, Item 4a).
//
// What was wrong (user report): the adult genre list in Browse was
// much shorter than the safe list, genres were missing and mixed up.
// Root cause: v1.4.9 replaced the adult genre list with 24 hand-picked
// tags after the /tags/ index proved to be an alphabetical tag cloud.
// The fix: each adult source now returns its FULL real genre list —
// HentaiFox scrapes its popularity-ranked /tags/popular/ index live,
// nhentai returns the live-verified snapshot of the same shared
// taxonomy (it publishes no ranked genre source), HentaiDB keeps its
// /tags scrape with the verified list as fallback, Buddy keeps its
// real /genre/ list (23 genres).
//
// LIVE EVIDENCE (2026-11-11, curl with each site's own Referer +
// desktop UA — see the v1.5.0 handoff for the full probe log):
// - HentaiFox /tags/popular/pag/1/ + /pag/2/: 50 content tags per
//   page ordered by gallery count (p1 ~13k–63k, p2 ~3.4k–7.9k); no
//   artists/parodies/characters/groups/languages (own indexes).
// - nhentai.to/tag/<slug>/: 98 of those 100 slugs return 200 + a
//   full results page; `lolicon` and `schoolgirl` 404.
// - HentaiDB /tags 403s (intermittent bot wall); Buddy home carries
//   23 /genre/ links and its detail genre blocks stay inside them.
//
// No live network is used here: sources are exercised through a
// MockClient injected via the @visibleForTesting hook.
//
// Run with: flutter test test/adult_genres_v150_test.dart
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/sources/buddy.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/sources/hentaidb.dart';
import 'package:xcomix/sources/hentaifox.dart';
import 'package:xcomix/sources/nhentai.dart';

/// HentaiFox /tags/popular/ page in the live shape (2026-11-11): tag
/// anchors carry `<h3 class="list_tag">name</h3>` + a count badge; one
/// name carries an " | alias" part. A nav link, an artist link and
/// the absolute header link to /tag/comic/ ("Hentai Comics") are
/// present as decoys — none is a /tag/ list link and none may become
/// a genre.
const _hfPopularPage1 = '''
<html><body><div class="tags">
<a class="tag_btn" href="/tag/big-breasts/"><h3 class="list_tag">big breasts</h3> <span class="badge">62979</span></a>
<a class="tag_btn" href="/tag/sole-female/"><h3 class="list_tag">sole female</h3> <span class="badge">57449</span></a>
<a class="tag_btn" href="/tag/kemonomimi/"><h3 class="list_tag">kemonomimi <span class='split_tag'> |  animal ears</span></h3> <span class="badge">6811</span></a>
<a href="/artists/">Artists</a>
<a href="/tags/">Tags</a>
<a href="https://hentaifox.com/tag/comic/">Hentai Comics</a>
</div></body></html>
''';

const _hfPopularPage2 = '''
<html><body><div class="tags">
<a class="tag_btn" href="/tag/ahegao/"><h3 class="list_tag">ahegao</h3> <span class="badge">20384</span></a>
<a class="tag_btn" href="/tag/group/"><h3 class="list_tag">group</h3> <span class="badge">31659</span></a>
<a class="tag_btn" href="/tag/big-breasts/"><h3 class="list_tag">big breasts</h3> <span class="badge">62979</span></a>
</div></body></html>
''';

/// ManhwaBuddy homepage fragment in the live shape (2026-11-11): the
/// nav genre cloud is the site's real /genre/ list (23 slugs).
const _buddyHome = '''
<html><body><nav>
<a href="https://manhwabuddy.com/genre/action/">Action</a>
<a href="https://manhwabuddy.com/genre/adventure/">Adventure</a>
<a href="https://manhwabuddy.com/genre/comedy/">Comedy</a>
<a href="https://manhwabuddy.com/genre/crime/">Crime</a>
<a href="https://manhwabuddy.com/genre/drama/">Drama</a>
<a href="https://manhwabuddy.com/genre/ecchi/">Ecchi</a>
<a href="https://manhwabuddy.com/genre/fantasy/">Fantasy</a>
<a href="https://manhwabuddy.com/genre/harem/">Harem</a>
<a href="https://manhwabuddy.com/genre/historical/">Historical</a>
<a href="https://manhwabuddy.com/genre/horror/">Horror</a>
<a href="https://manhwabuddy.com/genre/isekai/">Isekai</a>
<a href="https://manhwabuddy.com/genre/martial-arts/">Martial Arts</a>
<a href="https://manhwabuddy.com/genre/mature/">Mature</a>
<a href="https://manhwabuddy.com/genre/mecha/">Mecha</a>
<a href="https://manhwabuddy.com/genre/medical/">Medical</a>
<a href="https://manhwabuddy.com/genre/mystery/">Mystery</a>
<a href="https://manhwabuddy.com/genre/psychological/">Psychological</a>
<a href="https://manhwabuddy.com/genre/romance/">Romance</a>
<a href="https://manhwabuddy.com/genre/school-life/">School Life</a>
<a href="https://manhwabuddy.com/genre/sci-fi/">Sci-Fi</a>
<a href="https://manhwabuddy.com/genre/smut/">Smut</a>
<a href="https://manhwabuddy.com/genre/sports/">Sports</a>
<a href="https://manhwabuddy.com/genre/thriller/">Thriller</a>
<a href="https://manhwabuddy.com/">Home</a>
</nav></body></html>
''';

/// HentaiDB /tags page in the shape the current parser assumes
/// (unverifiable live — /tags 403s from this VM): tag anchors under
/// /tags/<slug>/.
const _hdbTagsPage = '''
<html><body><div class="tags">
<a href="/tags/big-breasts/">Big Breasts</a>
<a href="/tags/anal/">Anal</a>
<a href="/tags/">Tags</a>
</div></body></html>
''';

/// Routes MockClient requests to the fixtures above by host + path.
/// HentaiDB /tags always 403s (the live bot-wall behaviour).
MockClient adultGenreMockClient() => MockClient((request) async {
      final u = request.url;
      if (u.host.contains('hentaifox')) {
        if (u.path.contains('/tags/popular/pag/1/')) {
          return http.Response(_hfPopularPage1, 200);
        }
        if (u.path.contains('/tags/popular/pag/2/')) {
          return http.Response(_hfPopularPage2, 200);
        }
        return http.Response('not found', 404);
      }
      if (u.host.contains('hentaidb')) {
        return http.Response('Forbidden', 403);
      }
      if (u.host.contains('manhwabuddy')) {
        return http.Response(_buddyHome, 200);
      }
      return http.Response('not found', 404);
    });

void main() {
  tearDown(() {
    testSourceHttpClient = null;
  });

  group('parseGalleryPopularTags (HentaiFox /tags/popular/ shape)', () {
    test('reads slug + name in ranking order, strips count + alias',
        () {
      final tags = parseGalleryPopularTags(_hfPopularPage1);
      expect(
        tags.map((t) => t.slug).toList(),
        ['big-breasts', 'sole-female', 'kemonomimi'],
      );
      expect(
        tags.map((t) => t.name).toList(),
        ['Big Breasts', 'Sole Female', 'Kemonomimi'],
      );
      // The absolute header nav link to /tag/comic/ is not a ranked
      // list tag (live: it inflated the count to 101).
      expect(tags.map((t) => t.slug), isNot(contains('comic')));
    });

    test('nav/artist links never become genres; duplicates collapse',
        () {
      final tags = parseGalleryPopularTags(_hfPopularPage2);
      expect(
        tags.map((t) => t.slug).toList(),
        ['ahegao', 'group', 'big-breasts'],
      );
      // Merging both pages dedupes by slug, page order preserved.
      final merged = [
        ...parseGalleryPopularTags(_hfPopularPage1),
        ...parseGalleryPopularTags(_hfPopularPage2),
      ];
      final seen = <String>{};
      final deduped =
          merged.where((t) => seen.add(t.slug)).toList();
      expect(deduped.length, 5);
    });
  });

  group('HentaiFox genreList() — live popular scrape', () {
    test('returns top tags across both index pages, in count order',
        () async {
      testSourceHttpClient = adultGenreMockClient();
      final list = await HentaifoxSource().genreList();
      expect(
        list.map((g) => g.slug).toList(),
        ['big-breasts', 'sole-female', 'kemonomimi', 'ahegao', 'group'],
      );
      expect(
        list.map((g) => g.name).toList(),
        ['Big Breasts', 'Sole Female', 'Kemonomimi', 'Ahegao', 'Group'],
      );
      for (final g in list) {
        expect(g.partition, 'adult');
        expect(g.isAdult, isTrue);
        expect(g.id, 'hentaifox--${g.slug}');
      }
    });

    test('a failing second index page still returns page 1 (partial '
        'real list beats no list)', () async {
      testSourceHttpClient = MockClient((request) async {
        if (request.url.path.contains('/tags/popular/pag/1/')) {
          return http.Response(_hfPopularPage1, 200);
        }
        return http.Response('boom', 500);
      });
      final list = await HentaifoxSource().genreList();
      expect(
        list.map((g) => g.slug).toList(),
        ['big-breasts', 'sole-female', 'kemonomimi'],
      );
    });

    test('a failing first index page throws (caller fail-skips)',
        () async {
      testSourceHttpClient = MockClient((request) async {
        return http.Response('boom', 500);
      });
      await expectLater(
        HentaifoxSource().genreList(),
        throwsA(isA<Exception>()),
      );
    });
  });

  group('nhentai genreList() — live-verified snapshot', () {
    test('98 real genres, no network, no tag-cloud junk', () async {
      // No MockClient: completing at all proves no network call (the
      // test env stubs HttpClient to 400).
      final list = await NhentaiSource().genreList();
      expect(list.length, 98, reason: 'verified top-100 minus 2 404s');
      final slugs = list.map((g) => g.slug).toSet();
      expect(slugs.length, 98, reason: 'no duplicate slugs');
      for (final g in list) {
        expect(
          RegExp(r'^[a-z0-9-]+$').hasMatch(g.slug),
          isTrue,
          reason: g.slug,
        );
        expect(RegExp(r'^[0-9]').hasMatch(g.name), isFalse, reason: g.name);
        expect(g.partition, 'adult');
        expect(g.isAdult, isTrue);
        expect(g.id, 'nhentai-to--${g.slug}');
      }
      // Spot checks from the live verification (2026-11-11).
      expect(slugs, containsAll([
        'big-breasts',
        'sole-female',
        'nakadashi',
        'schoolgirl-uniform',
        'anal',
        'blowjob',
        'group',
        'ahegao',
        'kemonomimi',
      ]));
      // Slugs that 404 on nhentai.to are left out.
      expect(slugs, isNot(contains('lolicon')));
      expect(slugs, isNot(contains('schoolgirl')));
      expect(slugs, isNot(contains('threesome')));
      expect(slugs, isNot(contains('virgin')));
      expect(slugs, isNot(contains('creampie')));
      // No tag-cloud junk: no artist handles / one-off tags.
      expect(list.map((g) => g.name), isNot(contains('0 Shift')));
      expect(list.map((g) => g.name), isNot(contains('04matsuko')));
      // Popularity order: the top tag by gallery count is first.
      expect(list.first.slug, 'big-breasts');
    });
  });

  group('HentaiDB genreList() — /tags scrape + verified fallback', () {
    test('bot-walled /tags (403) falls back to the verified list',
        () async {
      testSourceHttpClient = adultGenreMockClient();
      final list = await HentaidbSource().genreList();
      expect(list.length, 98);
      expect(list.first.id, startsWith('hentaidb--'));
      expect(list.map((g) => g.slug), contains('big-breasts'));
      expect(list.map((g) => g.slug), isNot(contains('lolicon')));
      for (final g in list) {
        expect(g.partition, 'adult');
        expect(g.isAdult, isTrue);
      }
    });

    test('a reachable /tags page returns its own scraped tags',
        () async {
      testSourceHttpClient = MockClient((request) async {
        return http.Response(_hdbTagsPage, 200);
      });
      final list = await HentaidbSource().genreList();
      expect(
        list.map((g) => g.slug).toList(),
        ['big-breasts', 'anal'],
      );
    });
  });

  group('Buddy genreList() — real /genre/ list, unchanged', () {
    test('returns the site\'s 23 real genres', () async {
      testSourceHttpClient = adultGenreMockClient();
      final list = await BuddySource().genreList();
      expect(list.length, 23);
      expect(
        list.map((g) => g.slug).toSet(),
        containsAll(['action', 'drama', 'smut', 'sci-fi', 'martial-arts']),
      );
      for (final g in list) {
        expect(g.partition, 'adult');
        expect(g.isAdult, isTrue);
        expect(g.id, 'buddy--${g.slug}');
      }
    });
  });

  group('merged adult genre list (catalog.genres)', () {
    test('well above the old 24 — one entry per slug across sources',
        () async {
      testSourceHttpClient = adultGenreMockClient();
      final catalog = CatalogService(
        safeSources: const [],
        adultSources: [
          NhentaiSource(),
          HentaifoxSource(),
          HentaidbSource(),
          BuddySource(),
        ],
      );
      final genres = await catalog.genres(adult: true);
      // 98 verified (nhentai) + 23 Buddy, one overlap ('harem');
      // HentaiFox fixture slugs and the HentaiDB fallback are inside
      // the 98. Live (full fox top-100) the total is 122.
      expect(genres.length, 120);
      expect(genres.length, greaterThan(100));
      final names = genres.map((g) => g.name).toSet();
      expect(names, containsAll(['Big Breasts', 'Smut', 'Ahegao']));
      expect(names, isNot(contains('0 Shift')));
      expect(names, isNot(contains('04matsuko')));
      for (final name in names) {
        expect(RegExp(r'^[0-9]').hasMatch(name), isFalse, reason: name);
      }
    });
  });
}
