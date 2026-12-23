// Latest/popular feed fixes (v1.6.0-test, Part 2).
//
// The Home "Latest" section showed popular series, not latest ones —
// pre-existing, NOT a v1.6.0 regression. Root causes, all in the
// source fetchers:
// - MangaTown latest() used the homepage (p1) and /hot/N.htm (p2+):
//   the HOT/popular listing. Fixed to /latest/ + /latest/N.htm.
// - ManhuaHot latest() used the homepage (curated mix); popular()
//   was literally `=> latest()`. Fixed to the MADARA archive ordered
//   by Latest (latest) and by Most Views (popular).
// - Buddy latest() parsed the whole homepage top-down, so it
//   returned the "Popular Manhwa" 20 first; popular() was literally
//   `=> latest()`. Fixed by section-scoped parsing: latest() reads
//   only the "Latest Update" section, popular() only "Popular
//   Manhwa". Buddy has no distinct latest-feed URL (/manga/ 404s).
// - HentaiFox latest() = homepage is KEPT: the homepage is the
//   site's newest-first gallery listing and /popular/ is already the
//   distinct popular feed (no code change; locked by tests below).
//
// No live network is used here: every URL is scripted through a
// MockClient injected via `testSourceHttpClient`, keyed on the exact
// request URL, so the tests prove WHICH feed each call hits.
// Fixtures are the live shapes, verified 2026-12-01 via page-text
// fetches (MangaTown /latest/ "Blue Lock 371 — 40 minute ago…";
// ManhuaHot archive "Order by: Latest / Most Views"; Buddy homepage
// "Popular Manhwa" then "Latest Update" sections).
//
// Run with: flutter test test/v160t_latest_feeds_test.dart
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:xcomix/sources/buddy.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/sources/hentaifox.dart';
import 'package:xcomix/sources/mangatown.dart';
import 'package:xcomix/sources/manhuahot.dart';

http.Response _ok(String body) => http.Response(body, 200);
http.Response _fail(int code) => http.Response('error', code);

/// MangaTown /latest/ page, live shape: title links to /manga/<slug>/
/// with chapter links and relative dates, newest first.
const _mangatownLatestHtml = '''
<html><body>
<a href="https://www.mangatown.com/manga/blue_lock/"><img src="https://fmcdn.mangahere.com/store/manga/blue_lock/cover.jpg"></a>
<a href="https://www.mangatown.com/manga/blue_lock/">Blue Lock</a>
<a href="https://www.mangatown.com/manga/blue_lock/c371/">Ch. 371</a> 40 minute ago
<a href="https://www.mangatown.com/manga/one_piece/"><img src="https://fmcdn.mangahere.com/store/manga/one_piece/cover.jpg"></a>
<a href="https://www.mangatown.com/manga/one_piece/">One Piece</a>
<a href="https://www.mangatown.com/manga/one_piece/c1145/">Ch. 1145</a> 2 hours ago
</body></html>
''';

/// MangaTown /latest/2.htm, live shape: continues the time order.
const _mangatownLatestPage2Html = '''
<html><body>
<a href="https://www.mangatown.com/manga/jujutsu_kaisen/"><img src="https://fmcdn.mangahere.com/store/manga/jujutsu_kaisen/cover.jpg"></a>
<a href="https://www.mangatown.com/manga/jujutsu_kaisen/">Jujutsu Kaisen</a>
<a href="https://www.mangatown.com/manga/jujutsu_kaisen/c271/">Ch. 271</a> Today 10:45 am
</body></html>
''';

/// MangaTown /hot/1.htm, live shape: a DIFFERENT set (hot titles).
const _mangatownHotHtml = '''
<html><body>
<a href="https://www.mangatown.com/manga/solo_leveling/"><img src="https://fmcdn.mangahere.com/store/manga/solo_leveling/cover.jpg"></a>
<a href="https://www.mangatown.com/manga/solo_leveling/">Solo Leveling</a>
<a href="https://www.mangatown.com/manga/solo_leveling/c179/">Ch. 179</a>
</body></html>
''';

