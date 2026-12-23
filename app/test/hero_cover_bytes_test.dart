/// Live hero-cover check (Agent B, Item 3) — plain `test`, NO widget
/// tests in this file on purpose: the widget-test binding mocks every
/// HttpClient to return 400, so real network only works here.
///
/// Verifies the two cover URLs the hero actually loads still serve
/// real bytes from the live hosts, and the ManhuaHot upgrade is
/// genuinely the big file (720px) rather than the 175px listing
/// thumb. If a host changes its cover scheme, this fails first —
/// before the golden in test/hero_slider_test.dart goes stale.
///
/// Run with: flutter test test/hero_cover_bytes_test.dart
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:xcomix/image_scraper.dart';
import 'package:xcomix/sources/common.dart';

void main() {
  test('hero cover bytes load from the live hosts', () async {
    final urls = [
      heroCoverUrl(
          'https://manhuahot.com/wp-content/uploads/2021/04/pic_001-175x238.jpg'),
      'https://img-r1.2xstorage.com/thumb/one-piece.webp',
    ];
    for (final url in urls) {
      // fetchNetworkForTest: the raw network fetch, no disk cache —
      // fetchImage would call getTemporaryDirectory, which needs a
      // Flutter binding (and the widget-test binding mocks HttpClient
      // to 400, so this check must stay a plain `test`).
      final bytes =
          await ImageScraper.instance.fetchNetworkForTest(url);
      expect(bytes.isNotEmpty, isTrue, reason: 'bytes load for $url');
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      // ignore: avoid_print
      print('HERO BYTES $url -> ${frame.image.width}x${frame.image.height}');
      expect(frame.image.width, greaterThanOrEqualTo(200));
    }
    // The ManhuaHot upgrade must actually be the big file.
    final big =
        await ImageScraper.instance.fetchNetworkForTest(urls.first);
    final codec = await ui.instantiateImageCodec(big);
    final frame = await codec.getNextFrame();
    expect(frame.image.width, greaterThanOrEqualTo(700),
        reason: 'ManhuaHot full original is ~720px wide, not a 175px thumb');
  }, timeout: const Timeout(Duration(minutes: 3)));
}
