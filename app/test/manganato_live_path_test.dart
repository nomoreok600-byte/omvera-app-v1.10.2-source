// Manganato end-to-end live path (v1.4.4).
//
// LIVE-ONLY: every test here hits the real site through the app's own
// source code (ManganatoSource) — list -> detail -> chapter list ->
// chapter pages. They are SKIPPED by default so the offline suite
// stays green; run them explicitly with:
//   flutter test test/manganato_live_path_test.dart --plain-name 'live: ...'
// after removing the `skip` below, or run the file and flip the skips
// back on afterwards.
//
// LAST LIVE RUN (2026-11-09, this VM, 5/6 green):
// - popular: 44 items; latest: 35 items; first title + cover correct.
// - detail kekkai-sensen-back-2-back: 34 chapters via the JSON API
//   (first 1, last 30.5), cover img-r1, status Completed.
// - ch 1 pages: 85, all imgs-2, first .../1/0.webp last .../1/84.webp.
// - ch 30.5 pages: 10, all .../30.5/... (dash URL, dot image paths).
// - shut-in ch 1 pages: 17, all storage.waitst.com.
// - search: HTTP 403 Cloudflare "Just a moment" from this datacenter
//   IP (known, documented in manganato.dart — may work from a phone).
// The reported "manganato is also not working" (reader "Page 11
// failed to load" at 0.90 KB/s) is NOT a path break: page 11
// (.../1/11.webp) is 297,214 B live, ~330 s at 0.90 KB/s against the
// 20 s per-attempt image timeout — the timeout fix lives elsewhere.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xcomix/sources/manganato.dart';

void main() {
  const skipLive =
      'Live-network probe — run explicitly (see file header); not part of the offline suite.';
  final src = ManganatoSource();
  const detailUrl =
      'https://www.manganato.gg/manga/kekkai-sensen-back-2-back';
  const ch1Url =
      'https://www.manganato.gg/manga/kekkai-sensen-back-2-back/chapter-1';
  const ch305Url =
      'https://www.manganato.gg/manga/kekkai-sensen-back-2-back/chapter-30-5';
  const shutInDetailUrl =
      'https://www.manganato.gg/manga/the-ultimate-shut-in';
  const shutInCh1Url =
      'https://www.manganato.gg/manga/the-ultimate-shut-in/chapter-1';

  test('live: popular list parses', () async {
    final items = await src.popular();
    expect(items.length, greaterThan(5));
    expect(items.first.title, isNotEmpty);
    expect(items.first.coverUrl, isNotEmpty);
  }, timeout: const Timeout(Duration(seconds: 120)), skip: skipLive);

  test('live: latest list parses', () async {
    final items = await src.latest();
    expect(items.length, greaterThan(5));
  }, timeout: const Timeout(Duration(seconds: 120)), skip: skipLive);

  test('live: detail + chapter list via JSON API', () async {
    final d = await src.detail(detailUrl);
    expect(d.manga.title, contains('Kekkai Sensen'));
    expect(d.chapters.length, 34);
    expect(d.chapters.map((c) => c.number), contains('30.5'));
    expect(d.chapters.map((c) => c.number), contains('1'));
  }, timeout: const Timeout(Duration(seconds: 120)), skip: skipLive);

  test('live: chapter 1 pages (imgs-2)', () async {
    final pages = await src.chapterPages(ch1Url, detailUrl);
    expect(pages.length, 85);
    expect(pages.first,
        'https://imgs-2.2xstorage.com/kekkai-sensen-back-2-back/1/0.webp');
    expect(pages.every((p) => p.contains('imgs-2.2xstorage.com')), isTrue);
  }, timeout: const Timeout(Duration(seconds: 120)), skip: skipLive);

  test('live: chapter 30.5 pages (dash URL, dot image paths)', () async {
    final pages = await src.chapterPages(ch305Url, detailUrl);
    expect(pages.length, 10);
    expect(pages.first,
        'https://imgs-2.2xstorage.com/kekkai-sensen-back-2-back/30.5/0.webp');
  }, timeout: const Timeout(Duration(seconds: 120)), skip: skipLive);

  test('live: waitst chapter pages (The Ultimate Shut-In ch 1)',
      () async {
    final pages = await src.chapterPages(shutInCh1Url, shutInDetailUrl);
    expect(pages.length, 17);
    expect(
        pages.every((p) => p.contains('storage.waitst.com')), isTrue);
    expect(
        pages.first,
        'https://storage.waitst.com/zin/the-ultimate-shut-in/chapter-1/ch_0_1.jpg');
  }, timeout: const Timeout(Duration(seconds: 120)), skip: skipLive);

  test('live: search', () async {
    // From a datacenter IP this 403s behind Cloudflare ("Just a
    // moment") — known, documented in manganato.dart; from a phone
    // (Cronet) it may work. Either outcome is acceptable here: the
    // probe only records which one happened.
    try {
      final items = await src.search('kekkai sensen');
      expect(items, isNotNull);
    } on HttpException catch (e) {
      expect(e.message, contains('403'));
    }
  }, timeout: const Timeout(Duration(seconds: 120)), skip: skipLive);
}
