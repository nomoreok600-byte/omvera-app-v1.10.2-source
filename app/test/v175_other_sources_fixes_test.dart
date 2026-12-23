// Other-sources stall-class fixes (v1.7.5).
//
// Two small findings from the live VM probes (2026-12-03) for the
// sources other than Katana:
//
// 1. ManhuaHot detail() dropped .5 chapters: the chapter regex
//    required `/chap-\d+/`, so `/chap-71-5/` never matched — live:
//    "10 Years Where I Loved You The Most" lists chap-1-5 and
//    chap-71-5, the old code found 71 chapters, the page holds 73.
//    Fix: [manhuahotChapterNumber] + the widened href pattern.
// 2. nhentai detail pages state the page count inside a tag
//    container (`Pages:` + markup + `<span class="name">50</span>`),
//    which neither galleryPageCount nor the `"pages":` JSON fallback
//    sees — so the crawl ran with a null count even though the total
//    is on the page. Fix: [nhentaiGalleryPageCount], wired into
//    detail() and chapterPages().
//
// No live network is used here: fetches are scripted through a
// MockClient injected via the @visibleForTesting hook.
//
// Run with: flutter test test/v175_other_sources_fixes_test.dart
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:xcomix/image_scraper.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/sources/manhuahot.dart';
import 'package:xcomix/sources/nhentai.dart';

/// One gallery reader page carrying its image (live shape: the real
/// <img> plus the logo, which the extractor excludes).
String _readerPageHtml(String imgUrl) => '''
<html><head><title>Page</title></head><body>
<img src="/img/logo.svg" alt="logo" width="46" height="30">
<div id="image-container">
<a href="/g/123/2/"><img src="$imgUrl" class="fit-horizontal" alt="Page"></a>
</div>
</body></html>
''';

/// A reader page with NO image: the live shape of a page past the
/// true end (nhentai serves a 200 shell with an empty container for
/// any page number).
const _imagelessReaderHtml = '''
<html><head><title>Page</title></head><body>
<img src="/img/logo.svg" alt="logo" width="46" height="30">
<div id="image-container"></div>
</body></html>
''';

/// nhentai detail page in the LIVE shape (2026-12-03): the count
/// sits in the "Pages:" tag container, not adjacent to the label.
String _nhentaiDetailHtml(int pages) => '''
<html><head><title>Gallery title | nhentai.to</title></head><body>
<h1>Gallery title</h1>
<meta property="og:image" content="https://supercdn.site/galleries/4299403/cover.webp">
<div class="tag-container field-name">
  Pages:
  <span class="tags">
    <a href="#" class="tag">
      <span class="name">$pages</span>
    </a>
  </span>
</div>
<div class="tag-container field-name">
  Uploaded:
  <span class="tags"><time datetime="2020-05-13T01:50:00Z">13/05/2020</time></span>
</div>
</body></html>
''';

/// ManhuaHot detail page in the live shape: chapter links carry the
/// release date in the link text; two of them are .5 chapters.
const _manhuahotDetailHtml = '''
<html><head><title>Test Title - ManhuaHot</title></head><body>
<h1>Test Title</h1>
<div class="summary">
<a href="https://manhuahot.com/manga/test-title/chap-1/">Chap 1 May 1, 2026</a>
<a href="https://manhuahot.com/manga/test-title/chap-1-5/">Chap 1.5 May 2, 2026</a>
<a href="https://manhuahot.com/manga/test-title/chap-2/">Chap 2 May 3, 2026</a>
<a href="https://manhuahot.com/manga/test-title/chap-71-5/">Chap 71.5 Jun 1, 2026</a>
<a href="https://manhuahot.com/manga/other-title/chap-9/">Chap 9</a>
</div>
</body></html>
''';

