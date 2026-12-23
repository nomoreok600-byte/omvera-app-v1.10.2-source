// Source fallback tests (v1.4.0, SMART SOURCE FALLBACK).
//
// A fake down source (throws on every call, pointed at an unreachable
// host) and a fake healthy source carrying the same normalized title.
// Verifies: the fallback serves the series from the healthy source,
// the mode boundary holds (a safe title never falls back to an adult
// source), and no source name appears in any user-facing string the
// fallback path produces. No network is used — the fakes never fetch.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/fx.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/sources/common.dart';

class FakeDownSource implements SourceClient {
  @override
  String get key => 'katana';
  @override
  String get origin => 'https://down-unreachable.invalid';
  @override
  bool get isAdult => false;
  @override
  String get defaultType => 'Manga';

  @override
  Future<List<ListItem>> latest({int page = 1}) async =>
      throw HttpException('HTTP 502 for $origin/latest', uri: Uri.parse(origin));
  @override
  Future<List<ListItem>> popular() async =>
      throw HttpException('HTTP 502 for $origin/', uri: Uri.parse(origin));
  @override
  Future<List<ListItem>> completed({int page = 1}) async =>
      throw HttpException('HTTP 502 for $origin/completed', uri: Uri.parse(origin));
  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async =>
      throw HttpException('HTTP 502 for $origin/search', uri: Uri.parse(origin));
  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async =>
      throw HttpException('HTTP 502 for $origin/genre', uri: Uri.parse(origin));
  @override
  Future<List<Genre>> genreList() async =>
      throw HttpException('HTTP 502 for $origin/genres', uri: Uri.parse(origin));
  @override
  Future<MangaDetail> detail(String detailUrl) async =>
      throw HttpException('HTTP 502 for $detailUrl', uri: Uri.parse(detailUrl));
  @override
  Future<List<String>> chapterPages(String chapterUrl, String mangaUrl) async =>
      throw HttpException('HTTP 502 for $chapterUrl', uri: Uri.parse(chapterUrl));
}

class FakeHealthySource implements SourceClient {
  int detailCalls = 0;
  int searchCalls = 0;
  int pagesCalls = 0;

  @override
  String get key => 'manganato';
  @override
  String get origin => 'https://healthy-fake.invalid';
  @override
  bool get isAdult => false;
  @override
  String get defaultType => 'Manga';

  @override
  Future<List<ListItem>> latest({int page = 1}) async => [
        ListItem(url: '$origin/manga/one-piece', title: 'One Piece'),
      ];
  @override
  Future<List<ListItem>> popular() async => latest();
  @override
  Future<List<ListItem>> completed({int page = 1}) async => [];
  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async {
    searchCalls += 1;
    // Exact normalized-title match for "One Piece" (any punctuation /
    // casing of it); anything else returns no match — never a fuzzy
    // guess that could open the wrong series.
    if (CatalogService.normalizeTitle(q) == 'one piece') {
      return [
        ListItem(url: '$origin/manga/one-piece', title: 'One Piece'),
      ];
    }
    return [];
  }

  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async =>
      [];
  @override
  Future<List<Genre>> genreList() async => [];
  @override
  Future<MangaDetail> detail(String detailUrl) async {
    detailCalls += 1;
    return MangaDetail(
      manga: makeManga(
        source: key,
        sourceUrl: detailUrl,
        title: 'One Piece',
        isAdult: false,
      ),
      genres: [],
      chapters: [
        Chapter(id: '$origin/manga/one-piece/chapter-1', mangaId: '', number: '1', title: 'Chapter 1'),
        Chapter(id: '$origin/manga/one-piece/chapter-2', mangaId: '', number: '2', title: 'Chapter 2'),
      ],
      author: 'Eiichiro Oda',
      synopsis: 'Pirates.',
      ratingCount: 0,
    );
  }

  @override
  Future<List<String>> chapterPages(String chapterUrl, String mangaUrl) async {
    pagesCalls += 1;
    return ['$origin/pages/1.jpg', '$origin/pages/2.jpg'];
  }
}

