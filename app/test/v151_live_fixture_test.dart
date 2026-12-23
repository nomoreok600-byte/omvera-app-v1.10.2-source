// v1.5.1 — LIVE fixture fetch (plain test, NO widgets).
//
// Widget tests cannot do live network: TestWidgetsFlutterBinding
// mocks dart:io HttpClient to return 400 for every request. So the
// live adult-genre data for the visual proof is fetched HERE, in a
// plain vm test with real HTTP, and written to
// test/fixtures/v151_anal_live.json. The widget render test
// (v151_visual_proof_test.dart) then serves those REAL titles
// through stub sources + the REAL catalog merge, so the golden
// shows real Anal titles from real sources.
//
// What it records (genre 'anal'):
//   - per-source browseGenre page 1 + page 2 items (nhentai-to,
//     hentaifox); hentaidb 403s, buddy has no such genre (404) —
//     both recorded, not fatal.
//   - the merged browsePage() result: count, hasMore, partial,
//     failedSources, per-source counts.
// Run with: flutter test test/v151_live_fixture_test.dart
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/sources/buddy.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/sources/hentaidb.dart';
import 'package:xcomix/sources/hentaifox.dart';
import 'package:xcomix/sources/nhentai.dart';

void main() {
  test('fetch live Anal listings + write visual-proof fixture', () async {
    final fox = HentaifoxSource();
    final nhentai = NhentaiSource();
    final hentaidb = HentaidbSource();
    final buddy = BuddySource();

    final sourcesJson = <String, dynamic>{};
    for (final s in <SourceClient>[nhentai, fox]) {
      final pages = <String, dynamic>{};
      for (final page in [1, 2]) {
        try {
          final items = await s.browseGenre('anal', page: page);
          pages['page$page'] = [
            for (final it in items)
              {
                'title': it.title,
                'url': it.url,
                'coverUrl': it.coverUrl,
                'status': it.status,
              },
          ];
          // ignore: avoid_print
          print('FIXTURE anal ${s.key} page $page: ${items.length} items');
        } catch (e) {
          pages['page$page'] = {'error': '$e'};
          // ignore: avoid_print
          print('FIXTURE anal ${s.key} page $page: FAILED ($e)');
        }
      }
      sourcesJson[s.key] = pages;
    }
    // hentaidb + buddy: record the live failure mode (403 / 404).
    for (final s in <SourceClient>[hentaidb, buddy]) {
      try {
        final items = await s.browseGenre('anal', page: 1);
        sourcesJson[s.key] = {
          'page1': [
            for (final it in items)
              {
                'title': it.title,
                'url': it.url,
                'coverUrl': it.coverUrl,
                'status': it.status,
              },
          ],
        };
        // ignore: avoid_print
        print('FIXTURE anal ${s.key} page 1: ${items.length} items');
      } catch (e) {
        sourcesJson[s.key] = {
          'page1': {'error': '$e'},
        };
        // ignore: avoid_print
        print('FIXTURE anal ${s.key} page 1: FAILED ($e)');
      }
    }
    // Merged result through the REAL catalog (the same call the
    // screen makes): full page + multi-source + hasMore + partial.
    final catalog = CatalogService();
    final merged = await catalog.browsePage(
      page: 0,
      limit: 48,
      genre: 'anal',
      adult: true,
      adultOnly: true,
    );
    final bySource = <String, int>{};
    for (final m in merged.items) {
      bySource[m.source] = (bySource[m.source] ?? 0) + 1;
    }
    // ignore: avoid_print
    print('FIXTURE merged anal: ${merged.items.length} items, '
        'bySource=$bySource, hasMore=${merged.hasMore}, '
        'partial=${merged.partial}, failed=${merged.failedSources}');
    expect(merged.items.length, 48,
        reason: 'live merged Anal page must be full (48)');
    expect(bySource.length, greaterThanOrEqualTo(2),
        reason: 'live merged Anal page must mix >= 2 sources');
    expect(merged.hasMore, isTrue);

    final fixture = {
      'genre': 'anal',
      'fetched_at': DateTime.now().toUtc().toIso8601String(),
      'sources': sourcesJson,
      'merged': {
        'count': merged.items.length,
        'hasMore': merged.hasMore,
        'partial': merged.partial,
        'failedSources': merged.failedSources,
        'bySource': bySource,
      },
    };
    final file = File('test/fixtures/v151_anal_live.json');
    await file.parent.create(recursive: true);
    await file.writeAsString(
        const JsonEncoder.withIndent('  ').convert(fixture));
    // ignore: avoid_print
    print('FIXTURE written: ${file.path} '
        '(${(await file.length())} bytes)');
  }, timeout: const Timeout(Duration(minutes: 8)));
}
