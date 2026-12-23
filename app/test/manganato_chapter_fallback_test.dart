// Manganato chapter fallback (v1.4.3).
//
// LIVE EVIDENCE (2026-11-09, curl from this VM, app's exact headers):
// - The reported failing chapter is "Chapter 1: Lights, Camera,
//   Action!" — Kekkai Sensen - Back 2 Back. Its chapter images live
//   on DIFFERENT hosts per source, and NONE of them has an alternate
//   host that serves the same path:
//     Katana    i1.mangakatana.com/token/.../1.jpg -> 200 (281,079 B)
//               i2.mangakatana.com same path      -> 200 with 0 bytes
//               (an empty-200 trap: looks like success, carries no
//               image — _fetchNetwork already rejects empty 200s).
//     Manganato imgs-2.2xstorage.com/.../1/1.webp -> 200 (161,698 B)
//               img-r1 same path -> 404, img-r2 same path -> 503,
//               imgs-1 -> DNS failure. Content is sharded by series:
//               imgs-2 404s The Dark Swordsman's img-r1 path too.
//     MangaTown zjcdn.mangahere.org/.../h002_-_001.jpg -> 200
//               fmcdn same path -> DNS failure.
//   So swap2xstorageHost (img-r1 <-> img-r2, v1.4.2) cannot help this
//   chapter on any source: its hosts are outside the r1/r2 pair.
//   The tests below pin that: no swap exists for imgs-2 / i1 / zjcdn.
// - Manganato ALSO serves some chapters from storage.waitst.com
//   (The Ultimate Shut-In ch 1, live-verified 200). Waitst chapter
//   URLs use `/zin/<slug>/chapter-N/` paths, so the slug-path filter
//   (`/<slug>/<num>/`) in chapterPages()' fallback is empty for
//   them — and the old fallback then required `2xstorage`, dropping
//   every waitst image and returning ZERO pages. The fix: the
//   fallback ([manganatoFallbackPages]) returns every non-thumbnail
//   image once the slug-path filter finds nothing, whatever host it
//   is on (same as the no-chapter-URL branch already did).
//
// No live network is used here: the fallback helper is unit-tested
// pure, and _fetchNetwork is exercised through a MockClient injected
// via the @visibleForTesting hook (Cronet is never built in tests).
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:xcomix/image_scraper.dart';
import 'package:xcomix/sources/manganato.dart';

