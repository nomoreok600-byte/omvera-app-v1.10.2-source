// Duplicate / wrong thumbnail regression (v1.4.3).
//
// ROOT CAUSE (user screenshot 2026-11-09, Home grid, Safe mode):
// "Golden Kamui" showed the EXACT pink umbrella-girl cover of
// "Koi wa Amaagari no You ni", and "Cardcaptor Sakura - Clear Card
// Arc" showed Golden Kamui's blue soldier-with-rifle cover. One
// cover appeared twice; every banner title after the first was
// shifted by one.
//
// The three titles are consecutive slides in MangaTown's homepage
// banner, and MangaTown's `latest()` parses that homepage. In the
// banner the TITLE link comes BEFORE the cover image, so
// `parseListItems` -> `_coverNear` (lib/sources/common.dart) took
// the "nearest image BEFORE the anchor" — the PREVIOUS slide's
// banner image — instead of the title's own image after it.
// Reproduced on the live homepage HTML from this VM:
// Koi -> its own img (after, correct), Golden -> Koi's img
// (before@435, WRONG), Cardcaptor -> Golden's img (before@487,
// WRONG). The two adsmg images were fetched and viewed: the pink
// umbrella girl is Koi's banner art, the blue soldier is Golden's.
//
// FIX: an <img> wrapped by an anchor to a title's own detail URL IS
// that title's cover and wins over the positional `_coverNear`
// heuristic (`coverByUrl` pre-pass in `parseListItems`); `_coverNear`
// stays the fallback for listings without a same-URL image anchor.
//
// No live network is used except the last test, which re-checks the
// invariant against the live MangaTown homepage.
import 'package:flutter_test/flutter_test.dart';
import 'package:xcomix/image_scraper.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/sources/mangatown.dart';

// MangaTown homepage banner, trimmed to the three slides from the
// user's screenshot (live HTML 2026-11-09, only whitespace trimmed).
// Structure that triggers the bug: the title link comes BEFORE the
// cover image inside each slide.
const _bannerHtml = '''
<div class="banner" id="banner"><ul>
<li style='background:#fbbfd4'>
<div class="banner-leftcon"><p>This is Love, I Love You!</p>
<p class="title" style='font-size:50px'>Koi wa Amaagari no You ni</p>
<p class="leftconbtn">
<a href="/manga/koi_wa_amaagari_no_you_ni/c082/">Koi wa Amaagari no You ni 82</a>
<a href="/manga/koi_wa_amaagari_no_you_ni/">Koi wa Amaagari no You ni</a>
</p></div>
<div class="banner-img"><a href="/manga/koi_wa_amaagari_no_you_ni/"><img src="http://adsmg.mangatown.com/3/2019/8/22/4f8c1b65df3a47b6.png" /></a></div>
</li>
<li style='background:#246da8'>
<div class="banner-leftcon"><p>Money and Revenge!</p>
<p class="title" style='font-size:48px'>Golden Kamui</p>
<p class="leftconbtn">
<a href="/manga/golden_kamui/c314/">Golden Kamui 314</a>
<a href="/manga/golden_kamui/">Golden Kamui</a>
</p></div>
<div class="banner-img"><a href="/manga/golden_kamui/"><img src="http://adsmg.mangatown.com/3/2019/8/22/50c077f15d164225.png" /></a></div>
</li>
<li style='background:#f1918e'>
<div class="banner-leftcon"><p>Release!</p>
<p class="title" style='font-size:50px'>Cardcaptor Sakura - Clear Card Arc</p>
<p class="leftconbtn">
<a href="/manga/cardcaptor_sakura_clear_card_arc/c081/">Cardcaptor Sakura - Clear Card Arc 81</a>
<a href="/manga/cardcaptor_sakura_clear_card_arc/">Cardcaptor Sakura - Clear Card Arc</a>
</p></div>
<div class="banner-img"><a href="/manga/cardcaptor_sakura_clear_card_arc/"><img src="http://adsmg.mangatown.com/3/2019/8/22/3061b48feb504dbc.png" /></a></div>
</li>
</ul></div>
''';

const _mangatownOrigin = 'https://www.mangatown.com';
final _mangatownDetailPath = RegExp(r'^/manga/[A-Za-z0-9_]+/?$');

