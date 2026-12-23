// v1.5.0, items 1-3 — genre-list pipeline regressions.
//
// What this verifies (fake catalogs — no live network):
// - (1) the same genre name from two sources (different slugs)
//   appears exactly once per partition; case/spelling variants
//   ('Sci-Fi'/'Sci-fi', 'VAMPIRE'/'Vampires', 'Shounen Ai' case
//   variants, 'Boys Love'/'Boy Love') collapse to one entry; the
//   most common display spelling wins; the list stays sorted.
// - (2) no type label (Manga, Manhua, Manhwa, Gallery, Webtoon,
//   Webtoons, Comic, Comics) appears in the genre list in either
//   mode.
// - (3) no adult genre name appears in the safe-mode genre list,
//   even when a safe source returns it with partition 'safe';
//   the same names DO appear in adult mode (the denylist is
//   safe-mode only); legitimate safe genres (Action, Romance,
//   Harem, Yaoi, Yuri) survive safe mode.
// - Widget: the rendered safe-mode filter sheet shows each real
//   genre exactly once and no adult genre / type label at all.
//
// Run with: flutter test test/v150_genre_list_test.dart
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/browse.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';
import 'package:xcomix/widgets.dart';

/// Fake source with a configurable genre list. [genres] are the
/// (name, slug) pairs it returns from genreList(); [partition] and
/// [adultFlag] are stamped on every returned Genre, mirroring how
/// the real sources stamp their own partition on every genre.
class _GenreSource implements SourceClient {
  final String _key;
  final List<(String, String)> genres;
  final String partition;
  final bool adultFlag;

  _GenreSource(
    this._key,
    this.genres, {
    this.partition = 'safe',
    this.adultFlag = false,
  });

  @override
  String get key => _key;
  @override
  String get origin => 'https://genre-fake-$_key.invalid';
  @override
  bool get isAdult => adultFlag;
  @override
  String get defaultType => 'Manga';

  @override
  Future<List<ListItem>> latest({int page = 1}) async => [
        ListItem(url: '$origin/manga/one', title: 'One'),
      ];
  @override
  Future<List<ListItem>> popular() async => latest();
  @override
  Future<List<ListItem>> completed({int page = 1}) async => [];
  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async => [];
  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async =>
      [];
  @override
  Future<List<Genre>> genreList() async => [
        for (final (name, slug) in genres)
          Genre(
            id: '$_key--$slug',
            name: name,
            slug: slug,
            partition: partition,
            isAdult: adultFlag,
          ),
      ];
  @override
  Future<MangaDetail> detail(String detailUrl) async => MangaDetail(
        manga: makeManga(source: key, sourceUrl: detailUrl, title: 'One'),
        genres: [],
        chapters: [],
        author: '',
        synopsis: '',
        ratingCount: 0,
      );
  @override
  Future<List<String>> chapterPages(String chapterUrl, String mangaUrl) async =>
      ['$origin/pages/1.jpg'];
}

List<String> _names(List<Genre> genres) => genres.map((g) => g.name).toList();

