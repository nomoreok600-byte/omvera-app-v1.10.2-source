// Smoke tests for the direct-source fetchers (CatalogService).
//
// These hit the LIVE source sites, so they need network and can be
// slow/flaky per site (bot walls, rate limits). Each test is per-source
// and independent: a failure in one source must not hide the others.
// Run with: flutter test test/catalog_smoke_test.dart
//
// Known live quirks (probed 2026-11-08 from this VM):
// - manganato /search/story/ is Cloudflare-challenged from datacenter
//   IPs; its search test may fail here but work from a phone.
// - manhuahot locks its NEWEST chapter behind a math captcha; the
//   pages test uses the OLDEST chapter (chap-1), which is open.
// - hentaidb is bot-flaky (200 once, then repeated 403s); its tests
//   may fail here but work from a phone (Cronet).
import 'package:flutter_test/flutter_test.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/models.dart';

void main() {
  const timeout = Timeout(Duration(minutes: 6));
  late CatalogService catalog;

  setUp(() {
    catalog = CatalogService();
  });

  Manga mangaFor(String source, String sourceUrl, String title) => Manga(
        id: '$source--test',
        slug: 'test',
        title: title,
        coverUrl: '',
        status: 'Ongoing',
        type: 'Manga',
        isAdult: false,
        source: source,
        sourceUrl: sourceUrl,
      );

  group('safe sources', () {
    test('katana: recent + search + detail + pages', () async {
      final recent = await catalog.recent(limit: 6);
      expect(recent.items, isNotEmpty);
      expect(
        recent.items.any((m) => m.source == 'katana'),
        isTrue,
        reason: 'recent should include katana items',
      );
      final search = await catalog.search('one piece', limit: 6);
      expect(
        search.items.any((m) => m.source == 'katana'),
        isTrue,
        reason: 'search "one piece" should find a katana item',
      );
      final detail = await catalog.detail(
        mangaFor(
          'katana',
          'https://mangakatana.com/manga/one-piece.49',
          'One Piece',
        ),
      );
      expect(detail.manga.title, contains('One Piece'));
      expect(detail.chapters, isNotEmpty);
      expect(detail.manga.coverUrl, isNotEmpty);
      final chapter = detail.chapters.last;
      final pages = await catalog.pages(detail.manga, chapter);
      expect(pages.pages, isNotEmpty);
      expect(pages.pages.first.sourceUrl, contains('mangakatana.com'));
    }, timeout: timeout);

    test('manganato: recent + detail (API chapters) + pages', () async {
      final recent = await catalog.recent(limit: 6);
      expect(
        recent.items.any((m) => m.source == 'manganato'),
        isTrue,
        reason: 'recent should include manganato items',
      );
      final detail = await catalog.detail(
        mangaFor(
          'manganato',
          'https://www.manganato.gg/manga/the-lazy-aristocrat',
          'The Lazy Aristocrat',
        ),
      );
      expect(detail.manga.title, contains('Lazy Aristocrat'));
      expect(detail.chapters, isNotEmpty);
      expect(detail.chapters.length, greaterThanOrEqualTo(10));
      final chapter = detail.chapters.last;
      final pages = await catalog.pages(detail.manga, chapter);
      expect(pages.pages, isNotEmpty);
      expect(pages.pages.first.sourceUrl, contains('2xstorage.com'));
    }, timeout: timeout);

    test('manhuahot: recent + detail + pages (oldest chapter)', () async {
      final recent = await catalog.recent(limit: 6);
      expect(
        recent.items.any((m) => m.source == 'manhuahot'),
        isTrue,
        reason: 'recent should include manhuahot items',
      );
      final detail = await catalog.detail(
        mangaFor(
          'manhuahot',
          'https://manhuahot.com/manga/see-you-my-king-15/',
          'See You My King',
        ),
      );
      expect(detail.manga.title, contains('See You My King'));
      expect(detail.chapters, isNotEmpty);
      // Newest chapters can be captcha-locked; oldest is open.
      final chapter = detail.chapters.first;
      final pages = await catalog.pages(detail.manga, chapter);
      expect(pages.pages, isNotEmpty);
    }, timeout: timeout);

    test('mangatown: recent + detail + pages', () async {
      final detail = await catalog.detail(
        mangaFor(
          'mangatown',
          'https://www.mangatown.com/manga/absolute_sword_sense/',
          'Absolute Sword Sense',
        ),
      );
      expect(detail.manga.title, contains('Absolute Sword Sense'));
      expect(detail.chapters, isNotEmpty);
      final chapter = detail.chapters.last;
      final pages = await catalog.pages(detail.manga, chapter);
      expect(pages.pages, isNotEmpty);
      expect(pages.pages.first.sourceUrl, contains('mangahere.org'));
    }, timeout: timeout);
  });

  group('adult sources', () {
    test('buddy: search + detail + pages (adult since v1.3.2)', () async {
      final search = await catalog.search('one piece', adult: true, limit: 6);
      expect(
        search.items.any((m) => m.source == 'buddy'),
        isTrue,
        reason: 'adult search "one piece" should find a buddy item',
      );
      expect(
        search.items.every((m) => m.isAdult),
        isTrue,
        reason: 'every adult-mode item must be flagged adult',
      );
      final detail = await catalog.detail(
        mangaFor(
            'buddy', 'https://manhwabuddy.com/manhwa/one-piece/', 'One Piece'),
      );
      expect(detail.manga.title, contains('One Piece'));
      expect(detail.manga.isAdult, isTrue);
      expect(detail.chapters, isNotEmpty);
      final chapter = detail.chapters.last;
      final pages = await catalog.pages(detail.manga, chapter);
      expect(pages.pages, isNotEmpty);
    }, timeout: timeout);

    test('nhentai: detail + pages', () async {
      final detail = await catalog.detail(
        mangaFor('nhentai-to', 'https://nhentai.to/g/692654/', 'Test'),
      );
      expect(detail.manga.title, isNotEmpty);
      expect(detail.manga.isAdult, isTrue);
      expect(detail.chapters, hasLength(1));
      final pages = await catalog.pages(detail.manga, detail.chapters.first);
      expect(pages.pages, isNotEmpty);
      expect(pages.pages.first.sourceUrl, contains('supercdn.site'));
    }, timeout: timeout);

    test('hentaifox: detail + pages', () async {
      final detail = await catalog.detail(
        mangaFor(
          'hentaifox',
          'https://hentaifox.com/gallery/176230/',
          'Test',
        ),
      );
      expect(detail.manga.title, isNotEmpty);
      expect(detail.manga.isAdult, isTrue);
      expect(detail.chapters, hasLength(1));
      final pages = await catalog.pages(detail.manga, detail.chapters.first);
      expect(pages.pages, isNotEmpty);
      expect(pages.pages.first.sourceUrl, contains('hentaifox'));
    }, timeout: timeout);

    test('hentaidb: detail + pages', () async {
      final detail = await catalog.detail(
        mangaFor(
          'hentaidb',
          'https://hentaidb.xyz/comics/don-t-make-a-sound-n694973',
          'Test',
        ),
      );
      expect(detail.manga.title, isNotEmpty);
      expect(detail.manga.isAdult, isTrue);
      expect(detail.chapters, hasLength(1));
      final pages = await catalog.pages(detail.manga, detail.chapters.first);
      expect(pages.pages, isNotEmpty);
      expect(pages.pages.first.sourceUrl, contains('/cm/n694973/'));
    }, timeout: timeout);
  });

  group('merged catalog', () {
    test('mode purity: buddy is adult-only (v1.3.2)', () async {
      final safeRecent = await catalog.recent(limit: 24);
      expect(
        safeRecent.items.any((m) => m.source == 'buddy'),
        isFalse,
        reason: 'safe recent must return zero buddy titles',
      );
      final safeSearch = await catalog.search('one piece', limit: 12);
      expect(
        safeSearch.items.any((m) => m.source == 'buddy'),
        isFalse,
        reason: 'safe search must return zero buddy titles',
      );
      expect(safeSearch.items.every((m) => !m.isAdult), isTrue);
      final adultRecent = await catalog.recent(adult: true, limit: 24);
      expect(
        adultRecent.items.any((m) => m.source == 'buddy'),
        isTrue,
        reason: 'adult recent should include buddy titles',
      );
      expect(adultRecent.items.every((m) => m.isAdult), isTrue);
      final adultPopular = await catalog.popular(adult: true, limit: 12);
      expect(
        adultPopular.any((m) => m.source == 'buddy'),
        isTrue,
        reason: 'adult popular should include buddy titles',
      );
    }, timeout: timeout);

    test('genres safe + adult partitions', () async {
      final safe = await catalog.genres();
      expect(safe, isNotEmpty);
      expect(safe.every((g) => g.partition == 'safe'), isTrue);
      final adult = await catalog.genres(adult: true);
      expect(adult.any((g) => g.partition == 'adult'), isTrue);
    }, timeout: timeout);

    test('popular returns items', () async {
      final popular = await catalog.popular(limit: 12);
      expect(popular, isNotEmpty);
      expect(popular.length, lessThanOrEqualTo(12));
    }, timeout: timeout);

    test('browse genre action returns items', () async {
      final result = await catalog.browse(genre: 'action', limit: 12);
      expect(result.items, isNotEmpty);
    }, timeout: timeout);

    test('random returns a manga', () async {
      final manga = await catalog.random();
      expect(manga.title, isNotEmpty);
      expect(manga.sourceUrl, isNotEmpty);
    }, timeout: timeout);
  });
}