/// ManhuaHot archive ordered by Latest, live shape (MADARA archive:
/// title links to /manga/<slug>/ with chapter + date).
const _manhuahotLatestHtml = '''
<html><body>
<div class="page-title">Manga Archive</div><div>All Mangas</div><div>384 results</div>
<a href="https://manhuahot.com/manga/see-you-my-king-15/"><img src="https://manhuahot.com/wp-content/uploads/see-you-my-king.jpg"></a>
<a href="https://manhuahot.com/manga/see-you-my-king-15/">See You My King</a>
<a href="https://manhuahot.com/manga/see-you-my-king-15/chap-196/">Chap 196</a> December 1, 2026
<a href="https://manhuahot.com/manga/solo-max-level-newbie-14/"><img src="https://manhuahot.com/wp-content/uploads/solo-max-level-newbie.jpg"></a>
<a href="https://manhuahot.com/manga/solo-max-level-newbie-14/">Solo Max-Level Newbie</a>
<a href="https://manhuahot.com/manga/solo-max-level-newbie-14/chap-200/">Chap 200</a> December 1, 2026
</body></html>
''';

/// ManhuaHot archive ordered by Most Views, live shape: a DIFFERENT
/// order from Latest (older, high-view titles lead).
const _manhuahotViewsHtml = '''
<html><body>
<div class="page-title">Manga Archive</div><div>All Mangas</div><div>384 results</div>
<a href="https://manhuahot.com/manga/deliverance-of-the-counterattack-20/"><img src="https://manhuahot.com/wp-content/uploads/deliverance.jpg"></a>
<a href="https://manhuahot.com/manga/deliverance-of-the-counterattack-20/">Deliverance of the Counterattack</a>
<a href="https://manhuahot.com/manga/deliverance-of-the-counterattack-20/chap-87/">Chap 87</a> October 12, 2025
<a href="https://manhuahot.com/manga/i-have-to-be-a-great-villain-10/"><img src="https://manhuahot.com/wp-content/uploads/villain.jpg"></a>
<a href="https://manhuahot.com/manga/i-have-to-be-a-great-villain-10/">I Have To Be A Great Villain</a>
<a href="https://manhuahot.com/manga/i-have-to-be-a-great-villain-10/chap-120/">Chap 120</a> November 2, 2025
</body></html>
''';

/// Buddy homepage, live shape: "Popular Manhwa" FIRST, then
/// "Latest Update". Popular titles must never appear in latest(),
/// latest titles must never appear in popular().
const _buddyHomeHtml = '''
<html><body>
<h2>Popular Manhwa</h2>
<a href="https://manhwabuddy.com/manhwa/inside-my-sister-in-law/"><img src="https://manhwabuddy.com/uploads/inside-my-sister-in-law-cover.jpg"></a>
<a href="https://manhwabuddy.com/manhwa/inside-my-sister-in-law/">Inside My Sister-in-Law</a>
<a href="https://manhwabuddy.com/manhwa/secret-class/"><img src="https://manhwabuddy.com/uploads/secret-class-cover.jpg"></a>
<a href="https://manhwabuddy.com/manhwa/secret-class/">Secret Class</a>
<h2>Latest Update</h2>
<a href="https://manhwabuddy.com/manhwa/the-lords-coins-arent-decreasing/"><img src="https://manhwabuddy.com/uploads/the-lords-coins-cover.jpg"></a>
<a href="https://manhwabuddy.com/manhwa/the-lords-coins-arent-decreasing/">The Lord's Coins Aren't Decreasing?!</a>
<a href="https://manhwabuddy.com/manhwa/the-lords-coins-arent-decreasing/chapter-230/">Ch. 230</a>
<a href="https://manhwabuddy.com/manhwa/skeleton-soldier/"><img src="https://manhwabuddy.com/uploads/skeleton-soldier-cover.jpg"></a>
<a href="https://manhwabuddy.com/manhwa/skeleton-soldier/">Skeleton Soldier</a>
<a href="https://manhwabuddy.com/manhwa/skeleton-soldier/chapter-398/">Ch. 398</a>
</body></html>
''';

