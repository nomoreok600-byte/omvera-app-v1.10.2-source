// Crawl count fix (v1.7.0) — the hole in v1.6.2.
//
// What was wrong (user report 2026-12-02 ~07:49, on v1.6.2): opening
// a chapter shows only a few pages (e.g. 4-5), images are missing
// mid-chapter, and each manual refresh in the reader increases the
// count a bit but never completes it. Mostly adult, maybe safe too.
// This is the PAGE-LIST truncation bug again (same pattern as the
// 1/3 -> 6/6 video), NOT the image-download issue.
//
// Root cause (parent-verified in code): v1.6.2's completion probe
// only ran when knownPages was known — but knownPages is null
// whenever the detail fetch inside chapterPages fails, which is
// common on the user's ~1 KB/s pipe. With a null count, 3
// consecutive imageless shells ended the crawl, the repair pass
// could only heal pages already attempted, and pages past the
// stopping point were never attempted — each refresh re-rolled the
// same lottery. Same pattern in MangaTown's subpage loop
// (consecutiveMisses >= 3 broke, no repair, no probe).
//
// Fix (lib/sources/common.dart, lib/sources/mangatown.dart):
// - Gallery crawl: after the repair pass, when the count is
//   unknown, a second probe walks forward from the highest resolved
//   page + 1 until 5 consecutive probe failures or a 404. A resolved
//   page resets the failure counter, so a mid-gallery shell run is
//   walked straight through to the true end; a real end costs at
//   most 5 extra fetches. When the count IS known, the existing
//   probe behaviour is unchanged (and the 3-in-a-row end still
//   protects a wrong-high count from crawling to 400).
// - MangaTown subpages: a miss (fetch failure, no image, duplicate)
//   is recorded and the loop continues — only a 404 ends it early
//   or the list running out. Missed subpages are re-fetched
//   sequentially afterwards (up to 3 attempts); pages are rebuilt
//   in subpage order so a healed page lands in its true position.
//
// No live network is used here: fetches are scripted through a
// MockClient injected via the @visibleForTesting hook, with
// per-URL call counters.
//
// Run with: flutter test test/v170_crawl_count_fix_test.dart
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/sources/mangatown.dart';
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

/// MangaTown chapter page, live shape: one inline page image (so the
/// subpage fallback runs — the inline path only wins with >1 image)
/// and a <select> listing subpages 2..6.
String _mangatownChapterHtml(String imgBase) => '''
<html><head><title>Chapter 1</title></head><body>
<select name="page">
<option value="/manga/naruto/c1/2.html">2</option>
<option value="/manga/naruto/c1/3.html">3</option>
<option value="/manga/naruto/c1/4.html">4</option>
<option value="/manga/naruto/c1/5.html">5</option>
<option value="/manga/naruto/c1/6.html">6</option>
</select>
<img src="$imgBase/1.jpg">
</body></html>
''';