/// Same title, adult partition — must NEVER serve a safe-mode fallback.
class FakeAdultSource implements SourceClient {
  int detailCalls = 0;
  @override
  String get key => 'buddy';
  @override
  String get origin => 'https://adult-fake.invalid';
  @override
  bool get isAdult => true;
  @override
  String get defaultType => 'Manhwa';
  @override
  Future<List<ListItem>> latest({int page = 1}) async => [];
  @override
  Future<List<ListItem>> popular() async => [];
  @override
  Future<List<ListItem>> completed({int page = 1}) async => [];
  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async {
    if (CatalogService.normalizeTitle(q) == 'one piece') {
      return [ListItem(url: '$origin/manhwa/one-piece/', title: 'One Piece')];
    }
    return [];
  }

  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async => [];
  @override
  Future<List<Genre>> genreList() async => [];
  @override
  Future<MangaDetail> detail(String detailUrl) async {
    detailCalls += 1;
    return MangaDetail(
      manga: makeManga(
          source: key, sourceUrl: detailUrl, title: 'One Piece', isAdult: true),
      genres: [],
      chapters: [Chapter(id: '$origin/c1', mangaId: '', number: '1', title: 'Chapter 1')],
      author: '',
      synopsis: '',
      ratingCount: 0,
    );
  }

  @override
  Future<List<String>> chapterPages(String chapterUrl, String mangaUrl) async =>
      ['$origin/p1.jpg'];
}

Manga downManga() => Manga(
      id: 'katana--one-piece',
      slug: 'one-piece',
      title: 'One Piece',
      coverUrl: '',
      status: 'Ongoing',
      type: 'Manga',
      isAdult: false,
      source: 'katana',
      sourceUrl: 'https://down-unreachable.invalid/manga/one-piece',
    );

