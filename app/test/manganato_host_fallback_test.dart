// Manganato 2xstorage host fallback (v1.4.2, FIX 1).
//
// LIVE EVIDENCE (2026-11-09, curl from this VM, app's exact headers):
// - Both img-r1 / img-r2 REQUIRE Referer exactly
//   https://www.manganato.gg/ (no Referer -> 403, no-www -> 403).
// - /project-mars/1/1.webp: img-r2 -> 503, img-r1 -> 200 (39,744 B).
//   img-r2 is flaky/failing while img-r1 serves the identical path.
//   (The Oct 2026 backend proxy had the same r2 -> r1 fallback).
//
// The fix lives in ImageScraper._fetchNetwork: after the 3 retries on
// the original host fail (non-200, non-404), the identical path is
// retried once on the other img-rN host with the same headers. A 404
// never triggers the fallback (the image genuinely does not exist).
//
// FOLLOW-UP (2026-11-09): Manganato moved some covers to a NEW host,
// storage.waitst.com, which the r1/r2 fallback does not cover and
// which 403s on the app's old own-host Referer. Both Referer tables
// (image_scraper.dart _refererForHost, sources/common.dart
// refererForUrl) now map any host containing 'waitst' to
// https://www.manganato.gg/ — verified live by curl: no Referer ->
// 403, Referer https://storage.waitst.com/ -> 403, Referer
// https://www.manganato.gg/ -> 200 (58-76 KB) for all three failing
// covers (Kissing is the Easy Part, Morgana And Oz, KESTREL).
//
// No live network is used here: the swap helper is unit-tested pure,
// and _fetchNetwork is exercised through a MockClient injected via
// the @visibleForTesting hook (Cronet is never built in tests).
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:xcomix/image_scraper.dart';
import 'package:xcomix/sources/common.dart';

