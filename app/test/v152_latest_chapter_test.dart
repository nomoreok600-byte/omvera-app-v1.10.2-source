/// v1.5.2 sequenced item 1 — catalog latest-chapter pipeline.
///
/// The named homepage issue, second half (Agent A fixed the Home-owned
/// half in v152_home_test.dart): `CatalogService._merge` built every
/// listing Manga WITHOUT `latestChapter`, and `ListItem` carried no
/// chapter field, so `MangaCard` always fell back to the status text
/// and the Home hero `Ch. N` chip never rendered. Agent A's scratch
/// test proved it: `catalog.recent()` -> `latestChapter == null`.
///
/// The fix: `ListItem.latestChapter` (common.dart), filled by
/// `parseListItems` from the card body ONLY where the shape is
/// verified — Katana /latest rows link `/cNNN` chapter URLs (and show
/// "Update chapter N"; live 2026-11-11: "Update chapter 140",
/// "Update chapter 65.1, 65.2") and Manganato cards show "Chapter N"
/// right after the title (live 2026-11-11: "Chapter 195",
/// "Chapter 7.1", "Chapter 100.5: S3 announcement") — and carried
/// through `_merge` via `makeManga` (which already accepted it).
/// Other sources publish nothing verifiable there, so they stay null
/// and their cards keep showing the status text.
///
/// Fail-on-old proof: revert the lib changes (common.dart ListItem /
/// parseListItems + catalog.dart _merge) and every test below fails —
/// Katana/Manganato items parse with latestChapter null, and
/// catalog.recent() returns null. Run with:
///   TMPDIR=~/workspace/.tmp-flutter-seq flutter test test/v152_latest_chapter_test.dart
import 'package:flutter_test/flutter_test.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/sources/common.dart';

/// Katana /latest in the live shape: cover anchor, title anchor,
/// "Update chapter N" text, then one chapter link per new chapter
/// (ascending — the latest is the HIGHEST, not the first).
const _katanaLatest = '''
<div class="list">
  <div class="item">
    <a href="https://mangakatana.com/manga/isekai-izakaya-nobu"><img lazy-src="https://mangakatana.com/imgs/cover/aaa.jpg" alt="[Cover]"/></a>
    <a href="https://mangakatana.com/manga/isekai-izakaya-nobu">Isekai Izakaya "Nobu"</a>
    <span>Update chapter 140</span>
    <a href="https://mangakatana.com/manga/isekai-izakaya-nobu/c139">Chapter 139</a>
    <a href="https://mangakatana.com/manga/isekai-izakaya-nobu/c140">Chapter 140</a>
    <p>Imagine there is a bar with many weird kind of food and drink.</p>
  </div>
  <div class="item">
    <a href="https://mangakatana.com/manga/rooster-fighter"><img lazy-src="https://mangakatana.com/imgs/cover/bbb.jpg" alt="[Cover]"/></a>
    <a href="https://mangakatana.com/manga/rooster-fighter">Rooster Fighter</a>
    <span>Update chapter 65.1, 65.2</span>
    <a href="https://mangakatana.com/manga/rooster-fighter/c65.1">Chapter 65.1</a>
    <a href="https://mangakatana.com/manga/rooster-fighter/c65.2">Chapter 65.2</a>
    <p>A rooster stands up to face against the threat.</p>
  </div>
  <div class="item">
    <a href="https://mangakatana.com/manga/quiet-title"><img lazy-src="https://mangakatana.com/imgs/cover/ccc.jpg" alt="[Cover]"/></a>
    <a href="https://mangakatana.com/manga/quiet-title">Quiet Title</a>
    <p>No chapter links on this card at all.</p>
  </div>
</div>
''';

/// Manganato genre/latest listing in the live shape: cover, title,
/// then the latest-chapter link ("Chapter N"), then views + synopsis.
const _manganatoLatest = '''
<div class="content-genres-item">
  <a href="https://www.manganato.gg/manga/oblivion-battery"><img src="https://img-r2.2xstorage.com/thumb/oblivion-battery.webp"></a>
  <div class="genres-item-info">
    <a href="https://www.manganato.gg/manga/oblivion-battery">Oblivion Battery</a>
    <a href="https://www.manganato.gg/manga/oblivion-battery/chapter-195">Chapter 195</a>
    <span>762</span>
    <p>The monster battery duo turns up at an ordinary public school.</p>
  </div>
</div>
<div class="content-genres-item">
  <a href="https://www.manganato.gg/manga/doctor-resignation"><img src="https://storage4.waitst.com/thumb/doctor-resignation.webp"></a>
  <div class="genres-item-info">
    <a href="https://www.manganato.gg/manga/doctor-resignation">Doctor Resignation</a>
    <a href="https://www.manganato.gg/manga/doctor-resignation/chapter-116">Chapter 116</a>
    <span>869163</span>
    <p>When the duke died, the land fell to the rebels. A new chapter of this epic begins!</p>
  </div>
</div>
''';