void main() {
  group('parseListItems duplicate-cover fix (mangatown banner)', () {
    test('title-first banner slides each get their OWN cover', () {
      final items =
          parseListItems(_bannerHtml, _mangatownOrigin, _mangatownDetailPath);
      expect(items.map((i) => i.title).toList(), [
        'Koi wa Amaagari no You ni',
        'Golden Kamui',
        'Cardcaptor Sakura - Clear Card Arc',
      ]);
      final byTitle = {for (final i in items) i.title: i.coverUrl};
      // The exact covers from the user's screenshot, corrected:
      // pink umbrella girl belongs to Koi, blue soldier to Golden.
      expect(byTitle['Koi wa Amaagari no You ni'],
          'https://adsmg.mangatown.com/3/2019/8/22/4f8c1b65df3a47b6.png');
      expect(byTitle['Golden Kamui'],
          'https://adsmg.mangatown.com/3/2019/8/22/50c077f15d164225.png');
      expect(byTitle['Cardcaptor Sakura - Clear Card Arc'],
          'https://adsmg.mangatown.com/3/2019/8/22/3061b48feb504dbc.png');
      // No cover appears twice: the shift-by-one is gone.
      final covers =
          items.map((i) => i.coverUrl).where((c) => c.isNotEmpty).toList();
      expect(covers.toSet().length, covers.length,
          reason: 'two different titles must never share one cover URL');
    });

    test('cover-first cards (Katana order) still resolve correctly', () {
      const html = '''
<div class="card">
<a href="/manga/one_piece"><img src="https://cdn.example.com/one-piece.jpg" /></a>
<a href="/manga/one_piece">One Piece</a>
</div>
<div class="card">
<a href="/manga/naruto"><img src="https://cdn.example.com/naruto.jpg" /></a>
<a href="/manga/naruto">Naruto</a>
</div>
''';
      final items = parseListItems(
          html, 'https://mangakatana.com', RegExp(r'^/manga/[^/]+$'));
      expect(items.map((i) => i.title).toList(), ['One Piece', 'Naruto']);
      expect(items[0].coverUrl, 'https://cdn.example.com/one-piece.jpg');
      expect(items[1].coverUrl, 'https://cdn.example.com/naruto.jpg');
    });

    test('fallback: no same-URL image anchor still uses nearby image',
        () {
      const html = '''
<div class="card">
<a href="/manga/solo_leveling">Solo Leveling</a>
<img src="https://cdn.example.com/solo-leveling.jpg" />
</div>
''';
      final items = parseListItems(
          html, 'https://mangakatana.com', RegExp(r'^/manga/[^/]+$'));
      expect(items, hasLength(1));
      expect(items[0].title, 'Solo Leveling');
      expect(items[0].coverUrl, 'https://cdn.example.com/solo-leveling.jpg');
    });
  });

  group('image pipeline identity', () {
    test('different cover URLs are different providers (never one image)',
        () {
      const a = ScrapedImageProvider(
          'https://adsmg.mangatown.com/3/2019/8/22/4f8c1b65df3a47b6.png');
      const b = ScrapedImageProvider(
          'https://adsmg.mangatown.com/3/2019/8/22/50c077f15d164225.png');
      expect(a, isNot(b));
      expect(a.hashCode, isNot(b.hashCode));
      expect(a, ScrapedImageProvider(a.url));
    });
  });

  group('live mangatown homepage', () {
    test('no two titles share a cover URL', () async {
      final items = await MangatownSource().latest();
      expect(items, isNotEmpty);
      final withCover =
          items.where((i) => i.coverUrl.isNotEmpty).toList();
      final seen = <String, String>{};
      final dupes = <String>[];
      for (final i in withCover) {
        final prev = seen[i.coverUrl];
        if (prev != null && prev != i.title) {
          dupes.add('${i.title} shares ${i.coverUrl} with $prev');
        }
        seen.putIfAbsent(i.coverUrl, () => i.title);
      }
      for (final d in dupes) {
        // ignore: avoid_print
        print('DUPLICATE COVER: $d');
      }
      expect(dupes, isEmpty,
          reason: 'two different titles must never share one cover URL');
      // The reported trio, when the banner still carries them.
      final byTitle = {for (final i in items) i.title: i.coverUrl};
      const trio = [
        'Koi wa Amaagari no You ni',
        'Golden Kamui',
        'Cardcaptor Sakura - Clear Card Arc',
      ];
      if (trio.every(byTitle.containsKey)) {
        expect(byTitle['Golden Kamui'],
            isNot(byTitle['Koi wa Amaagari no You ni']),
            reason: 'Golden Kamui must not show Koi\'s cover');
        expect(byTitle['Cardcaptor Sakura - Clear Card Arc'],
            isNot(byTitle['Golden Kamui']),
            reason: 'Cardcaptor Sakura must not show Golden Kamui\'s cover');
      }
    }, timeout: const Timeout(Duration(minutes: 2)));
  });
}
