// MangaKatana alternate image-server fallback (v1.7.5).
//
// USER REPRO (2026-12-03, screenshots on v1.7.4): "The Regressed
// Mercenary's Machinations", Chapter 83, 54 pages, MangaKatana.
// The chapter loads fine on the site (page counter 10/54), but the
// app reader sat on a black screen at "1 / 54" — page 1 never
// appeared — on a 159-244 KB/s connection, so this was not purely
// his slow connection: the app's fetch for this chapter was
// genuinely stuck.
//
// LIVE EVIDENCE (2026-12-03, curl from this VM, app's exact headers):
// - The chapter page returns 54 image URLs in `var thzq=[...]`, all
//   on https://i1.mangakatana.com/token/... (Server 1).
// - The site offers Server 1 / 2 / 3: Server 2 (?sv=mk) serves the
//   same 54 pages from i7.mangakatana.com, Server 3 (?sv=3) from
//   i6.mangakatana.com — same pages, same byte counts, different
//   tokens per server.
// - CRITICAL: the SAME token path serves IDENTICAL bytes from any of
//   the three hosts — an i1 token fetched on i7 and on i6 each
//   returned 200 with the same 346,326 B as the native i1 fetch.
//   So the fallback is a plain host swap (no chapter re-fetch, no
//   new tokens), exactly like the 2xstorage fallback.
// - All three hosts respond from the VM: i1 3.88 s, i7 1.58 s,
//   i6 1.77 s for the same 346 KB image — i1 is 2.4x slower than
//   its own alternates even from here, and can stall outright for
//   the user's connection. The app had NO alternate-server handling
//   anywhere before this fix.
//
// The fix lives in ImageScraper._fetchNetwork: after the 3 retries
// on the primary host fail (non-200, non-404), the identical path is
// retried once per alternate Katana host (i7 then i6 from i1), from
// zero, with the same headers. A 404 never triggers the fallback
// (the image genuinely does not exist). Because the fallback runs
// inside _fetchNetwork, every retry path — the visible slot's manual
// Retry, the background loader's auto-retry, precache — tries the
// alternates too.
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

/// A Mercenary ch. 83 page URL in the exact live shape (synthetic
/// token — the MockClient below answers it, no live network).
const _katanaPage0 =
    'https://i1.mangakatana.com/token/ec1878584010162769rn6%3At%3A805.6r4p25-4c3q0w%3A3%3A2ns%3A9q272176180/0.jpg';