void main() {
  group('genres() dedup by name (item 1)', () {
    test('same name from two sources with different slugs appears once',
        () async {
      final catalog = CatalogService(
        safeSources: [
          _GenreSource('katana', [
            ('Action', 'action'),
            ('Adventure', 'adventure'),
            ('Romance', 'romance'),
          ]),
          _GenreSource('manganato', [
            ('Action', 'action-2'),
            ('Adventure', 'adventure-2'),
            ('Comedy', 'comedy'),
          ]),
        ],
      );
      final genres = await catalog.genres(adult: false);
      expect(_names(genres), ['Action', 'Adventure', 'Comedy', 'Romance']);
    });

    test('same name in both partitions appears once per partition',
        () async {
      final catalog = CatalogService(
        safeSources: [
          _GenreSource('katana', [('Romance', 'romance')]),
        ],
        adultSources: [
          _GenreSource('buddy', [('Romance', 'romance')],
              partition: 'adult', adultFlag: true),
        ],
      );
      final safe = await catalog.genres(adult: false);
      final adult = await catalog.genres(adult: true);
      expect(_names(safe), ['Romance']);
      expect(_names(adult), ['Romance']);
    });

    test('case and spelling variants collapse to one entry', () async {
      final catalog = CatalogService(
        safeSources: [
          _GenreSource('katana', [
            ('Sci-Fi', 'sci-fi'),
            ('Shounen Ai', 'shounen-ai'),
            ('One Shot', 'one-shot'),
            ('Martial Arts', 'martial-arts'),
          ]),
          _GenreSource('manganato', [
            ('Sci-fi', 'sci-fi-2'),
            ('SHOUNEN AI', 'shounen-ai-2'),
            ('One shot', 'one-shot-2'),
            ('Martial arts', 'martial-arts-2'),
          ]),
          _GenreSource('mangatown', [
            ('SCI-FI', 'sci-fi-3'),
            ('Shounen ai', 'shounen-ai-3'),
          ]),
        ],
      );
      final genres = await catalog.genres(adult: false);
      expect(genres.length, 4);
      expect(_names(genres),
          ['Martial Arts', 'One Shot', 'Sci-Fi', 'Shounen Ai']);
    });

    test('plural variants collapse (VAMPIRE vs Vampires, Boys vs Boy Love)',
        () async {
      final catalog = CatalogService(
        safeSources: [
          _GenreSource('manganato', [
            ('Vampires', 'vampires'),
            ('Boys Love', 'boys-love'),
          ]),
          _GenreSource('mangatown', [
            ('VAMPIRE', 'vampire'),
            ('Boy Love', 'boy-love'),
          ]),
        ],
      );
      final genres = await catalog.genres(adult: false);
      expect(genres.length, 2);
      // Ties keep the first-seen spelling (manganato precedes
      // mangatown in source order).
      expect(_names(genres), ['Boys Love', 'Vampires']);
    });

    test('most common display spelling wins', () async {
      final catalog = CatalogService(
        safeSources: [
          _GenreSource('katana', [('Action', 'action')]),
          _GenreSource('manganato', [('Action', 'action-2')]),
          _GenreSource('manhuahot', [('ACTION', 'action-3')]),
        ],
      );
      final genres = await catalog.genres(adult: false);
      expect(_names(genres), ['Action']);
    });

    test('empty and blank genre names are skipped', () async {
      final catalog = CatalogService(
        safeSources: [
          _GenreSource('katana', [
            ('', 'empty'),
            ('   ', 'blank'),
            ('Action', 'action'),
          ]),
        ],
      );
      expect(_names(await catalog.genres(adult: false)), ['Action']);
    });
  });

  group('genres() type labels (item 2)', () {
    test('no type label appears in either mode', () async {
      const typeLabels = [
        'Manga',
        'Manhua',
        'Manhwa',
        'Gallery',
        'Webtoon',
        'Webtoons',
        'Comic',
        'Comics',
      ];
      final catalog = CatalogService(
        safeSources: [
          _GenreSource('katana', [
            for (final t in typeLabels) (t, t.toLowerCase()),
            ('Action', 'action'),
            ('Romance', 'romance'),
          ]),
        ],
        adultSources: [
          _GenreSource('buddy', [
            for (final t in typeLabels) (t, t.toLowerCase()),
            ('Action', 'action'),
          ], partition: 'adult', adultFlag: true),
        ],
      );
      expect(_names(await catalog.genres(adult: false)),
          ['Action', 'Romance']);
      expect(_names(await catalog.genres(adult: true)), ['Action']);
    });
  });

  group('genres() adult genres in safe mode (item 3)', () {
    // Every adult genre from the user's safe-mode screenshot, plus
    // the adult-list names the safe sources actually return live.
    const screenshotAdult = [
      'Adult',
      'Ecchi',
      'Erotica',
      'Hentai',
      'Loli',
      'Shota',
      'Pornographic',
      'Sexual Violence',
      'Smut',
      'Sm Bdsm',
      'Netorare',
      'Gender Bender',
      'Full Color',
    ];
    const extraAdult = [
      'Mature',
      'Uncensored',
      'Big Breasts',
      'Blowjob',
      'Porn',
      'Nakadashi',
      'Milf',
      'Ahegao',
      'Femdom',
      'Stockings',
    ];
    const legitSafe = [
      'Action',
      'Adventure',
      'Romance',
      'Harem',
      'Yaoi',
      'Yuri',
      'Comedy',
    ];

    test('safe source returning adult names: none leak into safe mode',
        () async {
      final catalog = CatalogService(
        safeSources: [
          _GenreSource('katana', [
            for (final a in [...screenshotAdult, ...extraAdult])
              (a, a.toLowerCase().replaceAll(' ', '-')),
            for (final s in legitSafe) (s, s.toLowerCase()),
          ]),
        ],
      );
      final names = _names(await catalog.genres(adult: false));
      for (final a in [...screenshotAdult, ...extraAdult]) {
        expect(names, isNot(contains(a)), reason: '$a leaked into safe mode');
      }
      expect(names, ['Action', 'Adventure', 'Comedy', 'Harem', 'Romance',
          'Yaoi', 'Yuri']);
    });

    test('same adult names DO appear in adult mode (denylist is '
        'safe-mode only)', () async {
      final catalog = CatalogService(
        adultSources: [
          _GenreSource('buddy', [
            for (final a in [...screenshotAdult, ...extraAdult])
              (a, a.toLowerCase().replaceAll(' ', '-')),
            ('Action', 'action'),
          ], partition: 'adult', adultFlag: true),
        ],
      );
      final names = _names(await catalog.genres(adult: true));
      for (final a in [...screenshotAdult, ...extraAdult]) {
        expect(names, contains(a), reason: '$a missing from adult mode');
      }
      expect(names, contains('Action'));
    });

    test('adult-flagged genre is dropped from safe mode even when its '
        'name is not on the denylist', () async {
      // Control: the same name from two safe-partition sources
      // appears once.
      final control = CatalogService(
        safeSources: [
          _GenreSource('katana', [('Action', 'action')]),
          _GenreSource('manganato', [
            ('Cooking', 'cooking'),
            ('Action', 'action-2'),
          ]),
        ],
      );
      expect(_names(await control.genres(adult: false)),
          ['Action', 'Cooking']);
      // A genre stamped adult (wrong partition/flag from a source)
      // never leaks into a safe-mode list, even though 'Cooking'
      // is not on the adult-name denylist.
      final flagged = CatalogService(
        safeSources: [
          _GenreSource('katana', [('Action', 'action')]),
          _GenreSource('manganato', [('Cooking', 'cooking')],
              partition: 'adult', adultFlag: true),
        ],
      );
      expect(_names(await flagged.genres(adult: false)), ['Action']);
    });
  });

  group('safe-mode filter sheet (widget)', () {
    setUpAll(() async {
      SharedPreferences.setMockInitialValues({});
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
        (call) async => null,
      );
      final loader = FontLoader('Roboto');
      for (final file in [
        'test/fonts/Roboto-Regular.ttf',
        'test/fonts/Roboto-Medium.ttf',
        'test/fonts/Roboto-Bold.ttf',
      ]) {
        final bytes = await File(file).readAsBytes();
        loader.addFont(Future.value(ByteData.view(bytes.buffer)));
      }
      await loader.load();
      final iconLoader = FontLoader('MaterialIcons');
      iconLoader.addFont(
        Future.value(
          ByteData.view((await File('test/fonts/MaterialIcons-Regular.otf')
                      .readAsBytes())
                  .buffer),
        ),
      );
      await iconLoader.load();
    });

    Future<_SheetStore> pumpBrowse(WidgetTester tester) async {
      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final s = _SheetStore();
      await s.init();
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      await tester.pumpWidget(
        ChangeNotifierProvider<AppStore>.value(
          value: s,
          child: MaterialApp(
            theme: XcomixTheme.themeFor(false),
            home: Scaffold(
              appBar: AppBar(
                backgroundColor: Colors.transparent,
                elevation: 0,
                title: const Text('Browse'),
              ),
              body: const BrowseScreen(),
            ),
          ),
        ),
      );
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 200));
        if (find.byType(MangaCard).evaluate().isNotEmpty) break;
      }
      expect(find.text('One'), findsWidgets);
      return s;
    }

    /// Same settle as v149: let the store's pending timers fire,
    /// then dispose — disposing in tearDown instead fails the test
    /// on a still-pending timer.
    Future<void> settleStore(WidgetTester tester, AppStore store) async {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(seconds: 2));
      });
      await tester.pump(const Duration(seconds: 6));
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      store.dispose();
    }

    /// Labels of the genre chips in the open sheet. Scoped to the
    /// private _TriStateGenreChip widgets (the GENRES section) so
    /// the TYPE section's Manga/Manhua pills are not counted.
    List<String> sheetGenreLabels(WidgetTester tester) {
      final chips = find.byWidgetPredicate(
          (w) => w.runtimeType.toString() == '_TriStateGenreChip');
      return [
        for (final e in chips.evaluate())
          (e.widget as dynamic).label as String,
      ];
    }

    testWidgets('sheet shows each real genre once; no adult genre, '
        'no type label', (tester) async {
      final store = await pumpBrowse(tester);
      await tester.tap(find.byKey(const Key('browse-filter-button')));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byKey(const Key('browse-filter-sheet')), findsOneWidget);

      final labels = sheetGenreLabels(tester);
      // Real genres: exactly one chip each (the fake safe sources
      // return each twice, with different slugs — the sheet must
      // still show one chip).
      expect(labels, ['Action', 'Adventure', 'Comedy', 'Romance']);
      // Adult genres from the screenshot: no chip at all.
      for (final a in [
        'Adult',
        'Ecchi',
        'Erotica',
        'Hentai',
        'Loli',
        'Shota',
        'Pornographic',
        'Sexual Violence',
        'Smut',
        'Sm Bdsm',
        'Netorare',
        'Gender Bender',
        'Full Color',
      ]) {
        expect(labels, isNot(contains(a)), reason: '$a chip in safe sheet');
      }
      // Type labels: no chip at all (they live in the TYPE section).
      for (final t in ['Manga', 'Manhua', 'Manhwa', 'Webtoon', 'Webtoons']) {
        expect(labels, isNot(contains(t)), reason: '$t chip in Genres');
      }
      await settleStore(tester, store);
    }, timeout: const Timeout(Duration(minutes: 2)));
  });
}

