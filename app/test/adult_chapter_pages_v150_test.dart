// Adult chapter pages (v1.5.0, Item 6).
//
// What was wrong (user report): some adult manga only load a few
// images; retrying a few times eventually shows them all.
// Root cause (verified live 2026-11-11 — see the v1.5.0 handoff):
// - Gallery crawl (nhentai + HentaiFox, common.crawlGalleryReader):
//   a reader page whose fetch failed transiently was SILENTLY
//   SKIPPED, and the first page whose HTML carried no image ENDED
//   the crawl. The hosts do NOT throttle parallel batches (21/21
//   nhentai + 30/30 HentaiFox reader pages return 200 with their
//   image in batches of 8, three rounds running, from this VM). The
//   failure is the user's ~1 KB/s pipe: a 66 KB reader page needs
//   ~70 s at 0.9 KB/s and eight such streams sharing the pipe stall
//   individual streams past fetchText's 60 s stall budget — and a
//   stall throws TimeoutException, which the old per-page fetch did
//   not even catch, so one stalled page could fail the whole crawl.
//   Fix: failed pages are recorded and re-fetched SEQUENTIALLY with
//   backoff in a repair pass (one stream gets the whole pipe);
//   an imageless page no longer ends the crawl while the known page
//   count says pages remain (bounded by 3 consecutive imageless
//   pages, since nhentai serves a 200 reader shell with an empty
//   image container for ANY page number past the true end).
// - Buddy / HentaiDB chapterPages: one fetch carries ALL page images
//   (Buddy ch 1 of "Inside My Sister-in-Law": all 68 img-host images
//   in one 83 KB page), so a chapter was all-or-nothing — one
//   transient failure failed the whole chapter. Fix: retry up to 3
//   times with growing backoff (HentaiDB's bot wall 403s
//   intermittently — live 2026-11-11: /comics 200 once, then detail
//   and /read 403 on every retry).
//
// No live network is used here: fetches are scripted through a
// MockClient injected via the @visibleForTesting hook, with
// per-URL call counters standing in for throttling / stalls.
//
// Run with: flutter test test/adult_chapter_pages_v150_test.dart
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:xcomix/sources/buddy.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/sources/hentaidb.dart';
import 'package:xcomix/sources/hentaifox.dart';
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
/// any page number), and of a transiently imageless page.
const _imagelessReaderHtml = '''
<html><head><title>Page</title></head><body>
<img src="/img/logo.svg" alt="logo" width="46" height="30">
<div id="image-container"></div>
</body></html>
''';

/// Gallery detail page in the live shape: a "Pages: N" label.
String _galleryDetailHtml(int pages) => '''
<html><head><title>Gallery</title></head><body>
<h1>Gallery title</h1>
<div class="tag-container">Pages: $pages Uploaded: 13/05/2020</div>
</body></html>
''';

/// HentaiFox detail page in the live shape: hidden load_pages input.
String _foxDetailHtml(int pages) => '''
<html><head><title>Gallery</title></head><body>
<h1>Gallery title</h1>
<input type="hidden" name="load_pages" id="load_pages" value="$pages" />
<div>Pages: $pages</div>
</body></html>
''';

/// Scripted MockClient: [script] maps a request path to the list of
/// responses served for successive calls to that path (the last entry
/// repeats). [calls] records how many times each path was fetched.
class _ScriptedClient {
  _ScriptedClient(this.script);

  final Map<String, List<http.Response>> script;
  final Map<String, int> calls = {};

  MockClient get client => MockClient((request) async {
        final path = request.url.path;
        final n = (calls[path] ?? 0) + 1;
        calls[path] = n;
        final responses = script[path] ?? script['*']!;
        final index = n <= responses.length ? n - 1 : responses.length - 1;
        return responses[index];
      });
}

http.Response _ok(String body) => http.Response(body, 200);
http.Response _fail(int code) => http.Response('error', code);

