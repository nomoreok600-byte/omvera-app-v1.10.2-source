// Regression: adult covers on HentaiFox showed the fallback tile.
//
// ROOT CAUSE (2026-11-09, user screenshot 22:40 +06, Home 18+ mode):
// "Summer Slurp" failed in BOTH Popular and Latest while other adult
// covers in the same rows loaded. Live probe from this VM:
// - HentaiFox listing <img> tags are lazy: src is a
//   `data:image/svg+xml,...` placeholder and the real URL lives in
//   data-src (`https://i3.hentaifox.com/005/4317515/thumb.jpg`, live
//   200 with the app's Referer). parseListItems read src only, so
//   every HentaiFox coverUrl became the data: placeholder, which the
//   image loader cannot fetch -> fallback tile for the whole source.
// - The other failing tile, nhentai.to "[pepper0] Family (1-43)"
//   (gallery 583981), is a DIFFERENT cause: its whole media directory
//   /galleries/3439358/ is gone from supercdn.site (thumb.webp,
//   cover.webp, thumb.jpg and page 1.webp all genuine nginx 404; the
//   nhentai.net CDN hosts 404 too). No working fallback exists, so the
//   fallback tile is the correct behaviour there — no code change.
// The fix: cover extraction prefers data-src over src and never
// accepts a data: URI as a cover.
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:xcomix/image_scraper.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/sources/hentaifox.dart';

/// Faithful excerpt of the live HentaiFox homepage (2026-11-09):
/// lazy <img> with a data: SVG placeholder in src and the real thumb
/// in data-src, cover anchor + title anchor sharing the gallery URL.
const _hentaifoxLazyListing = '''
<div class="galleries_overview">
<div class="lc_galleries"><div class="thumb">
<div class="inner_thumb">
<a href="/gallery/177124/"><img class="lazy" src="data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='5 0 70 70'%3E%3C/svg%3E" data-src="https://i3.hentaifox.com/005/4317515/thumb.jpg" alt="" /></a>
</div>
<div class="caption">
<h2 class="g_title"><a href="/gallery/177124/">Summer Slurp</a></h2>
</div>
</div><div class="thumb">
<div class="inner_thumb">
<a href="/gallery/177123/"><img class="lazy" src="data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='5 0 70 70'%3E%3C/svg%3E" data-src="https://i3.hentaifox.com/005/4317520/thumb.jpg" alt="" /></a>
</div>
<div class="caption">
<h2 class="g_title"><a href="/gallery/177123/">Second Gallery</a></h2>
</div>
</div></div></div>
''';

/// Lazy <img> whose data-src is missing entirely: only the data:
/// placeholder exists, so there is no cover to extract.
const _placeholderOnlyListing = '''
<div class="inner_thumb">
<a href="/gallery/177124/"><img class="lazy" src="data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='5 0 70 70'%3E%3C/svg%3E" alt="" /></a>
</div>
<div class="caption">
<h2 class="g_title"><a href="/gallery/177124/">Summer Slurp</a></h2>
</div>
''';

/// Plain (non-lazy) cover, e.g. Buddy / nhentai.to listing style.
const _plainSrcListing = '''
<div class="inner_thumb">
<a href="/gallery/177124/"><img src="https://i3.hentaifox.com/005/4317515/thumb.jpg" alt="Summer Slurp" /></a>
</div>
<div class="caption">
<h2 class="g_title"><a href="/gallery/177124/">Summer Slurp</a></h2>
</div>
''';

final _galleryPath = RegExp(r'^/gallery/\d+/?$');