void main() {
  group('manganatoFallbackPages', () {
    const kekkaiSlug = 'kekkai-sensen-back-2-back';

    test('scoped images win, whatever host they are on', () {
      final pages = manganatoFallbackPages(
        [
          'https://imgs-2.2xstorage.com/$kekkaiSlug/1/0.webp',
          'https://imgs-2.2xstorage.com/$kekkaiSlug/1/1.webp',
          'https://img-r1.2xstorage.com/thumb/other-manga.webp',
          'https://storage.waitst.com/thumb/other-manga.webp',
        ],
        slug: kekkaiSlug,
        chapterNumber: '1',
      );
      expect(pages, [
        'https://imgs-2.2xstorage.com/$kekkaiSlug/1/0.webp',
        'https://imgs-2.2xstorage.com/$kekkaiSlug/1/1.webp',
      ]);
    });

    test('waitst chapter images survive when the slug-path filter '
        'is empty (the reported failure shape)', () {
      // The Ultimate Shut-In ch 1 (live): waitst URLs carry
      // /zin/<slug>/chapter-1/ paths, never /<slug>/1/ — so the
      // scoped filter finds nothing and the old 2xstorage-only
      // fallback returned zero pages for the whole chapter.
      const slug = 'the-ultimate-shut-in';
      final pages = manganatoFallbackPages(
        [
          'https://storage.waitst.com/zin/$slug/chapter-1/ch_0_1.jpg',
          'https://storage.waitst.com/zin/$slug/chapter-1/ch_0_2.jpg',
          'https://img-r1.2xstorage.com/thumb/$slug.webp',
          'https://storage.waitst.com/thumb/kissing-is-the-easy-part.webp',
        ],
        slug: slug,
        chapterNumber: '1',
      );
      expect(pages, [
        'https://storage.waitst.com/zin/$slug/chapter-1/ch_0_1.jpg',
        'https://storage.waitst.com/zin/$slug/chapter-1/ch_0_2.jpg',
      ]);
    });

    test('thumbnails are always excluded', () {
      final pages = manganatoFallbackPages(
        [
          'https://img-r2.2xstorage.com/thumb/some-manga.webp',
          'https://storage.waitst.com/thumb/other.webp',
          'https://imgs-2.2xstorage.com/$kekkaiSlug/1/0.webp',
        ],
        slug: kekkaiSlug,
        chapterNumber: '1',
      );
      expect(
        pages,
        ['https://imgs-2.2xstorage.com/$kekkaiSlug/1/0.webp'],
      );
    });

    test('no chapter URL to scope by: all non-thumbnails', () {
      expect(
        manganatoFallbackPages([
          'https://imgs-2.2xstorage.com/a/1/0.webp',
          'https://storage.waitst.com/zin/b/chapter-1/c.jpg',
          'https://img-r1.2xstorage.com/thumb/c.webp',
        ]),
        [
          'https://imgs-2.2xstorage.com/a/1/0.webp',
          'https://storage.waitst.com/zin/b/chapter-1/c.jpg',
        ],
      );
    });

    test('empty input stays empty', () {
      expect(
        manganatoFallbackPages([], slug: kekkaiSlug, chapterNumber: '1'),
        isEmpty,
      );
    });
  });

  group('chapter-image hosts with no alternate host', () {
    test('imgs-2 (this chapter on Manganato) has no swap host', () {
      expect(
        swap2xstorageHost(
            'https://imgs-2.2xstorage.com/kekkai-sensen-back-2-back/1/1.webp'),
        isNull,
        reason: 'only img-r1/img-r2 are swapped; imgs-2 serves this '
            'chapter alone (img-r1/r2 404 the same path, imgs-1 does '
            'not resolve)',
      );
    });

    test('i1.mangakatana.com (this chapter on Katana) has no swap host',
        () {
      expect(
        swap2xstorageHost(
            'https://i1.mangakatana.com/token/abc123/1.jpg'),
        isNull,
      );
    });

    test('zjcdn.mangahere.org (this chapter on MangaTown) has no swap host',
        () {
      expect(
        swap2xstorageHost(
            'https://zjcdn.mangahere.org/store/manga/28187/01-001.0/compressed/h002_-_001.jpg'),
        isNull,
      );
    });
  });

  group('manganatoChapterNumber (v1.4.4)', () {
    test('dash slug for a .5 chapter reads as the dot form', () {
      expect(
        manganatoChapterNumber(
            'https://www.manganato.gg/manga/kekkai-sensen-back-2-back/chapter-30-5'),
        '30.5',
      );
    });

    test('plain integer chapters are unchanged', () {
      expect(
        manganatoChapterNumber(
            'https://www.manganato.gg/manga/kekkai-sensen-back-2-back/chapter-1'),
        '1',
      );
      expect(
        manganatoChapterNumber(
            'https://www.manganato.gg/manga/x/chapter-104'),
        '104',
      );
    });

    test('dot slug in the URL passes through', () {
      expect(
        manganatoChapterNumber(
            'https://www.manganato.gg/manga/x/chapter-110.1'),
        '110.1',
      );
    });

    test('relative hrefs work (own-slug fallback links)', () {
      expect(manganatoChapterNumber('/manga/x/chapter-30-5'), '30.5');
      expect(manganatoChapterNumber('/chapter-2'), '2');
    });

    test('no chapter segment -> empty', () {
      expect(
        manganatoChapterNumber('https://www.manganato.gg/manga/x'),
        '',
      );
    });
  });

  group('fallback: .5 chapters + junk URLs (v1.4.4)', () {
    test('scoped filter finds /30.5/ images when the number is 30.5', () {
      // Live shape of the kekkai ch 30.5 page (2026-11-09): the
      // chapter URL is .../chapter-30-5 (dash) but the image paths
      // are .../30.5/... (dot). The old parser read "30" and the
      // scoped filter missed all 10 pages.
      final pages = manganatoFallbackPages(
        [
          'https://imgs-2.2xstorage.com/kekkai-sensen-back-2-back/30.5/0.webp',
          'https://imgs-2.2xstorage.com/kekkai-sensen-back-2-back/30.5/1.webp',
          'https://img-r1.2xstorage.com/thumb/other-manga.webp',
          // The comment-avatar "#" placeholder, resolved against the
          // chapter URL (what chapterPages() actually passes in).
          'https://www.manganato.gg/manga/kekkai-sensen-back-2-back/chapter-30-5',
        ],
        slug: 'kekkai-sensen-back-2-back',
        chapterNumber: '30.5',
      );
      expect(pages, [
        'https://imgs-2.2xstorage.com/kekkai-sensen-back-2-back/30.5/0.webp',
        'https://imgs-2.2xstorage.com/kekkai-sensen-back-2-back/30.5/1.webp',
      ]);
    });

    test('with the OLD number "30" the scoped filter misses .5 images '
        '(documents why the dash parse matters)', () {
      final pages = manganatoFallbackPages(
        [
          'https://imgs-2.2xstorage.com/kekkai-sensen-back-2-back/30.5/0.webp',
          'https://img-r1.2xstorage.com/thumb/other-manga.webp',
        ],
        slug: 'kekkai-sensen-back-2-back',
        chapterNumber: '30',
      );
      // Falls through to the unscoped branch: the chapter image
      // survives (not a thumb), the thumb does not.
      expect(pages, [
        'https://imgs-2.2xstorage.com/kekkai-sensen-back-2-back/30.5/0.webp',
      ]);
    });

    test('unscoped (waitst) branch drops the "#" placeholder '
        'instead of returning the chapter page as a "page"', () {
      // Live shape of The Ultimate Shut-In ch 1 (2026-11-09):
      // 17 waitst images + sidebar thumbs + the comment-avatar "#"
      // (resolved to the chapter URL) + a non-image same-host link.
      final chapterImages = List.generate(
        17,
        (i) =>
            'https://storage.waitst.com/zin/the-ultimate-shut-in/chapter-1/ch_0_${i + 1}.jpg',
      );
      final pages = manganatoFallbackPages(
        [
          ...chapterImages,
          'https://img-r1.2xstorage.com/thumb/other-manga.webp',
          'https://www.manganato.gg/manga/the-ultimate-shut-in/chapter-1',
          'https://www.manganato.gg/manga/the-ultimate-shut-in',
        ],
        slug: 'the-ultimate-shut-in',
        chapterNumber: '1',
      );
      expect(pages, chapterImages);
    });

    test('a non-image URL on the chapter path never becomes a page', () {
      final pages = manganatoFallbackPages(
        [
          'https://imgs-2.2xstorage.com/kekkai-sensen-back-2-back/1/0.webp',
          // Same slug/chapter path, no image extension.
          'https://imgs-2.2xstorage.com/kekkai-sensen-back-2-back/1/track',
          '#',
          '',
        ],
        slug: 'kekkai-sensen-back-2-back',
        chapterNumber: '1',
      );
      expect(pages, [
        'https://imgs-2.2xstorage.com/kekkai-sensen-back-2-back/1/0.webp',
      ]);
    });

    test('query strings and fragments on image URLs still pass', () {
      final pages = manganatoFallbackPages(
        ['https://imgs-2.2xstorage.com/a/1/0.webp?x=1#frag'],
        slug: 'a',
        chapterNumber: '1',
      );
      expect(pages, ['https://imgs-2.2xstorage.com/a/1/0.webp?x=1#frag']);
    });
  });

  group('_fetchNetwork on imgs-2 (MockClient)', () {
    test('a 503 on imgs-2 spends the retry budget and throws — '
        'there is no alternate host to fall back to', () async {
      final scraper = ImageScraper.instance;
      final seenHosts = <String>[];
      scraper.testClient = MockClient((request) async {
        seenHosts.add(request.url.host);
        return http.Response('', 503, request: request);
      });
      try {
        await expectLater(
          scraper.fetchNetworkForTest(
              'https://imgs-2.2xstorage.com/kekkai-sensen-back-2-back/1/1.webp'),
          throwsA(isA<HttpException>()),
        );
        // Exactly the 3 retries on imgs-2, no phantom fallback host.
        expect(seenHosts, [
          'imgs-2.2xstorage.com',
          'imgs-2.2xstorage.com',
          'imgs-2.2xstorage.com',
        ]);
      } finally {
        scraper.testClient = null;
      }
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('a 200 with an empty body (the i2 trap) is not treated as '
        'an image', () async {
      final scraper = ImageScraper.instance;
      scraper.testClient = MockClient((request) async {
        return http.Response.bytes(Uint8List(0), 200, request: request);
      });
      try {
        await expectLater(
          scraper.fetchNetworkForTest(
              'https://i2.mangakatana.com/token/abc123/1.jpg'),
          throwsA(isA<HttpException>()),
        );
      } finally {
        scraper.testClient = null;
      }
    }, timeout: const Timeout(Duration(seconds: 30)));
  });
}