/// Buddy /page/2/, live shape: the same Popular 20 repeat, the
/// Latest Update list continues with NEW titles.
const _buddyPage2Html = '''
<html><body>
<h2>Popular Manhwa</h2>
<a href="https://manhwabuddy.com/manhwa/inside-my-sister-in-law/"><img src="https://manhwabuddy.com/uploads/inside-my-sister-in-law-cover.jpg"></a>
<a href="https://manhwabuddy.com/manhwa/inside-my-sister-in-law/">Inside My Sister-in-Law</a>
<h2>Latest Update</h2>
<a href="https://manhwabuddy.com/manhwa/tensei-kenja-no-isekai-life/"><img src="https://manhwabuddy.com/uploads/tensei-kenja-cover.jpg"></a>
<a href="https://manhwabuddy.com/manhwa/tensei-kenja-no-isekai-life/">Tensei Kenja no Isekai Life</a>
<a href="https://manhwabuddy.com/manhwa/tensei-kenja-no-isekai-life/chapter-102/">Ch. 102</a>
<a href="https://manhwabuddy.com/manhwa/kingdom/"><img src="https://manhwabuddy.com/uploads/kingdom-cover.jpg"></a>
<a href="https://manhwabuddy.com/manhwa/kingdom/">Kingdom</a>
<a href="https://manhwabuddy.com/manhwa/kingdom/chapter-896/">Ch. 896</a>
</body></html>
''';

/// Buddy homepage WITHOUT the section heading (redesign fallback):
/// latest() falls back to the whole page, popular() to the first 20.
const _buddyNoHeadingHtml = '''
<html><body>
<a href="https://manhwabuddy.com/manhwa/inside-my-sister-in-law/"><img src="https://manhwabuddy.com/uploads/inside-my-sister-in-law-cover.jpg"></a>
<a href="https://manhwabuddy.com/manhwa/inside-my-sister-in-law/">Inside My Sister-in-Law</a>
<a href="https://manhwabuddy.com/manhwa/skeleton-soldier/"><img src="https://manhwabuddy.com/uploads/skeleton-soldier-cover.jpg"></a>
<a href="https://manhwabuddy.com/manhwa/skeleton-soldier/">Skeleton Soldier</a>
</body></html>
''';

/// HentaiFox homepage, live shape: gallery cards, newest first.
const _hentaifoxHomeHtml = '''
<html><body>
<a href="https://hentaifox.com/gallery/176230/"><img src="https://i3.hentaifox.com/001/176230/cover.jpg"></a>
<a href="https://hentaifox.com/gallery/176230/">Newest Gallery One [English]</a>
<a href="https://hentaifox.com/gallery/176231/"><img src="https://i3.hentaifox.com/001/176231/cover.jpg"></a>
<a href="https://hentaifox.com/gallery/176231/">Newest Gallery Two [English]</a>
</body></html>
''';

/// HentaiFox /popular/, live shape: a DIFFERENT set (most viewed).
const _hentaifoxPopularHtml = '''
<html><body>
<a href="https://hentaifox.com/gallery/170001/"><img src="https://i3.hentaifox.com/001/170001/cover.jpg"></a>
<a href="https://hentaifox.com/gallery/170001/">Most Viewed Gallery [English]</a>
</body></html>
''';

/// Scripted client keyed on the EXACT request URL. [requested]
/// records every URL fetched, so a test failure shows what the code
/// actually asked for.
class _UrlScriptedClient {
  _UrlScriptedClient(this._scripts);

  final Map<String, http.Response> _scripts;
  final List<String> requested = [];

  MockClient get client => MockClient((request) async {
        final url = request.url.toString();
        requested.add(url);
        return _scripts[url] ?? _fail(500);
      });
}

