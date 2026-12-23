/// v1.4.8 regression tests (Agent B, Items 3 + 5 — pure logic).
///
/// Item 3 — hero cover URL: [heroCoverUrl] must return the largest
/// cover the catalog actually provides for a title. Verified live
/// 2026-11-10 (files downloaded + measured): ManhuaHot listing thumbs
/// are WordPress `-<w>x<h>` variants of a full-size original, and
/// HentaiFox listings serve `/thumb.jpg` while `/cover.jpg` in the
/// same dir is larger. Every other source's listing cover already IS
/// its largest file (Manganato thumb == og:image 280x400, Katana
/// detail == listing 230x361, MangaTown fmcdn ocover 200x286, Buddy
/// uploads cover 249x350) — those pass through unchanged.
///
/// Item 5 — reading statuses: canonical values are 'reading' /
/// 'plan' / 'complete' / 'dropped'; legacy spellings normalise
/// across; anything missing or unknown becomes 'reading' (existing
/// entries keep 'reading', new bookmarks default to 'reading').
/// Run with: flutter test test/hero_cover_test.dart
import 'package:flutter_test/flutter_test.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/sources/common.dart';

void main() {
  group('heroCoverUrl (Item 3)', () {
    test('ManhuaHot: strips the WordPress size suffix to the full original',
        () {
      expect(
        heroCoverUrl(
            'https://manhuahot.com/wp-content/uploads/2021/04/pic_001-175x238.jpg'),
        'https://manhuahot.com/wp-content/uploads/2021/04/pic_001.jpg',
      );
      expect(
        heroCoverUrl(
            'https://manhuahot.com/wp-content/uploads/2021/04/pic_001-110x150.jpg'),
        'https://manhuahot.com/wp-content/uploads/2021/04/pic_001.jpg',
      );
      expect(
        heroCoverUrl(
            'https://manhuahot.com/wp-content/uploads/2023/01/pic_001-350x476.jpg'),
        'https://manhuahot.com/wp-content/uploads/2023/01/pic_001.jpg',
      );
    });

    test('ManhuaHot: an already-full-size URL passes through', () {
      const full =
          'https://manhuahot.com/wp-content/uploads/2021/12/rabbit.jpg';
      expect(heroCoverUrl(full), full);
    });

    test('HentaiFox: thumb.jpg becomes cover.jpg in the same directory',
        () {
      expect(
        heroCoverUrl('https://i3.hentaifox.com/005/4224636/thumb.jpg'),
        'https://i3.hentaifox.com/005/4224636/cover.jpg',
      );
    });

    test('other sources pass through unchanged (listing IS the largest)',
        () {
      // Manganato thumb == og:image (280x400).
      const manganato =
          'https://img-r1.2xstorage.com/thumb/one-piece.webp';
      expect(heroCoverUrl(manganato), manganato);
      // Katana detail cover is the same file as the listing cover.
      const katana = 'https://mangakatana.com/imgs/cover/09c/1f/711ba.webp';
      expect(heroCoverUrl(katana), katana);
      // MangaTown fmcdn ocover; Buddy uploads cover.
      const mangatown =
          'http://fmcdn.mangahere.com/store/manga/10032/ocover.jpg';
      expect(heroCoverUrl(mangatown), mangatown);
      const buddy =
          'https://manhwabuddy.com/uploads/a-dangerous-deal-cover.jpg';
      expect(heroCoverUrl(buddy), buddy);
    });

    test('empty / unparseable URLs pass through untouched', () {
      expect(heroCoverUrl(''), '');
      expect(heroCoverUrl('not a url'), 'not a url');
    });
  });

  group('reading statuses (Item 5)', () {
    test('canonical values pass through', () {
      for (final s in ['reading', 'plan', 'complete', 'dropped']) {
        expect(normalizeReadingStatus(s), s);
      }
    });

    test('legacy spellings normalise across', () {
      expect(normalizeReadingStatus('completed'), 'complete');
      expect(normalizeReadingStatus('plan to read'), 'plan');
      expect(normalizeReadingStatus('Plan To Read'), 'plan');
    });

    test('missing / unknown values become reading', () {
      expect(normalizeReadingStatus(null), 'reading');
      expect(normalizeReadingStatus(''), 'reading');
      expect(normalizeReadingStatus('whatever'), 'reading');
    });

    test('labels are the user-facing words', () {
      expect(readingStatusLabel('reading'), 'Reading');
      expect(readingStatusLabel('plan'), 'Plan to Read');
      expect(readingStatusLabel('complete'), 'Complete');
      expect(readingStatusLabel('dropped'), 'Dropped');
    });

    test('LibraryEntry.fromJson normalises the status', () {
      Map<String, dynamic> entryJson(String? status) => {
            'id': '1',
            'status': status,
            'manga': {
              'id': 'katana--one-piece',
              'title': 'One Piece',
              'cover_url': '',
            },
          };
      expect(LibraryEntry.fromJson(entryJson('completed')).status, 'complete');
      expect(LibraryEntry.fromJson(entryJson('plan')).status, 'plan');
      // No status on the row: existing entries keep 'reading'
      // (the old code defaulted these to 'plan').
      expect(LibraryEntry.fromJson(entryJson(null)).status, 'reading');
      expect(
          LibraryEntry.fromJson(<String, dynamic>{
            'id': '1',
            'manga': <String, dynamic>{}
          }).status,
          'reading');
    });
  });
}