void main() {
  group('swap2xstorageHost', () {
    test('r2 -> r1, identical path', () {
      expect(
        swap2xstorageHost(
            'https://img-r2.2xstorage.com/project-mars/1/1.webp'),
        'https://img-r1.2xstorage.com/project-mars/1/1.webp',
      );
    });

    test('r1 -> r2, identical path', () {
      expect(
        swap2xstorageHost(
            'https://img-r1.2xstorage.com/thumb/some-manga.webp'),
        'https://img-r2.2xstorage.com/thumb/some-manga.webp',
      );
    });

    test('preserves query and fragment', () {
      expect(
        swap2xstorageHost(
            'https://img-r2.2xstorage.com/a/b.jpg?x=1#frag'),
        'https://img-r1.2xstorage.com/a/b.jpg?x=1#frag',
      );
    });

    test('non-2xstorage host -> null', () {
      expect(swap2xstorageHost('https://fmcdn.net/covers/a.jpg'), isNull);
      expect(
          swap2xstorageHost('https://www.manganato.gg/manga/x'), isNull);
    });

    test('other rN hosts -> null (only r1/r2 are swapped)', () {
      expect(swap2xstorageHost('https://img-r3.2xstorage.com/a.jpg'),
          isNull);
    });

    test('unparseable URL -> null', () {
      expect(swap2xstorageHost('not a url :::'), isNull);
    });
  });

  group('_fetchNetwork host fallback (MockClient)', () {
    late List<String> seenHosts;
    late ImageScraper scraper;

    setUp(() {
      seenHosts = <String>[];
      scraper = ImageScraper.instance;
    });

    tearDown(() {
      scraper.testClient = null;
    });

    MockClient clientFor(Map<String, Object> behavior) {
      // behavior: host -> status code, or 'throw' for a connection error.
      return MockClient((request) async {
        seenHosts.add(request.url.host);
        final action = behavior[request.url.host];
        if (action == 'throw') {
          throw http.ClientException('connection failed', request.url);
        }
        final status = action is int ? action : 404;
        if (status == 200) {
          return http.Response.bytes(
              Uint8List.fromList([1, 2, 3, 4]), 200,
              request: request);
        }
        return http.Response('', status, request: request);
      });
    }

    test('failing r2 URL falls back to r1 and returns its bytes', () async {
      scraper.testClient =
          clientFor({'img-r2.2xstorage.com': 503, 'img-r1.2xstorage.com': 200});
      final bytes = await scraper.fetchNetworkForTest(
          'https://img-r2.2xstorage.com/project-mars/1/1.webp');
      expect(bytes, Uint8List.fromList([1, 2, 3, 4]));
      // 3 retries on r2, then exactly one attempt on r1.
      expect(seenHosts, [
        'img-r2.2xstorage.com',
        'img-r2.2xstorage.com',
        'img-r2.2xstorage.com',
        'img-r1.2xstorage.com',
      ]);
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('failing r1 URL falls back to r2', () async {
      scraper.testClient =
          clientFor({'img-r1.2xstorage.com': 503, 'img-r2.2xstorage.com': 200});
      final bytes = await scraper.fetchNetworkForTest(
          'https://img-r1.2xstorage.com/thumb/some-manga.webp');
      expect(bytes, Uint8List.fromList([1, 2, 3, 4]));
      expect(seenHosts.last, 'img-r2.2xstorage.com');
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('connection error on r2 falls back to r1', () async {
      scraper.testClient = clientFor(
          {'img-r2.2xstorage.com': 'throw', 'img-r1.2xstorage.com': 200});
      final bytes = await scraper.fetchNetworkForTest(
          'https://img-r2.2xstorage.com/project-mars/1/1.webp');
      expect(bytes, Uint8List.fromList([1, 2, 3, 4]));
      expect(seenHosts, contains('img-r1.2xstorage.com'));
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('404 on r2 never triggers the fallback', () async {
      scraper.testClient =
          clientFor({'img-r2.2xstorage.com': 404, 'img-r1.2xstorage.com': 200});
      await expectLater(
        scraper.fetchNetworkForTest(
            'https://img-r2.2xstorage.com/project-mars/1/1.webp'),
        throwsA(isA<HttpException>()),
      );
      expect(seenHosts, ['img-r2.2xstorage.com'],
          reason: 'a 404 means the image does not exist — no r1 attempt');
    });

    test('non-2xstorage 503 throws with no fallback attempt', () async {
      scraper.testClient = clientFor({'fmcdn.net': 503});
      await expectLater(
        scraper.fetchNetworkForTest('https://fmcdn.net/covers/a.jpg'),
        throwsA(isA<HttpException>()),
      );
      expect(seenHosts, ['fmcdn.net', 'fmcdn.net', 'fmcdn.net']);
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('both hosts failing throws (last error is the r1 attempt)',
        () async {
      scraper.testClient = clientFor(
          {'img-r2.2xstorage.com': 503, 'img-r1.2xstorage.com': 502});
      await expectLater(
        scraper.fetchNetworkForTest(
            'https://img-r2.2xstorage.com/project-mars/1/1.webp'),
        throwsA(predicate((e) =>
            e is HttpException && e.message.contains('img-r1'))),
      );
      expect(seenHosts.last, 'img-r1.2xstorage.com');
    }, timeout: const Timeout(Duration(seconds: 30)));
  });

  group('waitst referer (v1.4.2 follow-up)', () {
    const waitstCover =
        'https://storage.waitst.com/thumb/kestrel.webp';

    test('imageHeaders: waitst URL gets the manganato Referer', () {
      expect(
        imageHeaders(waitstCover)['Referer'],
        'https://www.manganato.gg/',
      );
      // All three covers that failed the QA gate.
      for (final slug in [
        'kissing-is-the-easy-part',
        'morgana-and-oz',
        'kestrel',
      ]) {
        expect(
          imageHeaders('https://storage.waitst.com/thumb/$slug.webp')
              ['Referer'],
          'https://www.manganato.gg/',
          reason: '$slug cover must carry the manganato Referer',
        );
      }
    });

    test('refererForUrl: waitst URL gets the manganato Referer', () {
      expect(
        refererForUrl(waitstCover),
        'https://www.manganato.gg/',
      );
    });

    test('unrelated hosts still get their own-host Referer', () {
      expect(
        imageHeaders('https://example.com/a.jpg')['Referer'],
        'https://example.com/',
      );
      expect(
        refererForUrl('https://example.com/a.jpg'),
        'https://example.com/',
      );
    });

    test('fetch sends the manganato Referer for a waitst URL', () async {
      final scraper = ImageScraper.instance;
      String? sentReferer;
      scraper.testClient = MockClient((request) async {
        sentReferer = request.headers['Referer'];
        return http.Response.bytes(
            Uint8List.fromList([1, 2, 3, 4]), 200,
            request: request);
      });
      try {
        final bytes = await scraper.fetchNetworkForTest(waitstCover);
        expect(bytes, Uint8List.fromList([1, 2, 3, 4]));
        expect(sentReferer, 'https://www.manganato.gg/',
            reason: 'the fetch that 403d in QA must carry the '
                'manganato Referer, not the waitst host');
      } finally {
        scraper.testClient = null;
      }
    }, timeout: const Timeout(Duration(seconds: 30)));
  });
}