/// A card in a shape no source verifies a chapter for: no chapter
/// link, no "Chapter N" text — latestChapter must stay null, never a
/// guess (e.g. never a number lifted from the synopsis or the URL).
const _noChapterCard = '''
<div class="item">
  <a href="https://manhuahot.com/manga/some-title/"><img src="https://manhuahot.com/cover.jpg"></a>
  <a href="https://manhuahot.com/manga/some-title/">Some Title</a>
  <p>A story in 3 parts, first published 2021.</p>
</div>
''';

final _katanaPath = RegExp(r'^/manga/[^/]+$');
final _manganatoPath = RegExp(r'^/manga/[A-Za-z0-9-]+$');
final _manhuahotPath = RegExp(r'^/manga/[A-Za-z0-9-]+/$');

/// Minimal SourceClient fake: latest() returns scripted ListItems.
class _ChapterSource implements SourceClient {
  _ChapterSource(this.key, this.origin, this.isAdult, this.items);

  @override
  final String key;
  @override
  final String origin;
  @override
  final bool isAdult;
  @override
  String get defaultType => 'Manga';

  final List<ListItem> items;

  @override
  Future<List<ListItem>> latest({int page = 1}) async =>
      page == 1 ? items : const [];

  @override
  Future<List<ListItem>> popular() async => items;

  @override
  Future<List<ListItem>> completed({int page = 1}) async => items;

  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async => items;

  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async =>
      items;

  @override
  Future<List<Genre>> genreList() async => const [];

  @override
  Future<MangaDetail> detail(String detailUrl) async => MangaDetail(
        manga: makeManga(source: key, sourceUrl: detailUrl, title: 'Detail'),
        genres: const [],
        chapters: const [],
        author: '',
        synopsis: '',
        ratingCount: 0,
      );

  @override
  Future<List<String>> chapterPages(
          String chapterUrl, String mangaUrl) async =>
      [];
}