void main() {
  group('katanaAlternateImageUrls', () {
    test('i1 -> [i7, i6], identical path', () {
      expect(
        katanaAlternateImageUrls(_katanaPage0),
        [
          'https://i7.mangakatana.com/token/ec1878584010162769rn6%3At%3A805.6r4p25-4c3q0w%3A3%3A2ns%3A9q272176180/0.jpg',
          'https://i6.mangakatana.com/token/ec1878584010162769rn6%3At%3A805.6r4p25-4c3q0w%3A3%3A2ns%3A9q272176180/0.jpg',
        ],
      );
    });

    test('i7 -> [i1, i6]; i6 -> [i1, i7]', () {
      expect(
        katanaAlternateImageUrls(_katanaPage0.replaceFirst(
            'i1.mangakatana.com', 'i7.mangakatana.com')),
        [
          'https://i1.mangakatana.com/token/ec1878584010162769rn6%3At%3A805.6r4p25-4c3q0w%3A3%3A2ns%3A9q272176180/0.jpg',
          'https://i6.mangakatana.com/token/ec1878584010162769rn6%3At%3A805.6r4p25-4c3q0w%3A3%3A2ns%3A9q272176180/0.jpg',
        ],
      );
      expect(
        katanaAlternateImageUrls(_katanaPage0.replaceFirst(
            'i1.mangakatana.com', 'i6.mangakatana.com')),
        [
          'https://i1.mangakatana.com/token/ec1878584010162769rn6%3At%3A805.6r4p25-4c3q0w%3A3%3A2ns%3A9q272176180/0.jpg',
          'https://i7.mangakatana.com/token/ec1878584010162769rn6%3At%3A805.6r4p25-4c3q0w%3A3%3A2ns%3A9q272176180/0.jpg',
        ],
      );
    });

    test('preserves query and fragment', () {
      expect(
        katanaAlternateImageUrls(
            'https://i1.mangakatana.com/token/abc/0.jpg?x=1#frag'),
        [
          'https://i7.mangakatana.com/token/abc/0.jpg?x=1#frag',
          'https://i6.mangakatana.com/token/abc/0.jpg?x=1#frag',
        ],
      );
    });

    test('non-Katana host -> empty', () {
      expect(
          katanaAlternateImageUrls('https://fmcdn.net/covers/a.jpg'),
          isEmpty);
      expect(
          katanaAlternateImageUrls('https://mangakatana.com/manga/x'),
          isEmpty);
    });

    test('unlisted iN hosts are never tried (only i1/i6/i7 verified)',
        () {
      expect(
          katanaAlternateImageUrls(
              'https://i2.mangakatana.com/token/abc/0.jpg'),
          isEmpty);
      expect(
          katanaAlternateImageUrls(
              'https://i5.mangakatana.com/token/abc/0.jpg'),
          isEmpty);
    });

    test('unparseable URL -> empty', () {
      expect(katanaAlternateImageUrls('not a url :::'), isEmpty);
    });
  });

  group('alternateImageHostUrls', () {
    test('Katana -> two alternates; 2xstorage -> one; other -> none',
        () {
      expect(alternateImageHostUrls(_katanaPage0), hasLength(2));
      expect(
        alternateImageHostUrls(
            'https://img-r2.2xstorage.com/project-mars/1/1.webp'),
        ['https://img-r1.2xstorage.com/project-mars/1/1.webp'],
      );
      expect(alternateImageHostUrls('https://fmcdn.net/covers/a.jpg'),
          isEmpty);
    });
  });

  group('_fetchNetwork Katana fallback (MockClient)', () {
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

    test('the repro: failing i1 falls back to i7 and returns its bytes',
        () async {
      scraper.testClient = clientFor({
        'i1.mangakatana.com': 503,
        'i7.mangakatana.com': 200,
        'i6.mangakatana.com': 200,
      });
      final bytes = await scraper.fetchNetworkForTest(_katanaPage0);
      expect(bytes, Uint8List.fromList([1, 2, 3, 4]));
      // 3 retries on i1, then exactly one attempt on i7 (i6 never
      // needed — the first alternate healed it).
      expect(seenHosts, [
        'i1.mangakatana.com',
        'i1.mangakatana.com',
        'i1.mangakatana.com',
        'i7.mangakatana.com',
      ]);
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('connection error on i1 falls back to i7', () async {
      scraper.testClient = clientFor({
        'i1.mangakatana.com': 'throw',
        'i7.mangakatana.com': 200,
      });
      final bytes = await scraper.fetchNetworkForTest(_katanaPage0);
      expect(bytes, Uint8List.fromList([1, 2, 3, 4]));
      expect(seenHosts, contains('i7.mangakatana.com'));
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('404 on the first alternate moves to the second alternate',
        () async {
      scraper.testClient = clientFor({
        'i1.mangakatana.com': 503,
        'i7.mangakatana.com': 404,
        'i6.mangakatana.com': 200,
      });
      final bytes = await scraper.fetchNetworkForTest(_katanaPage0);
      expect(bytes, Uint8List.fromList([1, 2, 3, 4]));
      expect(seenHosts.last, 'i6.mangakatana.com');
      expect(seenHosts, contains('i7.mangakatana.com'));
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('all three Katana hosts failing throws (last error is i6)',
        () async {
      scraper.testClient = clientFor({
        'i1.mangakatana.com': 503,
        'i7.mangakatana.com': 502,
        'i6.mangakatana.com': 500,
      });
      await expectLater(
        scraper.fetchNetworkForTest(_katanaPage0),
        throwsA(predicate((e) =>
            e is HttpException && e.message.contains('i6.mangakatana'))),
      );
      expect(seenHosts.last, 'i6.mangakatana.com');
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('404 on i1 never triggers the fallback', () async {
      scraper.testClient = clientFor({
        'i1.mangakatana.com': 404,
        'i7.mangakatana.com': 200,
      });
      await expectLater(
        scraper.fetchNetworkForTest(_katanaPage0),
        throwsA(isA<HttpException>()),
      );
      expect(seenHosts, ['i1.mangakatana.com'],
          reason: 'a 404 means the image does not exist — no i7 attempt');
    });
  });
}
