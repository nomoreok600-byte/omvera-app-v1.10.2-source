// Unit tests (no network) for the v1.3.2 adult-gallery deep-link fix:
//
// Manga built from a library/history entry derives its source from the
// manga key (`source--slug`), so CatalogService rebuilds the gallery
// detail URL directly instead of resolving by exact title search —
// exact title search cannot match nhentai English titles, so those
// bookmarks would never open.
//
// The LIVE open cannot be verified from this VM (nhentai 403s
// datacenter IPs); it is a phone-check item. These tests verify the
// URL construction and the source derivation the live open depends on.
import 'package:flutter_test/flutter_test.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/models.dart';

void main() {
  group('sourceKeyFromMangaId', () {
    test('derives all eight source keys', () {
      expect(sourceKeyFromMangaId('katana--one-piece.49'), 'katana');
      expect(sourceKeyFromMangaId('buddy--one-piece'), 'buddy');
      expect(
        sourceKeyFromMangaId('manganato--the-lazy-aristocrat'),
        'manganato',
      );
      expect(
        sourceKeyFromMangaId('manhuahot--see-you-my-king-15'),
        'manhuahot',
      );
      expect(
        sourceKeyFromMangaId('mangatown--absolute_sword_sense'),
        'mangatown',
      );
      expect(sourceKeyFromMangaId('nhentai-to--g-692654'), 'nhentai-to');
      expect(sourceKeyFromMangaId('hentaifox--g-176230'), 'hentaifox');
      expect(
        sourceKeyFromMangaId('hentaidb--don-t-make-a-sound-n694973'),
        'hentaidb',
      );
    });

    test('rejects legacy numeric ids and unknown prefixes', () {
      expect(sourceKeyFromMangaId('12345'), '');
      expect(sourceKeyFromMangaId(''), '');
      expect(sourceKeyFromMangaId('unknown--foo'), '');
      expect(sourceKeyFromMangaId('--g-1'), '');
      expect(sourceKeyFromMangaId('katana-one-piece'), '');
    });
  });

  group('Manga.fromJson', () {
    test('derives source from the id when the payload has none', () {
      final manga = Manga.fromJson({
        'id': 'hentaidb--don-t-make-a-sound-n694973',
        'slug': 'don-t-make-a-sound-n694973',
        'title': 'Test',
        'is_18_plus': true,
      });
      expect(manga.source, 'hentaidb');
    });

    test('keeps an explicit source when present', () {
      final manga = Manga.fromJson({
        'id': 'buddy--one-piece',
        'slug': 'one-piece',
        'title': 'One Piece',
        'source': 'buddy',
        'is_18_plus': true,
      });
      expect(manga.source, 'buddy');
    });
  });

  group('LibraryEntry.fromJson', () {
    test('derives source from the manga key (no source field)', () {
      final entry = LibraryEntry.fromJson({
        'id': '7',
        'status': 'reading',
        'manga': {
          'id': 'nhentai-to--g-692654',
          'slug': 'g-692654',
          'title': 'Test Gallery',
          'cover_url': '',
          'status': '',
          'type': '',
          'is_18_plus': true,
        },
      });
      expect(entry.manga.source, 'nhentai-to');
      expect(entry.manga.slug, 'g-692654');
      expect(entry.manga.isAdult, isTrue);
    });

    test('derives buddy source for a buddy bookmark', () {
      final entry = LibraryEntry.fromJson({
        'id': '9',
        'status': 'plan',
        'manga': {
          'id': 'buddy--one-piece',
          'slug': 'one-piece',
          'title': 'One Piece',
          'cover_url': '',
          'status': '',
          'type': 'Manhwa',
          'is_18_plus': true,
        },
      });
      expect(entry.manga.source, 'buddy');
      expect(entry.manga.isAdult, isTrue);
    });
  });

  group('CatalogService.adultDetailUrlFor', () {
    Manga manga({
      required String id,
      String slug = '',
      String source = '',
    }) =>
        Manga(
          id: id,
          slug: slug,
          title: 'Test',
          coverUrl: '',
          status: '',
          type: '',
          isAdult: true,
          source: source,
        );

    test('rebuilds gallery URLs from the key alone (no source set)', () {
      expect(
        CatalogService.adultDetailUrlFor(
          manga(id: 'nhentai-to--g-692654'),
        ),
        'https://nhentai.to/g/692654/',
      );
      expect(
        CatalogService.adultDetailUrlFor(
          manga(id: 'hentaifox--g-176230'),
        ),
        'https://hentaifox.com/gallery/176230/',
      );
      expect(
        CatalogService.adultDetailUrlFor(
          manga(
            id: 'hentaidb--don-t-make-a-sound-n694973',
            slug: 'don-t-make-a-sound-n694973',
          ),
        ),
        'https://hentaidb.xyz/comics/don-t-make-a-sound-n694973',
      );
    });

    test('works when the source is set explicitly too', () {
      expect(
        CatalogService.adultDetailUrlFor(
          manga(id: 'nhentai-to--g-692654', source: 'nhentai-to'),
        ),
        'https://nhentai.to/g/692654/',
      );
    });

    test('returns null for safe sources and unusable gallery slugs', () {
      expect(
        CatalogService.adultDetailUrlFor(manga(id: 'katana--one-piece.49')),
        isNull,
      );
      expect(
        CatalogService.adultDetailUrlFor(manga(id: 'nhentai-to--g-692654', slug: 'not-a-gallery')),
        isNull,
      );
      expect(
        CatalogService.adultDetailUrlFor(manga(id: '12345')),
        isNull,
      );
      expect(
        CatalogService.adultDetailUrlFor(manga(id: '')),
        isNull,
      );
    });

    test('rebuilds buddy detail URLs as /manhwa/<slug> (v1.5.0, item 5)',
        () {
      // Buddy history entries carry no sourceUrl and the source's
      // title search cannot match the long stored title, so the
      // detail URL is rebuilt from the slug instead. /manhwa/
      // covers this title and the large majority of Buddy titles;
      // the title search remains the fallback if it 404s.
      expect(
        CatalogService.adultDetailUrlFor(manga(id: 'buddy--one-piece')),
        'https://manhwabuddy.com/manhwa/one-piece',
      );
      expect(
        CatalogService.adultDetailUrlFor(
            manga(id: 'buddy--harem-king', slug: 'harem-king')),
        'https://manhwabuddy.com/manhwa/harem-king',
      );
    });
  });
}