void main() {
  test('hentaifox lazy listing yields the data-src thumb, not the '
      'placeholder', () {
    final items = parseListItems(
      _hentaifoxLazyListing,
      'https://hentaifox.com',
      _galleryPath,
    );
    expect(items.length, 2);
    final slurp =
        items.firstWhere((it) => it.title == 'Summer Slurp');
    expect(
      slurp.coverUrl,
      'https://i3.hentaifox.com/005/4317515/thumb.jpg',
      reason: 'cover must be the data-src thumb, not the data: SVG src',
    );
    final second =
        items.firstWhere((it) => it.title == 'Second Gallery');
    expect(
      second.coverUrl,
      'https://i3.hentaifox.com/005/4317520/thumb.jpg',
    );
    for (final it in items) {
      expect(it.coverUrl, isNot(startsWith('data:')),
          reason: 'no cover may ever be a data: URI');
    }
  });

  test('lazy img without data-src yields an empty cover, never a '
      'data: URI', () {
    final items = parseListItems(
      _placeholderOnlyListing,
      'https://hentaifox.com',
      _galleryPath,
    );
    expect(items.length, 1);
    expect(items.first.title, 'Summer Slurp');
    expect(items.first.coverUrl, isNot(startsWith('data:')));
    expect(items.first.coverUrl, isEmpty,
        reason: 'no real URL exists, so the item has no cover '
            '(fallback tile) instead of a broken data: cover');
  });

  test('plain src covers still work (no data-src present)', () {
    final items = parseListItems(
      _plainSrcListing,
      'https://hentaifox.com',
      _galleryPath,
    );
    expect(items.length, 1);
    expect(items.first.coverUrl,
        'https://i3.hentaifox.com/005/4317515/thumb.jpg');
  });

  test('hentaifox cover host gets the hentaifox Referer', () {
    expect(
      refererForUrl('https://i3.hentaifox.com/005/4317515/thumb.jpg'),
      'https://hentaifox.com/',
    );
    expect(
      imageHeaders('https://i3.hentaifox.com/005/4317515/thumb.jpg')
          ['Referer'],
      'https://hentaifox.com/',
    );
  });

  test('live: hentaifox latest() returns real i3 cover URLs '
      '(never data:)', () async {
    // v1.4.8: the original assertion pinned the title 'Summer Slurp'
    // in latest() — live ranking drifted and it dropped off page 1
    // (verified 2026-11-10: homepage 200, real i3 thumbs present, 0
    // mentions of Summer Slurp). The regression under test is the
    // COVER, not the ranking: every listing cover must be the real
    // thumb, never a data: URI.
    final items = await HentaifoxSource().latest();
    expect(items, isNotEmpty);
    for (final it in items) {
      // CDN host moved i3.hentaifox.com -> i3.hentaifoxcd.com
      // (live drift, 2026-12-12); accept either real thumb host.
      expect(
          it.coverUrl.startsWith('https://i3.hentaifox.com/') ||
              it.coverUrl.startsWith('https://i3.hentaifoxcd.com/'),
          isTrue,
          reason: 'the listing cover must be the real thumb, not data:');
      expect(it.coverUrl, isNot(startsWith('data:')));
    }
    // And the first cover actually loads with the app's headers.
    final client = http.Client();
    try {
      final res = await client
          .get(Uri.parse(items.first.coverUrl),
              headers: imageHeaders(items.first.coverUrl))
          .timeout(const Duration(seconds: 30));
      expect(res.statusCode, 200);
      expect(res.bodyBytes, isNotEmpty);
    } finally {
      client.close();
    }
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('live: previously failing Summer Slurp thumb + detail cover '
      'load', () async {
    final client = http.Client();
    try {
      for (final url in [
        'https://i3.hentaifoxcd.com/005/4317515/thumb.jpg',
        'https://i3.hentaifoxcd.com/005/4317515/cover.jpg',
      ]) {
        final res = await client
            .get(Uri.parse(url), headers: imageHeaders(url))
            .timeout(const Duration(seconds: 30));
        expect(res.statusCode, 200, reason: url);
        expect(res.bodyBytes, isNotEmpty, reason: url);
      }
    } finally {
      client.close();
    }
  }, timeout: const Timeout(Duration(minutes: 2)));
}