void main() {
  tearDown(() {
    testSourceHttpClient = null;
  });

  group('crawlGalleryReader — repair pass (Item 6)', () {
    test('transient 500s + a transiently imageless page are all '
        'repaired, in order', () async {
      // Gallery 123, 6 pages (detail says so). Page 2 fails twice
      // (both tries of the per-page fetch), page 3 comes back
      // imageless once, page 5 fails twice; pages 7+ are past-the-end
      // shells (imageless 200s) that end the crawl.
      const imgBase = 'https://supercdn.site/galleries/4299403';
      final scripted = _ScriptedClient({
        '/g/123/': [_ok(_galleryDetailHtml(6))],
        '/g/123/1/': [_ok(_readerPageHtml('$imgBase/1.webp'))],
        '/g/123/2/': [
          _fail(500),
          _fail(500),
          _ok(_readerPageHtml('$imgBase/2.webp')),
        ],
        '/g/123/3/': [
          _ok(_imagelessReaderHtml),
          _ok(_readerPageHtml('$imgBase/3.webp')),
        ],
        '/g/123/4/': [_ok(_readerPageHtml('$imgBase/4.webp'))],
        '/g/123/5/': [
          _fail(500),
          _fail(500),
          _ok(_readerPageHtml('$imgBase/5.webp')),
        ],
        '/g/123/6/': [_ok(_readerPageHtml('$imgBase/6.webp'))],
        '/g/123/7/': [_ok(_imagelessReaderHtml)],
        '/g/123/8/': [_ok(_imagelessReaderHtml)],
      });
      testSourceHttpClient = scripted.client;
      final pages = await NhentaiSource().chapterPages(
        'https://nhentai.to/g/123/',
        'https://nhentai.to/g/123/',
      );
      expect(
        pages,
        [
          for (var p = 1; p <= 6; p++) '$imgBase/$p.webp',
        ],
        reason: 'every page 1..6 loads, in order, with no manual retry',
      );
      // The repair pass actually re-fetched the failed pages.
      expect(scripted.calls['/g/123/2/'], greaterThanOrEqualTo(3));
      expect(scripted.calls['/g/123/3/'], greaterThanOrEqualTo(2));
      expect(scripted.calls['/g/123/5/'], greaterThanOrEqualTo(3));
    });

    test('a stall (TimeoutException-shaped failure) does not kill the '
        'crawl — the page is repaired', () async {
      // MockClient cannot easily raise TimeoutException through
      // fetchText's stream timeout, so the stall is modelled as a
      // 500: what matters is that a failed page is recorded and
      // repaired instead of failing the chapter. (The TimeoutException
      // path is covered by _fetchGalleryReaderPage catching every
      // non-HTTP error — see the companion unit test below using a
      // throwing client.)
      const imgBase = 'https://supercdn.site/galleries/4299403';
      final scripted = _ScriptedClient({
        '/g/123/': [_ok(_galleryDetailHtml(2))],
        '/g/123/1/': [_ok(_readerPageHtml('$imgBase/1.webp'))],
        '/g/123/2/': [
          _fail(500),
          _fail(500),
          _ok(_readerPageHtml('$imgBase/2.webp')),
        ],
        '/g/123/3/': [_ok(_imagelessReaderHtml)],
      });
      testSourceHttpClient = scripted.client;
      final pages = await NhentaiSource().chapterPages(
        'https://nhentai.to/g/123/',
        'https://nhentai.to/g/123/',
      );
      expect(pages, ['$imgBase/1.webp', '$imgBase/2.webp']);
    });

    test('a throwing client (stall / socket drop) is caught per page, '
        'not fatal to the crawl', () async {
      // The per-page fetch must convert ANY error into "failed page",
      // never let it escape Future.wait and fail the whole chapter.
      var attempts = 0;
      testSourceHttpClient = MockClient((request) async {
        attempts += 1;
        if (request.url.path == '/g/123/') {
          return _ok(_galleryDetailHtml(1));
        }
        if (request.url.path == '/g/123/1/') {
          if (attempts <= 3) throw const SocketException('stalled');
          return _ok(_readerPageHtml(
              'https://supercdn.site/galleries/4299403/1.webp'));
        }
        return _ok(_imagelessReaderHtml);
      });
      final pages = await NhentaiSource().chapterPages(
        'https://nhentai.to/g/123/',
        'https://nhentai.to/g/123/',
      );
      expect(pages, ['https://supercdn.site/galleries/4299403/1.webp']);
    });

    test('404 ends the crawl when the page count is unknown',
        () async {
      // Detail fetch fails -> knownPages is null -> crawl-until-empty.
      const imgBase = 'https://i3.hentaifox.com/005/4321066';
      final scripted = _ScriptedClient({
        '/gallery/999/': [_fail(500)],
        '/g/999/1/': [_ok(_readerPageHtml('$imgBase/1.webp'))],
        '/g/999/2/': [_ok(_readerPageHtml('$imgBase/2.webp'))],
        '/g/999/3/': [_fail(404)],
        '*': [_fail(404)],
      });
      testSourceHttpClient = scripted.client;
      final pages = await HentaifoxSource().chapterPages(
        'https://hentaifox.com/gallery/999/',
        'https://hentaifox.com/gallery/999/',
      );
      expect(pages, ['$imgBase/1.webp', '$imgBase/2.webp']);
      expect(scripted.calls.containsKey('/g/999/9/'), isFalse,
          reason: 'the crawl stopped at the 404, it did not run on');
    });

    test('a wrong-high knownPages does not crawl to 400', () async {
      // Detail lies (Pages: 400); the gallery really has 2 pages.
      // Pages 3, 4, 5 come back imageless -> 3 consecutive imageless
      // pages end the crawl. Repair re-tries them once each and they
      // 404 (really past the end), so they stay dropped.
      const imgBase = 'https://supercdn.site/galleries/4299403';
      final scripted = _ScriptedClient({
        '/g/123/': [_ok(_galleryDetailHtml(400))],
        '/g/123/1/': [_ok(_readerPageHtml('$imgBase/1.webp'))],
        '/g/123/2/': [_ok(_readerPageHtml('$imgBase/2.webp'))],
        '/g/123/3/': [_ok(_imagelessReaderHtml), _fail(404)],
        '/g/123/4/': [_ok(_imagelessReaderHtml), _fail(404)],
        '/g/123/5/': [_ok(_imagelessReaderHtml), _fail(404)],
        '*': [_fail(404)],
      });
      testSourceHttpClient = scripted.client;
      final pages = await NhentaiSource().chapterPages(
        'https://nhentai.to/g/123/',
        'https://nhentai.to/g/123/',
      );
      expect(pages, ['$imgBase/1.webp', '$imgBase/2.webp']);
      // Batch 1 fetches pages 1–8 in parallel, so 6–8 were requested
      // but discarded; the second batch (9+) must never start.
      expect(scripted.calls.containsKey('/g/123/9/'), isFalse,
          reason: 'no crawl past the imageless run');
    });

    test('hentaifox chapterPages honours load_pages and returns all '
        'pages in order', () async {
      const imgBase = 'https://i3.hentaifox.com/005/4321066';
      final scripted = _ScriptedClient({
        '/gallery/177210/': [_ok(_foxDetailHtml(3))],
        '/g/177210/1/': [_ok(_readerPageHtml('$imgBase/1.webp'))],
        '/g/177210/2/': [_ok(_readerPageHtml('$imgBase/2.webp'))],
        '/g/177210/3/': [_ok(_readerPageHtml('$imgBase/3.webp'))],
        '/g/177210/4/': [_ok(_imagelessReaderHtml)],
      });
      testSourceHttpClient = scripted.client;
      final pages = await HentaifoxSource().chapterPages(
        'https://hentaifox.com/gallery/177210/',
        'https://hentaifox.com/gallery/177210/',
      );
      expect(
        pages,
        ['$imgBase/1.webp', '$imgBase/2.webp', '$imgBase/3.webp'],
      );
    });
  });

  group('extractGalleryReaderPageImage', () {
    test('prefers the image whose filename stem is the page number',
        () {
      const html = '''
<html><body>
<img src="https://supercdn.site/galleries/4299403/9.webp" alt="stray">
<img src="https://supercdn.site/galleries/4299403/2.webp" alt="page 2">
</body></html>
''';
      expect(
        extractGalleryReaderPageImage(html, 'https://nhentai.to/g/123/2/'),
        'https://supercdn.site/galleries/4299403/2.webp',
      );
    });

    test('an imageless reader page yields null (past-the-end shell)',
        () {
      expect(
        extractGalleryReaderPageImage(
            _imagelessReaderHtml, 'https://nhentai.to/g/123/3/'),
        isNull,
      );
    });
  });

  group('Buddy chapterPages — retry (Item 6)', () {
    // Chapter page in the live shape: all page images as data-src
    // URLs on img hosts, plus the og:image cover and junk
    // main-domain images that must be excluded.
    const chapterHtml = '''
<html><head>
<meta property="og:image" content="https://manhwabuddy.com/uploads/inside-my-sister-in-law-766.jpg">
<title>Chapter 1</title>
</head><body><div class="reading-content">
<img data-src="https://img03.manhwabuddy.com/chapters/3400/1/1-1f4.jpg">
<img data-src="https://img03.manhwabuddy.com/chapters/3400/1/2-1f4.jpg">
<img data-src="https://img03.manhwabuddy.com/chapters/3400/1/3-1f4.jpg">
<img src="https://manhwabuddy.com/images/manhwabuddy-full.png">
<img src="https://manhwabuddy.com/uploads/honey-bed-talk-cover.jpg">
</div></body></html>
''';

    test('a transient failure is retried and all pages load', () async {
      var calls = 0;
      testSourceHttpClient = MockClient((request) async {
        calls += 1;
        if (calls == 1) return _fail(500);
        return _ok(chapterHtml);
      });
      final pages = await BuddySource().chapterPages(
        'https://manhwabuddy.com/manhwa/inside-my-sister-in-law/chapter-1/',
        'https://manhwabuddy.com/manhwa/inside-my-sister-in-law/',
      );
      expect(calls, 2);
      expect(pages, [
        'https://img03.manhwabuddy.com/chapters/3400/1/1-1f4.jpg',
        'https://img03.manhwabuddy.com/chapters/3400/1/2-1f4.jpg',
        'https://img03.manhwabuddy.com/chapters/3400/1/3-1f4.jpg',
      ]);
    });

    test('three consecutive failures still throw (no silent empty '
        'chapter)', () async {
      testSourceHttpClient = MockClient((request) async => _fail(500));
      await expectLater(
        BuddySource().chapterPages(
          'https://manhwabuddy.com/manhwa/x/chapter-1/',
          'https://manhwabuddy.com/manhwa/x/',
        ),
        throwsA(isA<HttpException>()),
      );
    });
  });

  group('HentaiDB chapterPages — retry past the bot wall (Item 6)', () {
    // /read page in the live shape: all page images under
    // /cm/n<id>/, plus a related-comic cover under /i/ that must be
    // excluded, and a duplicate.
    const readHtml = '''
<html><body><div class="reader">
<img src="/cm/n123/1.webp">
<img src="/cm/n123/2.jpg">
<img src="/cm/n123/1.webp">
<img src="/i/320/related-cover.jpg">
</div></body></html>
''';

    test('intermittent 403s are retried and all pages load', () async {
      var calls = 0;
      testSourceHttpClient = MockClient((request) async {
        calls += 1;
        // _get retries once internally, so the first chapterPages
        // attempt burns calls 1-2; the second attempt gets call 3.
        if (calls <= 2) return _fail(403);
        return _ok(readHtml);
      });
      final pages = await HentaidbSource().chapterPages(
        'https://hentaidb.xyz/comics/some-title-n123',
        'https://hentaidb.xyz/comics/some-title-n123',
      );
      expect(calls, 3);
      expect(pages, [
        'https://hentaidb.xyz/cm/n123/1.webp',
        'https://hentaidb.xyz/cm/n123/2.jpg',
      ]);
    });
  });
}