void main() {
  tearDown(() {
    testSourceHttpClient = null;
  });

  group('manhuahotChapterNumber', () {
    test('dash .5 chapters', () {
      expect(
        manhuahotChapterNumber(
            'https://manhuahot.com/manga/x/chap-71-5/'),
        '71.5',
      );
      expect(
        manhuahotChapterNumber(
            'https://manhuahot.com/manga/x/chap-1-5/'),
        '1.5',
      );
    });

    test('plain chapters', () {
      expect(
        manhuahotChapterNumber(
            'https://manhuahot.com/manga/x/chap-156/'),
        '156',
      );
      expect(
        manhuahotChapterNumber(
            'https://manhuahot.com/manga/x/chap-0/'),
        '0',
      );
    });

    test('dot form passes through', () {
      expect(
        manhuahotChapterNumber(
            'https://manhuahot.com/manga/x/chap-110.1/'),
        '110.1',
      );
    });

    test('no chapter marker -> empty', () {
      expect(manhuahotChapterNumber('https://manhuahot.com/manga/x/'), '');
    });
  });

  group('ManhuaHot detail() .5 chapters', () {
    test('detail lists chap-1-5 and chap-71-5 as 1.5 and 71.5', () async {
      testSourceHttpClient = MockClient((request) async {
        if (request.url.path == '/manga/test-title/') {
          return http.Response(_manhuahotDetailHtml, 200);
        }
        return http.Response('not found', 404);
      });
      final detail = await ManhuahotSource()
          .detail('https://manhuahot.com/manga/test-title/');
      final numbers = detail.chapters.map((c) => c.number).toList();
      expect(
        numbers,
        ['1', '1.5', '2', '71.5'],
        reason: 'the live page holds 4 chapters for this title; the '
            'old regex found only 1 and 2 (the .5 links never matched)',
      );
      expect(detail.manga.chapterCount, 4);
      expect(detail.manga.latestChapter, '71.5');
    });
  });

  group('nhentaiGalleryPageCount', () {
    test('live tag-container shape', () {
      expect(nhentaiGalleryPageCount(_nhentaiDetailHtml(50)), 50);
      expect(nhentaiGalleryPageCount(_nhentaiDetailHtml(3)), 3);
    });

    test('inline "Pages: N" text is not this helper\'s shape', () {
      // galleryPageCount handles that shape; this helper only covers
      // the tag container, and must not misread other numbers.
      expect(
        nhentaiGalleryPageCount(
            '<div>Pages: 6 Uploaded: 13/05/2020</div>'),
        isNull,
      );
    });

    test('no Pages label -> null', () {
      expect(nhentaiGalleryPageCount('<html><body>hi</body></html>'),
          isNull);
    });
  });

  group('nhentai detail() + chapterPages() with the live count', () {
    test('detail reports the tag-container count', () async {
      testSourceHttpClient = MockClient((request) async {
        if (request.url.path == '/g/123/') {
          return http.Response(_nhentaiDetailHtml(50), 200);
        }
        return http.Response('not found', 404);
      });
      final detail =
          await NhentaiSource().detail('https://nhentai.to/g/123/');
      expect(detail.manga.chapterCount, 50);
    });

    test('chapterPages uses the known count: no unknown-count probe '
        're-fetch after the repair pass', () async {
      // Gallery 123, 3 pages (detail says so, in the live tag
      // container shape). Pages 1-3 resolve in the first batch;
      // pages 4-8 come back as imageless past-the-end shells.
      const imgBase = 'https://supercdn.site/galleries/4299403';
      final calls = <String, int>{};
      testSourceHttpClient = MockClient((request) async {
        final path = request.url.path;
        calls[path] = (calls[path] ?? 0) + 1;
        if (path == '/g/123/') {
          return http.Response(_nhentaiDetailHtml(3), 200);
        }
        final pageMatch =
            RegExp(r'^/g/123/(\d+)/$').firstMatch(path);
        if (pageMatch != null) {
          final page = int.parse(pageMatch.group(1)!);
          if (page <= 3) {
            return http.Response(_readerPageHtml('$imgBase/$page.webp'), 200);
          }
          return http.Response(_imagelessReaderHtml, 200);
        }
        return http.Response('not found', 404);
      });
      final pages = await NhentaiSource().chapterPages(
        'https://nhentai.to/g/123/',
        'https://nhentai.to/g/123/',
      );
      expect(pages, [
        for (var p = 1; p <= 3; p++) '$imgBase/$p.webp',
      ]);
      // The count was known (3): one imageless page past it ends the
      // crawl, and the known-count completion probe finds nothing
      // missing — so the unknown-count probe never runs. Each
      // past-the-end page is fetched once in the batch + 3 times in
      // the repair pass = 4 calls. With a null count the probe would
      // re-fetch each of them once more (5 calls).
      expect(calls['/g/123/4/'], 4);
      expect(calls['/g/123/9/'], isNull,
          reason: 'the crawl never runs past the first batch');
    });
  });

  group('chapterNumberFromId — ManhuaHot dash .5 ids (v1.7.5)', () {
    test('chap-71-5 reads 71.5, not 71', () {
      expect(
        chapterNumberFromId(
            'https://manhuahot.com/manga/some-title/chap-71-5/'),
        '71.5',
      );
      expect(
        chapterNumberFromId(
            'https://manhuahot.com/manga/some-title/chap-1-5/'),
        '1.5',
      );
    });

    test('plain chap-NNN still reads N; chapter-N-M still reads N.M',
        () {
      expect(
        chapterNumberFromId(
            'https://manhuahot.com/manga/some-title/chap-156/'),
        '156',
      );
      expect(
        chapterNumberFromId(
            'https://chapmanganato.to/manga/some-title/chapter-30-5'),
        '30.5',
      );
    });
  });

  group('swapNhentaiImageHost (v1.7.5)', () {
    test('supercdn.site -> i.nhentai.net, identical path', () {
      expect(
        swapNhentaiImageHost(
            'https://supercdn.site/galleries/123/1.webp'),
        'https://i.nhentai.net/galleries/123/1.webp',
      );
    });

    test('non-supercdn hosts -> null; i.nhentai.net stays put', () {
      expect(
          swapNhentaiImageHost(
              'https://i.nhentai.net/galleries/123/1.webp'),
          isNull);
      expect(
          swapNhentaiImageHost('https://fmcdn.net/covers/a.jpg'), isNull);
    });

    test('unparseable URL -> null', () {
      expect(swapNhentaiImageHost('not a url :::'), isNull);
    });

    test('alternateImageHostUrls includes the nhentai swap', () {
      expect(
        alternateImageHostUrls(
            'https://supercdn.site/galleries/123/1.webp'),
        ['https://i.nhentai.net/galleries/123/1.webp'],
      );
    });
  });

  group('_fetchNetwork nhentai fallback (MockClient)', () {
    late List<String> seenHosts;
    late ImageScraper scraper;

    setUp(() {
      seenHosts = <String>[];
      scraper = ImageScraper.instance;
    });

    tearDown(() {
      scraper.testClient = null;
    });

    test('a 403 on supercdn.site falls back to i.nhentai.net', () async {
      scraper.testClient = MockClient((request) async {
        seenHosts.add(request.url.host);
        if (request.url.host == 'supercdn.site') {
          return http.Response('Your request was blocked.', 403,
              request: request);
        }
        return http.Response.bytes(Uint8List.fromList([1, 2, 3, 4]), 200,
            request: request);
      });
      final bytes = await scraper.fetchNetworkForTest(
          'https://supercdn.site/galleries/123/1.webp');
      expect(bytes, Uint8List.fromList([1, 2, 3, 4]));
      // 3 retries on supercdn.site, then exactly one attempt on
      // i.nhentai.net (the live 403 is a datacenter-IP block, not a
      // Referer issue — the same path serves 200 from i.nhentai.net).
      expect(seenHosts, [
        'supercdn.site',
        'supercdn.site',
        'supercdn.site',
        'i.nhentai.net',
      ]);
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('404 on supercdn.site never triggers the fallback', () async {
      scraper.testClient = MockClient((request) async {
        seenHosts.add(request.url.host);
        if (request.url.host == 'supercdn.site') {
          return http.Response('', 404, request: request);
        }
        return http.Response.bytes(Uint8List.fromList([1, 2, 3, 4]), 200,
            request: request);
      });
      await expectLater(
        scraper.fetchNetworkForTest(
            'https://supercdn.site/galleries/123/1.webp'),
        throwsA(isA<HttpException>()),
      );
      expect(seenHosts, ['supercdn.site']);
    });
  });
}