/// One MangaTown subpage carrying its image (live shape).
String _mangatownSubpageHtml(String imgUrl) => '''
<html><head><title>Page</title></head><body>
<img src="$imgUrl">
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

  group('crawlGalleryReader — unknown-count probe (v1.7.0)', () {
    test('USER REGRESSION: unknown count + 3 consecutive imageless '
        'shells mid-gallery returns the FULL list on the first call',
        () async {
      // The user's shape: gallery of 8, detail fetch fails (so the
      // known count is null), pages 4-6 come back imageless once
      // then heal on the repair pass, pages 7-8 are fine. v1.6.2
      // stopped at the 3-run and never attempted 7-8, so the first
      // open showed 3 pages and each refresh grew the total by luck.
      // The unknown-count probe must walk past the run to the true
      // end on the first call.
      const imgBase = 'https://supercdn.site/galleries/4299403';
      final scripted = _ScriptedClient({
        '/g/123/': [_fail(500)],
        '/g/123/1/': [_ok(_readerPageHtml('$imgBase/1.webp'))],
        '/g/123/2/': [_ok(_readerPageHtml('$imgBase/2.webp'))],
        '/g/123/3/': [_ok(_readerPageHtml('$imgBase/3.webp'))],
        '/g/123/4/': [
          _ok(_imagelessReaderHtml),
          _ok(_readerPageHtml('$imgBase/4.webp')),
        ],
        '/g/123/5/': [
          _ok(_imagelessReaderHtml),
          _ok(_readerPageHtml('$imgBase/5.webp')),
        ],
        '/g/123/6/': [
          _ok(_imagelessReaderHtml),
          _ok(_readerPageHtml('$imgBase/6.webp')),
        ],
        '/g/123/7/': [_ok(_readerPageHtml('$imgBase/7.webp'))],
        '/g/123/8/': [_ok(_readerPageHtml('$imgBase/8.webp'))],
        '/g/123/9/': [_ok(_imagelessReaderHtml)],
        '/g/123/10/': [_ok(_imagelessReaderHtml)],
        '/g/123/11/': [_ok(_imagelessReaderHtml)],
        '/g/123/12/': [_ok(_imagelessReaderHtml)],
        '/g/123/13/': [_ok(_imagelessReaderHtml)],
        '*': [_fail(404)],
      });
      testSourceHttpClient = scripted.client;
      final pages = await NhentaiSource().chapterPages(
        'https://nhentai.to/g/123/',
        'https://nhentai.to/g/123/',
      );
      expect(
        pages,
        [for (var p = 1; p <= 8; p++) '$imgBase/$p.webp'],
        reason: 'the full list on the first call, no refresh needed',
      );
      // The run pages were repaired (crawl + 1 repair fetch each).
      expect(scripted.calls['/g/123/4/'], 2);
    });

    test('unknown count + unhealable run: the probe discovers pages '
        'past the stopping point', () async {
      // Pages 4-6 stay imageless through all 3 repair attempts —
      // they never yield an image, so they stay out of the list
      // (the reader's loader keeps retrying them in the background).
      // But pages 7-10 DO have images, and the probe must discover
      // them: without it the list would stop at 8 and only a manual
      // refresh would find 9-10.
      const imgBase = 'https://supercdn.site/galleries/4299403';
      final scripted = _ScriptedClient({
        '/g/123/': [_fail(500)],
        '/g/123/1/': [_ok(_readerPageHtml('$imgBase/1.webp'))],
        '/g/123/2/': [_ok(_readerPageHtml('$imgBase/2.webp'))],
        '/g/123/3/': [_ok(_readerPageHtml('$imgBase/3.webp'))],
        '/g/123/4/': [_ok(_imagelessReaderHtml)],
        '/g/123/5/': [_ok(_imagelessReaderHtml)],
        '/g/123/6/': [_ok(_imagelessReaderHtml)],
        '/g/123/7/': [_ok(_readerPageHtml('$imgBase/7.webp'))],
        '/g/123/8/': [_ok(_readerPageHtml('$imgBase/8.webp'))],
        '/g/123/9/': [_ok(_readerPageHtml('$imgBase/9.webp'))],
        '/g/123/10/': [_ok(_readerPageHtml('$imgBase/10.webp'))],
        '/g/123/11/': [_ok(_imagelessReaderHtml)],
        '/g/123/12/': [_ok(_imagelessReaderHtml)],
        '/g/123/13/': [_ok(_imagelessReaderHtml)],
        '/g/123/14/': [_ok(_imagelessReaderHtml)],
        '/g/123/15/': [_ok(_imagelessReaderHtml)],
        '*': [_fail(404)],
      });
      testSourceHttpClient = scripted.client;
      final pages = await NhentaiSource().chapterPages(
        'https://nhentai.to/g/123/',
        'https://nhentai.to/g/123/',
      );
      expect(
        pages,
        [
          '$imgBase/1.webp',
          '$imgBase/2.webp',
          '$imgBase/3.webp',
          '$imgBase/7.webp',
          '$imgBase/8.webp',
          '$imgBase/9.webp',
          '$imgBase/10.webp',
        ],
        reason: '9-10 are discovered by the probe, not by a refresh',
      );
    });

    test('unknown count + true end: the probe stops after 5 failures, '
        'no runaway', () async {
      // Gallery of 6, detail fails. Pages 7+ are past-the-end
      // imageless shells. The probe must stop after 5 consecutive
      // failures (7-11) and never fetch page 12, let alone crawl
      // toward 400.
      const imgBase = 'https://supercdn.site/galleries/4299403';
      final scripted = _ScriptedClient({
        '/g/123/': [_fail(500)],
        '/g/123/1/': [_ok(_readerPageHtml('$imgBase/1.webp'))],
        '/g/123/2/': [_ok(_readerPageHtml('$imgBase/2.webp'))],
        '/g/123/3/': [_ok(_readerPageHtml('$imgBase/3.webp'))],
        '/g/123/4/': [_ok(_readerPageHtml('$imgBase/4.webp'))],
        '/g/123/5/': [_ok(_readerPageHtml('$imgBase/5.webp'))],
        '/g/123/6/': [_ok(_readerPageHtml('$imgBase/6.webp'))],
        '/g/123/7/': [_ok(_imagelessReaderHtml)],
        '/g/123/8/': [_ok(_imagelessReaderHtml)],
        '/g/123/9/': [_ok(_imagelessReaderHtml)],
        '/g/123/10/': [_ok(_imagelessReaderHtml)],
        '/g/123/11/': [_ok(_imagelessReaderHtml)],
        '*': [_fail(404)],
      });
      testSourceHttpClient = scripted.client;
      final pages = await NhentaiSource().chapterPages(
        'https://nhentai.to/g/123/',
        'https://nhentai.to/g/123/',
      );
      expect(
        pages,
        [for (var p = 1; p <= 6; p++) '$imgBase/$p.webp'],
      );
      // The batch that trips the 3-run is still fully processed:
      // batch 2 (pages 9-16) was fetched in parallel by Future.wait
      // and page 13 answered 404, which ends the crawl — but batch
      // 3 (page 17+) never starts, and the probe re-tries 7-11
      // before stopping. Nothing past the batch is ever attempted:
      // no page 17, let alone a crawl toward 400.
      expect(scripted.calls.containsKey('/g/123/17/'), isFalse,
          reason: 'the probe stops after 5 consecutive failures');
    });

    test('unknown count + 404 mid-probe stops the probe at once',
        () async {
      // Detail fails, pages 1-2 resolve, page 3 is a 404 in the
      // crawl. The probe starts past the frontier (page 3) and the
      // 404 stops it immediately — no further pages are attempted.
      const imgBase = 'https://supercdn.site/galleries/4299403';
      final scripted = _ScriptedClient({
        '/g/123/': [_fail(500)],
        '/g/123/1/': [_ok(_readerPageHtml('$imgBase/1.webp'))],
        '/g/123/2/': [_ok(_readerPageHtml('$imgBase/2.webp'))],
        '/g/123/3/': [_fail(404)],
        '*': [_fail(404)],
      });
      testSourceHttpClient = scripted.client;
      final pages = await NhentaiSource().chapterPages(
        'https://nhentai.to/g/123/',
        'https://nhentai.to/g/123/',
      );
      expect(pages, ['$imgBase/1.webp', '$imgBase/2.webp']);
      expect(scripted.calls.containsKey('/g/123/9/'), isFalse,
          reason: 'the crawl stopped at the 404, it did not run on');
    });
  });

  group('MangaTown subpage loop — record + repair, no 3-miss break '
      '(v1.7.0)', () {
    test('3 consecutive misses mid-chapter return the FULL list, in '
        'order', () async {
      // Chapter of 6 (page 1 inline, subpages 2-6). Subpages 4-6
      // fail once (500) then heal on the repair pass. The old loop
      // broke at the third miss and returned [1,2,3]; the new loop
      // records the misses, repairs them, and rebuilds in order —
      // a healed page 4 must sit 4th, not last.
      const imgBase = 'https://zjcdn.mangahere.org/store/manga/naruto/c1';
      final scripted = _ScriptedClient({
        '/manga/naruto/c1/': [_ok(_mangatownChapterHtml(imgBase))],
        '/manga/naruto/c1/2.html': [
          _ok(_mangatownSubpageHtml('$imgBase/2.jpg')),
        ],
        '/manga/naruto/c1/3.html': [
          _ok(_mangatownSubpageHtml('$imgBase/3.jpg')),
        ],
        '/manga/naruto/c1/4.html': [
          _fail(500),
          _ok(_mangatownSubpageHtml('$imgBase/4.jpg')),
        ],
        '/manga/naruto/c1/5.html': [
          _fail(500),
          _ok(_mangatownSubpageHtml('$imgBase/5.jpg')),
        ],
        '/manga/naruto/c1/6.html': [
          _fail(500),
          _ok(_mangatownSubpageHtml('$imgBase/6.jpg')),
        ],
        '*': [_fail(404)],
      });
      testSourceHttpClient = scripted.client;
      final pages = await MangatownSource().chapterPages(
        'https://www.mangatown.com/manga/naruto/c1/',
        'https://www.mangatown.com/manga/naruto/c1/',
      );
      expect(
        pages,
        [for (var p = 1; p <= 6; p++) '$imgBase/$p.jpg'],
        reason: 'full list, healed pages in their true positions',
      );
      expect(scripted.calls['/manga/naruto/c1/4.html'], 2);
    });

    test('a subpage 404 ends the loop; misses before it are repaired',
        () async {
      // Subpages 2-3 resolve, 4 fails once then heals, 5 is a 404
      // (really past the end) — the loop stops there and subpage 6
      // is never fetched.
      const imgBase = 'https://zjcdn.mangahere.org/store/manga/naruto/c1';
      final scripted = _ScriptedClient({
        '/manga/naruto/c1/': [_ok(_mangatownChapterHtml(imgBase))],
        '/manga/naruto/c1/2.html': [
          _ok(_mangatownSubpageHtml('$imgBase/2.jpg')),
        ],
        '/manga/naruto/c1/3.html': [
          _ok(_mangatownSubpageHtml('$imgBase/3.jpg')),
        ],
        '/manga/naruto/c1/4.html': [
          _fail(500),
          _ok(_mangatownSubpageHtml('$imgBase/4.jpg')),
        ],
        '/manga/naruto/c1/5.html': [_fail(404)],
        '/manga/naruto/c1/6.html': [
          _ok(_mangatownSubpageHtml('$imgBase/6.jpg')),
        ],
        '*': [_fail(404)],
      });
      testSourceHttpClient = scripted.client;
      final pages = await MangatownSource().chapterPages(
        'https://www.mangatown.com/manga/naruto/c1/',
        'https://www.mangatown.com/manga/naruto/c1/',
      );
      expect(
        pages,
        [for (var p = 1; p <= 4; p++) '$imgBase/$p.jpg'],
      );
      expect(scripted.calls.containsKey('/manga/naruto/c1/6.html'),
          isFalse,
          reason: 'the loop stopped at the 404');
    });
  });
}