void main() {
  group('source health tracking', () {
    test('unhealthy after 3 failures in 10 min; success recovers', () {
      final catalog = CatalogService();
      expect(catalog.isSourceUnhealthy('katana'), isFalse);
      catalog.recordSourceFailure('katana');
      catalog.recordSourceFailure('katana');
      expect(catalog.isSourceUnhealthy('katana'), isFalse);
      catalog.recordSourceFailure('katana');
      expect(catalog.isSourceUnhealthy('katana'), isTrue);
      catalog.recordSourceSuccess('katana');
      expect(catalog.isSourceUnhealthy('katana'), isFalse);
    });

    test('health reports are throttled to one per source per 5 minutes', () async {
      var reports = 0;
      final catalog = CatalogService(
        healthReporter: (source, status, {installId}) async {
          reports += 1;
        },
      );
      for (var i = 0; i < 5; i++) {
        catalog.recordSourceFailure('katana');
      }
      // Let the fire-and-forget reports land.
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(reports, 1);
    });

    test('normalizeTitle collapses punctuation, case and spacing', () {
      expect(CatalogService.normalizeTitle('One-Piece!'), 'one piece');
      expect(CatalogService.normalizeTitle('  ONE   Piece '), 'one piece');
      expect(CatalogService.normalizeTitle('One Piece'), 'one piece');
    });
  });

  group('silent fallback', () {
    test('detail falls back to the healthy same-mode source', () async {
      final healthy = FakeHealthySource();
      final catalog = CatalogService(
        safeSources: [FakeDownSource(), healthy],
        adultSources: [FakeAdultSource()],
      );
      // Three consecutive failures make the primary unhealthy; the
      // next detail() then serves the fallback title.
      catalog.recordSourceFailure('katana');
      catalog.recordSourceFailure('katana');
      catalog.recordSourceFailure('katana');
      final detail = await catalog.detail(downManga());
      expect(detail.manga.title, 'One Piece');
      expect(detail.manga.isAdult, isFalse);
      expect(detail.chapters, hasLength(2));
      expect(healthy.detailCalls, 1);
    });

    test('detail throws (no fallback) while the primary is not yet unhealthy',
        () async {
      final healthy = FakeHealthySource();
      final catalog = CatalogService(
        safeSources: [FakeDownSource(), healthy],
        adultSources: [FakeAdultSource()],
      );
      // Only one failure: the source is not unhealthy yet, so no
      // fallback is attempted and the error surfaces (generic, via
      // userFacingError at the screen — see the test below).
      await expectLater(catalog.detail(downManga()), throwsA(anything));
      expect(healthy.detailCalls, 0);
      await expectLater(catalog.detail(downManga()), throwsA(anything));
      expect(healthy.detailCalls, 0);
      // The third failure makes the source unhealthy, so the fallback
      // is attempted on that same call and serves the title.
      final detail = await catalog.detail(downManga());
      expect(detail.manga.title, 'One Piece');
      expect(healthy.detailCalls, 1);
    });

    test('mode boundary: a safe title never falls back to an adult source',
        () async {
      final adult = FakeAdultSource();
      final catalog = CatalogService(
        safeSources: [FakeDownSource()],
        adultSources: [adult],
      );
      catalog.recordSourceFailure('katana');
      catalog.recordSourceFailure('katana');
      catalog.recordSourceFailure('katana');
      await expectLater(catalog.detail(downManga()), throwsA(anything));
      expect(adult.detailCalls, 0,
          reason: 'adult sources must never be consulted for a safe title');
    });

    test('no exact match, no fallback — never a fuzzy guess', () async {
      final healthy = FakeHealthySource();
      final catalog = CatalogService(
        safeSources: [FakeDownSource(), healthy],
        adultSources: [FakeAdultSource()],
      );
      catalog.recordSourceFailure('katana');
      catalog.recordSourceFailure('katana');
      catalog.recordSourceFailure('katana');
      final other = Manga(
        id: 'katana--unknown-title-xyz',
        slug: 'unknown-title-xyz',
        title: 'Some Title That Exists Nowhere',
        coverUrl: '',
        status: 'Ongoing',
        type: 'Manga',
        isAdult: false,
        source: 'katana',
        sourceUrl: 'https://down-unreachable.invalid/manga/unknown-title-xyz',
      );
      await expectLater(catalog.detail(other), throwsA(anything));
      expect(healthy.detailCalls, 0);
    });

    test('pages fall back to the same chapter number on the healthy source',
        () async {
      final healthy = FakeHealthySource();
      final catalog = CatalogService(
        safeSources: [FakeDownSource(), healthy],
        adultSources: [FakeAdultSource()],
      );
      catalog.recordSourceFailure('katana');
      catalog.recordSourceFailure('katana');
      catalog.recordSourceFailure('katana');
      final chapter = Chapter(
        id: 'https://down-unreachable.invalid/manga/one-piece/chapter-2',
        mangaId: 'katana--one-piece',
        number: '2',
        title: 'Chapter 2',
      );
      final pages = await catalog.pages(downManga(), chapter);
      expect(pages.pages, hasLength(2));
      expect(pages.pages.first.sourceUrl, contains('healthy-fake.invalid'));
      expect(healthy.pagesCalls, 1);
    });

    test('no source name appears in any user-facing string from the fallback path',
        () async {
      final healthy = FakeHealthySource();
      final catalog = CatalogService(
        safeSources: [FakeDownSource(), healthy],
        adultSources: [FakeAdultSource()],
      );
      // The raw failure (primary down, no fallback yet) names the
      // unreachable host — the sanitizer must suppress it entirely.
      Object? caught;
      try {
        await catalog.detail(downManga());
      } catch (e) {
        caught = e;
      }
      expect(caught, isNotNull);
      expect(userFacingError(caught!), isNull,
          reason: 'raw catalog errors embed a URL and must never be shown');
      // And the fallback-served detail itself carries no source name
      // in anything the user reads (title / chapter titles).
      catalog.recordSourceFailure('katana');
      catalog.recordSourceFailure('katana');
      final detail = await catalog.detail(downManga());
      expect(detail.manga.title, isNot(contains('katana')));
      expect(detail.manga.title, isNot(contains('manganato')));
      for (final c in detail.chapters) {
        expect(c.title, isNot(contains('katana')));
        expect(c.title, isNot(contains('manganato')));
      }
    });

    test('one bad source never kills a listing call (fail-skip rule)',
        () async {
      final healthy = FakeHealthySource();
      final catalog = CatalogService(
        safeSources: [FakeDownSource(), healthy],
        adultSources: [FakeAdultSource()],
      );
      final recent = await catalog.recent(limit: 6);
      expect(recent.items, isNotEmpty);
      expect(recent.items.every((m) => m.source == 'manganato'), isTrue);
    });
  });
}