void main() {
  group('parseListItems — latest chapter (v1.5.2 item 1)', () {
    test('Katana /latest: chapter links give the HIGHEST number', () {
      final items = parseListItems(
          _katanaLatest, 'https://mangakatana.com', _katanaPath);
      expect(items.map((i) => i.title).toList(), [
        'Isekai Izakaya "Nobu"',
        'Rooster Fighter',
        'Quiet Title',
      ]);
      // 140 beats 139 even though 139's link comes first in the row.
      expect(items[0].latestChapter, '140',
          reason: 'the latest chapter is the highest /cNNN link');
      // "65.1, 65.2" — the latest is 65.2, not the first-listed 65.1.
      expect(items[1].latestChapter, '65.2',
          reason: 'a multi-chapter row lists ascending; take the max');
    });

    test('Katana /latest: "Update chapter N" text alone also works', () {
      const html = '''
<div class="item">
  <a href="https://mangakatana.com/manga/solo-text"><img src="https://mangakatana.com/imgs/cover/ddd.jpg"></a>
  <a href="https://mangakatana.com/manga/solo-text">Solo Text</a>
  <span>Update chapter 134, 135</span>
  <p>One day, suddenly, an angel came descending.</p>
</div>
''';
      final items =
          parseListItems(html, 'https://mangakatana.com', _katanaPath);
      expect(items, hasLength(1));
      expect(items.single.latestChapter, '135',
          reason: '"Update chapter 134, 135" means the latest is 135');
    });

    test('Katana /latest: a card with no chapter info stays null', () {
      final items = parseListItems(
          _katanaLatest, 'https://mangakatana.com', _katanaPath);
      expect(items[2].latestChapter, isNull,
          reason: 'no chapter link, no "Update chapter" text -> null, '
              'and the card keeps showing the status text');
    });

    test('Katana /latest: a card never inherits the NEXT card chapter',
        () {
      // Compact rows: the first card's latest is 48, the next
      // card's is 300. Without the next-card window cap the first
      // card would show the neighbour's higher number.
      const html = '''
<div class="item"><a href="https://mangakatana.com/manga/first-one"><img src="https://mangakatana.com/imgs/cover/e1.jpg"></a><a href="https://mangakatana.com/manga/first-one">First One</a><span>Update chapter 48</span><a href="https://mangakatana.com/manga/first-one/c48">Chapter 48</a></div>
<div class="item"><a href="https://mangakatana.com/manga/second-one"><img src="https://mangakatana.com/imgs/cover/e2.jpg"></a><a href="https://mangakatana.com/manga/second-one">Second One</a><span>Update chapter 300</span><a href="https://mangakatana.com/manga/second-one/c300">Chapter 300</a></div>
''';
      final items =
          parseListItems(html, 'https://mangakatana.com', _katanaPath);
      expect(items.map((i) => i.latestChapter).toList(), ['48', '300']);
    });

    test('Manganato: "Chapter N" text right after the title', () {
      final items = parseListItems(
          _manganatoLatest, 'https://www.manganato.gg', _manganatoPath);
      expect(items.map((i) => i.title).toList(),
          ['Oblivion Battery', 'Doctor Resignation']);
      expect(items[0].latestChapter, '195');
      expect(items[1].latestChapter, '116',
          reason: 'the synopsis phrase "A new chapter of this epic" '
              'must not win over the chapter link — the link comes first');
    });

    test('Manganato: dotted chapter numbers are kept ("7.1", "100.5")',
        () {
      const html = '''
<div class="content-genres-item">
  <a href="https://www.manganato.gg/manga/dotted-one">Dotted One</a>
  <a href="https://www.manganato.gg/manga/dotted-one/chapter-7-1">Chapter 7.1</a>
</div>
<div class="content-genres-item">
  <a href="https://www.manganato.gg/manga/dotted-two">Dotted Two</a>
  <a href="https://www.manganato.gg/manga/dotted-two/chapter-100-5">Chapter 100.5: S3 announcement</a>
</div>
''';
      final items = parseListItems(
          html, 'https://www.manganato.gg', _manganatoPath);
      expect(items.map((i) => i.latestChapter).toList(), ['7.1', '100.5']);
    });

    test('unverified shape: no chapter anywhere stays null', () {
      final items = parseListItems(
          _noChapterCard, 'https://manhuahot.com', _manhuahotPath);
      expect(items, hasLength(1));
      expect(items.single.latestChapter, isNull,
          reason: 'a "3 parts" synopsis and a 2021 date are not a '
              'chapter number — never guess');
    });

    test('markCompleted carries the latest chapter through', () {
      final items = parseListItems(
          _manganatoLatest, 'https://www.manganato.gg', _manganatoPath);
      final completed = markCompleted(items);
      expect(completed.map((i) => i.latestChapter).toList(), ['195', '116']);
      expect(completed.map((i) => i.status).toSet(), {'Completed'});
    });
  });

  group('catalog — latest chapter reaches Manga (v1.5.2 item 1)', () {
    test('catalog.recent() returns items.first.latestChapter == 42', () async {
      // The exact regression Agent A proved by scratch test
      // (recent() -> latestChapter == null on the old tree).
      final katana = _ChapterSource(
        'katana',
        'https://mangakatana.com',
        false,
        [
          const ListItem(
            url: 'https://mangakatana.com/manga/forty-two',
            title: 'Forty Two',
            coverUrl: '',
            latestChapter: '42',
          ),
        ],
      );
      final catalog = CatalogService(
        safeSources: [katana],
        adultSources: const [],
      );
      final r = await catalog.recent();
      expect(r.items, hasLength(1));
      expect(r.items.first.latestChapter, '42');
      expect(r.items.first.title, 'Forty Two');
    });

    test('catalog.recent() keeps null when the listing publishes none',
        () async {
      final hot = _ChapterSource(
        'manhuahot',
        'https://manhuahot.com',
        false,
        [
          const ListItem(
            url: 'https://manhuahot.com/manga/no-chapter/',
            title: 'No Chapter',
            coverUrl: '',
          ),
        ],
      );
      final catalog = CatalogService(
        safeSources: [hot],
        adultSources: const [],
      );
      final r = await catalog.recent();
      expect(r.items, hasLength(1));
      expect(r.items.first.latestChapter, isNull,
          reason: 'null in means null out — the card falls back to '
              'the status text, exactly as before');
    });
  });
}