/// AppStore whose safe catalog is the live-shape mess: duplicated
/// genres (different slugs), case variants, type labels and adult
/// genre names — exactly what the safe sources return live.
class _SheetStore extends AppStore {
  final CatalogService _fake;

  _SheetStore()
      : _fake = CatalogService(
          safeSources: [
            _GenreSource('katana', [
              ('Action', 'action'),
              ('Adventure', 'adventure'),
              ('Comedy', 'comedy'),
              ('Romance', 'romance'),
              ('Manga', 'manga'),
              ('Manhua', 'manhua'),
              ('Manhwa', 'manhwa'),
              ('Webtoon', 'webtoon'),
              ('Adult', 'adult'),
              ('Ecchi', 'ecchi'),
              ('Erotica', 'erotica'),
              ('Hentai', 'hentai'),
              ('Loli', 'loli'),
              ('Shota', 'shota'),
              ('Pornographic', 'pornographic'),
              ('Sexual Violence', 'sexual-violence'),
              ('Smut', 'smut'),
              ('Sm Bdsm', 'sm-bdsm'),
              ('Netorare', 'netorare'),
              ('Gender Bender', 'gender-bender'),
              ('Full Color', 'full-color'),
            ]),
            _GenreSource('manganato', [
              ('Action', 'action-2'),
              ('Adventure', 'adventure-2'),
              ('Comedy', 'comedy-2'),
              ('Romance', 'romance-2'),
              ('Manga', 'manga-2'),
              ('Manhua', 'manhua-2'),
              ('Manhwa', 'manhwa-2'),
              ('Webtoons', 'webtoons'),
              ('Adult', 'adult-2'),
              ('Ecchi', 'ecchi-2'),
            ]),
          ],
          adultSources: [
            _GenreSource('buddy', [('Action', 'action')],
                partition: 'adult', adultFlag: true),
          ],
        );

  @override
  CatalogService get catalog => _fake;
}