void main() {
  tearDown(() {
    testSourceHttpClient = null;
  });

  group('MangaTown latest/popular feeds', () {
    test('latest() hits /latest/ (page 1) and /latest/2.htm (page 2)',
        () async {
      final scripted = _UrlScriptedClient({
        'https://www.mangatown.com/latest/': _ok(_mangatownLatestHtml),
        'https://www.mangatown.com/latest/2.htm':
            _ok(_mangatownLatestPage2Html),
        'https://www.mangatown.com/hot/1.htm': _ok(_mangatownHotHtml),
      });
      testSourceHttpClient = scripted.client;
      final town = MangatownSource();

      final page1 = await town.latest();
      expect(
        scripted.requested,
        contains('https://www.mangatown.com/latest/'),
      );
      expect(
        scripted.requested,
        isNot(contains('https://www.mangatown.com')),
        reason: 'latest must not fetch the bare homepage',
      );
      expect(page1.map((i) => i.title), ['Blue Lock', 'One Piece']);

      final page2 = await town.latest(page: 2);
      expect(
        scripted.requested,
        contains('https://www.mangatown.com/latest/2.htm'),
      );
      expect(
        scripted.requested,
        isNot(contains('https://www.mangatown.com/hot/2.htm')),
        reason: 'page 2 must not be the old /hot/ listing',
      );
      expect(page2.map((i) => i.title), ['Jujutsu Kaisen']);
    });

    test('popular() hits /hot/1.htm and differs from latest()', () async {
      final scripted = _UrlScriptedClient({
        'https://www.mangatown.com/latest/': _ok(_mangatownLatestHtml),
        'https://www.mangatown.com/hot/1.htm': _ok(_mangatownHotHtml),
      });
      testSourceHttpClient = scripted.client;
      final town = MangatownSource();

      final latest = await town.latest();
      final popular = await town.popular();
      expect(
        scripted.requested,
        contains('https://www.mangatown.com/hot/1.htm'),
      );
      expect(popular.map((i) => i.title), ['Solo Leveling']);
      expect(
        popular.map((i) => i.title),
        isNot(contains(latest.first.title)),
        reason: 'popular must not be the latest list',
      );
    });
  });

  group('ManhuaHot latest/popular feeds', () {
    test('latest() hits the archive ordered by Latest, paged', () async {
      final scripted = _UrlScriptedClient({
        'https://manhuahot.com/manga/?m_orderby=latest':
            _ok(_manhuahotLatestHtml),
        'https://manhuahot.com/manga/page/2/?m_orderby=latest':
            _ok(_manhuahotLatestHtml),
        'https://manhuahot.com/manga/?m_orderby=views':
            _ok(_manhuahotViewsHtml),
      });
      testSourceHttpClient = scripted.client;
      final hot = ManhuahotSource();

      final page1 = await hot.latest();
      expect(
        scripted.requested,
        contains('https://manhuahot.com/manga/?m_orderby=latest'),
      );
      expect(
        scripted.requested,
        isNot(contains('https://manhuahot.com')),
        reason: 'latest must not fetch the bare homepage',
      );
      expect(
        page1.map((i) => i.title),
        ['See You My King', 'Solo Max-Level Newbie'],
      );

      final page2 = await hot.latest(page: 2);
      expect(
        scripted.requested,
        contains('https://manhuahot.com/manga/page/2/?m_orderby=latest'),
      );
      expect(page2, isNotEmpty);
    });

    test('popular() hits the archive ordered by Most Views', () async {
      final scripted = _UrlScriptedClient({
        'https://manhuahot.com/manga/?m_orderby=latest':
            _ok(_manhuahotLatestHtml),
        'https://manhuahot.com/manga/?m_orderby=views':
            _ok(_manhuahotViewsHtml),
      });
      testSourceHttpClient = scripted.client;
      final hot = ManhuahotSource();

      final latest = await hot.latest();
      final popular = await hot.popular();
      expect(
        scripted.requested,
        contains('https://manhuahot.com/manga/?m_orderby=views'),
      );
      expect(
        popular.map((i) => i.title),
        ['Deliverance of the Counterattack', 'I Have To Be A Great Villain'],
      );
      expect(
        popular.map((i) => i.title),
        isNot(contains(latest.first.title)),
        reason: 'popular must not be the latest list',
      );
    });
  });

  group('Buddy section-scoped latest/popular', () {
    test('latest() returns ONLY the Latest Update section', () async {
      final scripted = _UrlScriptedClient({
        'https://manhwabuddy.com': _ok(_buddyHomeHtml),
        'https://manhwabuddy.com/page/2/': _ok(_buddyPage2Html),
      });
      testSourceHttpClient = scripted.client;
      final buddy = BuddySource();

      final latest = await buddy.latest();
      expect(scripted.requested, contains('https://manhwabuddy.com'));
      final titles = latest.map((i) => i.title).toList();
      expect(titles.any((t) => t.contains('Lord')), isTrue);
      expect(titles, contains('Skeleton Soldier'));
      expect(
        titles,
        isNot(contains('Inside My Sister-in-Law')),
        reason: 'Popular Manhwa titles must not leak into latest',
      );
      expect(
        titles,
        isNot(contains('Secret Class')),
        reason: 'Popular Manhwa titles must not leak into latest',
      );
    });

    test('popular() returns ONLY the Popular Manhwa section', () async {
      final scripted = _UrlScriptedClient({
        'https://manhwabuddy.com': _ok(_buddyHomeHtml),
      });
      testSourceHttpClient = scripted.client;
      final buddy = BuddySource();

      final popular = await buddy.popular();
      expect(
        popular.map((i) => i.title),
        ['Inside My Sister-in-Law', 'Secret Class'],
      );
      expect(
        popular.map((i) => i.title),
        isNot(contains('Skeleton Soldier')),
        reason: 'Latest Update titles must not leak into popular',
      );
    });

    test('latest(page: 2) slices the same sections on /page/2/', () async {
      final scripted = _UrlScriptedClient({
        'https://manhwabuddy.com': _ok(_buddyHomeHtml),
        'https://manhwabuddy.com/page/2/': _ok(_buddyPage2Html),
      });
      testSourceHttpClient = scripted.client;
      final buddy = BuddySource();

      final page2 = await buddy.latest(page: 2);
      expect(
        scripted.requested,
        contains('https://manhwabuddy.com/page/2/'),
      );
      final titles = page2.map((i) => i.title).toList();
      expect(titles, contains('Tensei Kenja no Isekai Life'));
      expect(titles, contains('Kingdom'));
      expect(
        titles,
        isNot(contains('Inside My Sister-in-Law')),
        reason: 'the Popular 20 repeat on /page/2/ and must be excluded',
      );
    });

    test('no section heading: latest falls back to the whole page',
        () async {
      final scripted = _UrlScriptedClient({
        'https://manhwabuddy.com': _ok(_buddyNoHeadingHtml),
      });
      testSourceHttpClient = scripted.client;
      final buddy = BuddySource();

      final latest = await buddy.latest();
      expect(
        latest.map((i) => i.title),
        ['Inside My Sister-in-Law', 'Skeleton Soldier'],
      );
      // Popular fallback: first 20 of the whole page (only 2 here).
      final popular = await buddy.popular();
      expect(popular.map((i) => i.title), hasLength(2));
    });
  });

  group('HentaiFox feeds (unchanged)', () {
    test('latest() is the homepage; popular() is /popular/', () async {
      final scripted = _UrlScriptedClient({
        'https://hentaifox.com': _ok(_hentaifoxHomeHtml),
        'https://hentaifox.com/popular/': _ok(_hentaifoxPopularHtml),
      });
      testSourceHttpClient = scripted.client;
      final fox = HentaifoxSource();

      final latest = await fox.latest();
      expect(scripted.requested, contains('https://hentaifox.com'));
      expect(
        latest.map((i) => i.title),
        ['Newest Gallery One', 'Newest Gallery Two'],
      );

      final popular = await fox.popular();
      expect(scripted.requested, contains('https://hentaifox.com/popular/'));
      expect(popular.map((i) => i.title), ['Most Viewed Gallery']);
    });

    test('popular() falls back to latest() when /popular/ fails',
        () async {
      final scripted = _UrlScriptedClient({
        'https://hentaifox.com': _ok(_hentaifoxHomeHtml),
      });
      testSourceHttpClient = scripted.client;
      final fox = HentaifoxSource();

      final popular = await fox.popular();
      expect(popular.map((i) => i.title), contains('Newest Gallery One'));
    });
  });
}
