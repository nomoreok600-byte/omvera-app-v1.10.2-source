/// Regression test for the Browse tab (v1.4.1): the Browse fetch path
/// must return titles in safe mode. Probed 2026-11-08: the fetch path
/// itself returns 48 titles in ~2.6s from the VM; the user-visible bug
/// was the screen state (empty state shown while genres loaded, titles
/// coupled to the genre fetch) — fixed in browse.dart. Run with:
///   flutter test test/browse_regression_test.dart
import 'package:flutter_test/flutter_test.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/sources/katana.dart';
import 'package:xcomix/sources/manganato.dart';
import 'package:xcomix/sources/mangatown.dart';
import 'package:xcomix/sources/manhuahot.dart';

void main() {
  test('browse fetch path in safe mode', () async {
    final sources = [
      KatanaSource(),
      ManganatoSource(),
      ManhuahotSource(),
      MangatownSource(),
    ];
    for (final s in sources) {
      final sw = Stopwatch()..start();
      try {
        final genres = await s.genreList();
        // ignore: avoid_print
        print('GENRES ${s.key}: ${genres.length} in ${sw.elapsed}');
      } catch (e) {
        // ignore: avoid_print
        print('GENRES ${s.key}: FAILED in ${sw.elapsed}: $e');
      }
      sw.reset();
      try {
        final latest = await s.latest(page: 1);
        // ignore: avoid_print
        print(
            'LATEST ${s.key}: ${latest.length} in ${sw.elapsed} (first: ${latest.isNotEmpty ? latest.first.title : '-'})');
      } catch (e) {
        // ignore: avoid_print
        print('LATEST ${s.key}: FAILED in ${sw.elapsed}: $e');
      }
    }

    final catalog = CatalogService();
    var sw = Stopwatch()..start();
    try {
      final genres = await catalog.genres(adult: false);
      // ignore: avoid_print
      print('CATALOG genres(safe): ${genres.length} in ${sw.elapsed}');
    } catch (e) {
      // ignore: avoid_print
      print('CATALOG genres(safe): FAILED in ${sw.elapsed}: $e');
    }
    sw = Stopwatch()..start();
    final r = await catalog.browse(
        page: 0, limit: 48, adult: false, adultOnly: false, order: null);
    // ignore: avoid_print
    print(
        'CATALOG browse(safe, Latest): ${r.items.length} in ${sw.elapsed}');
    expect(r.items, isNotEmpty,
        reason: 'Browse in safe mode must return titles');
  }, timeout: const Timeout(Duration(minutes: 6)));
}
