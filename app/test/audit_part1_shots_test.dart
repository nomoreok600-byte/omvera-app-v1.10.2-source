/// AUDIT Part 1 — report-only visual audit of XCOMIX v1.4.6+14 screens.
///
/// Renders each screen at TRUE phone width (logical 390x844) with a fake
/// in-memory catalog (no live network: covers use empty URLs, so every
/// cover renders through the real ScrapedImage fallback path — exactly
/// what the user sees when a cover fails). Captures goldens under
/// test/goldens/audit/ for human inspection; prints overflow exceptions.
///
/// Run ONE test at a time with --update-goldens, e.g.:
///   flutter test test/audit_part1_shots_test.dart --update-goldens \
///     --plain-name "audit: library guest populated"
///
/// DO NOT edit lib/ from here. This file is the audit harness only.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus_platform_interface/wakelock_plus_platform_interface.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/downloads.dart';
import 'package:xcomix/fx.dart';
import 'package:xcomix/main.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/browse.dart';
import 'package:xcomix/screens/detail.dart';
import 'package:xcomix/screens/library.dart';
import 'package:xcomix/screens/messages.dart';
import 'package:xcomix/screens/reader.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

/// Toggled per-test: when true the secure-storage mock returns a fake
/// token + user, so the store counts as signed-in.
bool _mockLoggedIn = false;

class _FakePathProvider extends PathProviderPlatform {
  final String docsPath;
  _FakePathProvider(this.docsPath);
  @override
  Future<String?> getApplicationDocumentsPath() async => docsPath;
  @override
  Future<String?> getTemporaryPath() async => docsPath;
}

class _FakeWakelock extends WakelockPlusPlatformInterface {
  @override
  Future<void> toggle({required bool enable}) async {}
  @override
  Future<bool> get enabled async => false;
}

/// Opaque 400x600 solid-crimson PNG (generated) for seeded reader pages:
/// the 1x1 transparent PNG renders as nothing on the black reader
/// background, so it cannot prove a page paints. One solid page is
/// enough — all 5 seeded pages use these bytes.
const _opaquePagePngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAZAAAAJYCAIAAADDjiffAAAHwElEQVR4nO3UQQ3AIADAwDE1iMB/kIUFfqTJnYK+OvZcH0DB/zoA4JZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBgWkGFYQIZhARmGBWQYFpBhWECGYQEZhgVkGBaQYVhAhmEBGYYFZBwxBwXcwmtcmwAAAABJRU5ErkJggg==';

Manga _m(String source, String slug, String title,
    {bool adult = false, String type = 'Manga', String status = 'Ongoing'}) {
  return makeManga(
    source: source,
    sourceUrl: 'https://fake.invalid/$source/$slug',
    title: title,
    coverUrl: '',
    status: status,
    type: type,
    isAdult: adult,
  );
}

final _safeItems = <Manga>[
  _m('katana', 'one-piece', 'One Piece'),
  _m('katana', 'sakamoto-days', 'Sakamoto Days'),
  _m('manhuahot', 'solo-leveling', 'Solo Leveling', type: 'Manhwa'),
  _m('mangatown', 'berserk-of-gluttony', 'Berserk of Gluttony'),
  _m('katana', 'magic-emperor', 'Magic Emperor'),
  _m('manhuahot', 'divorced-actor', 'Divorced Actor Picking Up Garbage',
      type: 'Manhwa'),
  _m('katana', 'hajime-no-ippo', 'Hajime no Ippo'),
  _m('mangatown', 'lv999-no-murabito', 'LV999 no Murabito'),
  _m('katana', 'transmigrated-villain',
      'Transmigrated Into the Heart of the Villain'),
  _m('manhuahot', 'shadow-slave', 'Shadow Slave', type: 'Manhwa'),
  _m('katana', 'raising-villain', 'Raising the Villain Who Will Destroy Me'),
  _m('mangatown', 'golden-kamui', 'Golden Kamui', status: 'Completed'),
];

final _adultItems = <Manga>[
  _m('hentaifox', 'summer-slurp', 'Summer Slurp', adult: true),
  _m('hentaifox', 'pepper0-family', '[pepper0] Family (1-43)', adult: true),
  _m('hentaidb', 'school-prostitution', 'School Prostitution Journal',
      adult: true),
  _m('nhentai-to', 'inside-sister', 'Inside My Sister-in-Law', adult: true),
  _m('hentaifox', 'defeated-hancock', '[fingerbox] Defeated Hancock',
      adult: true),
  _m('buddy', 'young-master', 'The Young Master Is Mine', adult: true),
];

MangaDetail _detailFor(Manga m) {
  final isIppo = m.title == 'Hajime no Ippo';
  final isSolo = m.title == 'Solo Leveling';
  final n = isIppo ? 1520 : (isSolo ? 179 : 96);
  final chapters = List<Chapter>.generate(
    n,
    (i) => Chapter(
      id: '${m.sourceUrl}/c${i + 1}',
      mangaId: m.id,
      number: '${i + 1}',
      title: 'Chapter ${i + 1}',
    ),
  );
  return MangaDetail(
    manga: m,
    genres: [
      Genre(
          id: 'action',
          name: 'Action',
          slug: 'action',
          partition: m.isAdult ? 'adult' : 'safe',
          isAdult: m.isAdult),
      Genre(
          id: 'fantasy',
          name: 'Fantasy',
          slug: 'fantasy',
          partition: m.isAdult ? 'adult' : 'safe',
          isAdult: m.isAdult),
    ],
    chapters: chapters,
    author: isIppo ? 'MORIKAWA Jyoji' : (isSolo ? 'Chugong' : 'Audit Author'),
    synopsis: isIppo
        ? '"What is it like to be strong?" he asks himself as he stares at '
            'his clenched fist. Boy Makunouchi Ippo has always been picked '
            'on by his fellow classmates.'
        : 'An audit synopsis for ${m.title}: a long description that wraps '
            'over several lines so the synopsis card and its Read more '
            'behaviour can be inspected at phone width.',
    ratingCount: 12,
    altTitles: isIppo ? const ['Hajime no Ippo'] : const [],
    artists: isIppo ? const ['MORIKAWA Jyoji'] : const [],
    demographic: isIppo ? 'Shounen' : '',
  );
}

class _FakeSource implements SourceClient {
  final String _key;
  final String _origin;
  final bool _adult;
  final List<Manga> items;
  _FakeSource(this._key, this._origin, this._adult, this.items);

  List<ListItem> get _list => items
      .map((m) => ListItem(url: m.sourceUrl, title: m.title, coverUrl: ''))
      .toList();

  @override
  String get key => _key;
  @override
  String get origin => _origin;
  @override
  bool get isAdult => _adult;
  @override
  String get defaultType => 'Manga';
  @override
  Future<List<ListItem>> latest({int page = 1}) async => _list;
  @override
  Future<List<ListItem>> popular() async => _list;
  @override
  Future<List<ListItem>> completed({int page = 1}) async =>
      _list.where((i) => i.title == 'Golden Kamui').toList();
  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async => _list
      .where((i) => i.title.toLowerCase().contains(q.toLowerCase()))
      .toList();
  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async =>
      _list;
  @override
  Future<List<Genre>> genreList() async => [
        Genre(
            id: 'action',
            name: 'Action',
            slug: 'action',
            partition: _adult ? 'adult' : 'safe',
            isAdult: _adult),
        Genre(
            id: 'fantasy',
            name: 'Fantasy',
            slug: 'fantasy',
            partition: _adult ? 'adult' : 'safe',
            isAdult: _adult),
        Genre(
            id: 'romance',
            name: 'Romance',
            slug: 'romance',
            partition: _adult ? 'adult' : 'safe',
            isAdult: _adult),
      ];
  @override
  Future<MangaDetail> detail(String detailUrl) async {
    final m = items.firstWhere((m) => m.sourceUrl == detailUrl,
        orElse: () => items.first);
    return _detailFor(m);
  }

  @override
  Future<List<String>> chapterPages(
          String chapterUrl, String mangaUrl) async =>
      List<String>.generate(
          5, (i) => 'https://fake.invalid/pages/${i + 1}.jpg');
}

class _AuditStore extends AppStore {
  final CatalogService _fake;
  _AuditStore()
      : _fake = CatalogService(
          safeSources: [
            _FakeSource('katana', 'https://mangakatana.com', false,
                _safeItems.where((m) => m.source == 'katana').toList()),
            _FakeSource('manhuahot', 'https://manhuahot.com', false,
                _safeItems.where((m) => m.source == 'manhuahot').toList()),
            _FakeSource('mangatown', 'https://www.mangatown.com', false,
                _safeItems.where((m) => m.source == 'mangatown').toList()),
          ],
          adultSources: [
            _FakeSource('hentaifox', 'https://hentaifox.com', true,
                _adultItems.where((m) => m.source == 'hentaifox').toList()),
            _FakeSource('hentaidb', 'https://hentaidb.xyz', true,
                _adultItems.where((m) => m.source == 'hentaidb').toList()),
            _FakeSource('nhentai-to', 'https://nhentai.to', true,
                _adultItems.where((m) => m.source == 'nhentai-to').toList()),
            _FakeSource('buddy', 'https://manhwabuddy.com', true,
                _adultItems.where((m) => m.source == 'buddy').toList()),
          ],
        );
  @override
  CatalogService get catalog => _fake;
}

void main() {
  late Directory tmpDocs;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async {
        if (call.method == 'read' && _mockLoggedIn) {
          final args = call.arguments as Map?;
          final k = args?['key'] as String?;
          if (k == 'xcomix_token') return 'fake-token';
          if (k == 'xcomix_user') {
            return jsonEncode({
              'username': 'rifat100',
              'email': 'propla399@gmail.com',
            });
          }
        }
        return null;
      },
    );
    WakelockPlusPlatformInterface.instance = _FakeWakelock();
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
    final iconBytes =
        await File('test/fonts/MaterialIcons-Regular.otf').readAsBytes();
    iconLoader.addFont(Future.value(ByteData.view(iconBytes.buffer)));
    await iconLoader.load();
    tmpDocs = await Directory.systemTemp.createTemp('xcomix-audit-test-');
    PathProviderPlatform.instance = _FakePathProvider(tmpDocs.path);
  });

  setUp(() {
    _mockLoggedIn = false;
  });

  void setPhone(WidgetTester tester) {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Future<AppStore> readyStore({bool adult = false}) async {
    final store = _AuditStore();
    await store.init();
    // Always set explicitly: SharedPreferences mocks persist across
    // tests in this file, so a prior adult test must not leak mode.
    await store.setMode(adult ? ContentMode.adult : ContentMode.safe);
    return store;
  }

  /// Print any overflow / render exceptions collected during pumps.
  void drainErrors(WidgetTester tester, String tag) {
    for (var i = 0; i < 10; i++) {
      dynamic e;
      try {
        e = tester.takeException();
      } catch (_) {
        break;
      }
      if (e == null) break;
      // ignore: avoid_print
      print('AUDIT $tag EXCEPTION: $e');
    }
  }

  Future<void> pumpFrames(WidgetTester tester, {int n = 8}) async {
    for (var i = 0; i < n; i++) {
      await tester.pump(const Duration(milliseconds: 300));
    }
  }

  /// Pump enough fake time for every Entrance fade/slide on the
  /// screen to finish, no matter when its row mounted. Max Entrance
  /// delay is 440ms + 450ms duration, but the wait loop can exit on
  /// the first pump while the grid is still mounting, so a short
  /// fixed pump after the loop can catch rows mid-flight: a ~1px
  /// offset + 1-LSB gradient shifts across the whole grid read as a
  /// ~28% golden diff (browse safe, measured pixel-for-pixel:
  /// header identical, grid interior off by 1-3 LSB). 12 x 300ms
  /// after the loop covers any mount point inside it.
  Future<void> settleEntrances(WidgetTester tester) async {
    await pumpFrames(tester, n: 12);
  }

  /// Settle async work so no timer is left pending at teardown.
  Future<void> settle(WidgetTester tester, AppStore store) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 60));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(seconds: 2));
    });
    await tester.pump(const Duration(seconds: 60));
    store.dispose();
    await tester.pump(const Duration(seconds: 60));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(seconds: 2));
    });
    await tester.pump(const Duration(seconds: 60));
  }

  Widget app(AppStore store, Widget home, {double textScale = 1.0}) {
    return ChangeNotifierProvider<AppStore>.value(
      value: store,
      child: MaterialApp(
        theme: XcomixTheme.themeFor(store.adult),
        home: Scaffold(
          body: textScale == 1.0
              ? home
              : MediaQuery(
                  data: MediaQueryData(
                      textScaler: TextScaler.linear(textScale)),
                  child: home,
                ),
        ),
      ),
    );
  }

  /// Warm the image cache for local [paths] (FileImage) BEFORE the
  /// screen pumps — same fake-zone stall as warmCovers.
  Future<void> warmFiles(WidgetTester tester, List<String> paths) async {
    late BuildContext ctx;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (c) {
            ctx = c;
            return const SizedBox();
          },
        ),
      ),
    );
    await tester.runAsync(() async {
      for (final path in paths) {
        try {
          await precacheImage(FileImage(File(path)), ctx);
        } catch (e) {
          // ignore: avoid_print
          print('AUDIT warm file failed for $path: $e');
        }
      }
    });
  }

  /// Warm the app logo asset into the image cache BEFORE the screen
  /// pumps. The fallback cover tiles (image_scraper.dart) and the
  /// app bar (main.dart) paint `assets/logo.png`; its decode is
  /// real-async, so without this the logo sometimes hasn't painted
  /// when a golden is captured (browse safe: 27.88% diff, logo
  /// present in the master, absent in the test render) and the diff
  /// varies run to run. Precaching makes the logo paint on the
  /// first frame, deterministically.
  Future<void> warmLogo(WidgetTester tester) async {
    late BuildContext ctx;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (c) {
            ctx = c;
            return const SizedBox();
          },
        ),
      ),
    );
    await tester.runAsync(() async {
      try {
        await precacheImage(const AssetImage('assets/logo.png'), ctx);
      } catch (e) {
        // ignore: avoid_print
        print('AUDIT warm logo failed: $e');
      }
    });
  }

  Future<void> golden(WidgetTester tester, Finder finder, String name) async {
    await expectLater(finder, matchesGoldenFile('goldens/audit/$name.png'));
  }

  // ------------------------------------------------------------------
  // 0. Reader paged with seeded local download (real pages).
  // RUNS FIRST in the file. DownloadManager.init() caches its first
  // index read for the whole file run, so if any earlier test mounted
  // a LibraryScreen (its initState calls init()) the seeded index
  // written here would never be re-read: isDownloaded() would lie,
  // the reader would fall back to the fake network URLs, and the
  // seeded red page would never paint (99.21% golden diff in the
  // full run; passes alone). Seeding first makes init() read the
  // seeded index. Uses Chapter 2, not ch1: the webtoon-failing test
  // below uses ch1, and the reader's file-level _pagesCache plus the
  // saved position are keyed by chapter id — ch2 keeps this test
  // from polluting it. Cleans up after itself (see end of test) so
  // the later tests see empty downloads/prefs as their goldens
  // expect.
  // ------------------------------------------------------------------
  testWidgets('audit: reader paged seeded', (tester) async {
    setPhone(tester);
    final store = await readyStore();
    final manga = _safeItems.firstWhere((m) => m.title == 'One Piece');
    final detail = _detailFor(manga);
    final ch = detail.chapters[1]; // Chapter 2 (see header note).
    final png = base64Decode(_opaquePagePngBase64);
    final chapterDirName = sha256.convert(utf8.encode(ch.id)).toString();
    await tester.runAsync(() async {
      final chapterDir = Directory(
          '${tmpDocs.path}/downloads/${manga.slug}/$chapterDirName');
      await chapterDir.create(recursive: true);
      var total = 0;
      for (var i = 0; i < 5; i++) {
        total += png.length;
        await File('${chapterDir.path}/page_00${i + 1}.jpg')
            .writeAsBytes(png);
      }
      final entry = DownloadedChapter(
        mangaId: manga.id,
        mangaTitle: manga.title,
        mangaSlug: manga.slug,
        coverUrl: manga.coverUrl,
        chapterId: ch.id,
        chapterNumber: ch.number,
        chapterTitle: ch.title,
        bytes: total,
        downloadedAt: DateTime.now(),
        pageCount: 5,
        isAdult: false,
        mangaSource: 'katana',
        mangaSourceUrl: manga.sourceUrl,
      );
      final indexFile = File('${tmpDocs.path}/downloads/index.json');
      await indexFile.create(recursive: true);
      await indexFile.writeAsString(jsonEncode({
        'version': 1,
        'chapters': [entry.toJson()],
        'partial': [],
      }));
      await DownloadManager.instance.init();
    });
    // Warm the seeded page files into the image cache BEFORE the
    // reader pumps (a FileImage stream created in the fake zone
    // never completes its file read — landing test pattern).
    await warmFiles(
        tester, DownloadManager.instance.localPagePaths(ch.id));
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('xcomix_reader_mode', 'paged');
    await store.savePosition(ch.id, 2);
    await tester.pumpWidget(app(
        store,
        ReaderScreen(
            manga: manga, chapter: ch, allChapters: detail.chapters)));
    var shown = false;
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      await tester.pump(const Duration(milliseconds: 500));
      if (find.text('3 / 5').evaluate().isNotEmpty) {
        shown = true;
        break;
      }
    }
    expect(shown, isTrue, reason: 'paged reader must show "3 / 5"');
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(seconds: 2));
    });
    await pumpFrames(tester, n: 6);
    drainErrors(tester, 'reader-paged');
    await golden(tester, find.byType(ReaderScreen), 'reader_paged');
    // Drain again AFTER the golden: _warmNextChapter fire-and-forget
    // precaches the NEXT chapter's fake-invalid URLs, and those image
    // failures surface during the golden comparison (after the drain
    // above). They are expected — the fake catalog's next-chapter
    // URLs are intentionally unfetchable — so consume them here
    // instead of letting them fail the test at teardown.
    drainErrors(tester, 'reader-paged-late');
    // Cleanup (see header note): delete the seeded download (memory
    // + files + index) and drop the prefs this test leaves behind
    // (reader mode, saved position, continue-reading) so the later
    // tests render exactly as their goldens expect.
    await tester.runAsync(() async {
      await DownloadManager.instance.deleteChapter(ch.id);
    });
    await prefs.remove('xcomix_reader_mode');
    await prefs.remove('xcomix_continue_reading/positions');
    await prefs.remove('xcomix_continue_reading');
    await settle(tester, store);
    // Final drain: the next-chapter warm-up's 3-attempt retries take
    // ~3 s of real time, so its image failures land during settle(),
    // after both drains above. Consume them here (last statement)
    // so the framework's end-of-test check sees a clean queue.
    drainErrors(tester, 'reader-paged-final');
  }, timeout: const Timeout(Duration(minutes: 3)));

  // ------------------------------------------------------------------
  // 1. Library guest empty. (Runs second: the reader-paged test runs
  // first — see its header — and cleans up after itself, so the
  // shared mocked prefs are still empty here.)
  // ------------------------------------------------------------------
  testWidgets('audit: library guest empty', (tester) async {
    setPhone(tester);
    final store = await readyStore();
    await tester.runAsync(() async {
      await DownloadManager.instance.init();
    });
    await tester.pumpWidget(
        app(store, LibraryScreen(onGoBrowse: () {})));
    await pumpFrames(tester);
    expect(find.text('No bookmarks yet'), findsOneWidget);
    drainErrors(tester, 'library-guest-empty');
    await golden(tester, find.byType(LibraryScreen), 'library_guest_empty');
    await settle(tester, store);
  }, timeout: const Timeout(Duration(minutes: 3)));

  // ------------------------------------------------------------------
  // 2. Library guest populated (bookmarks + continue reading).
  // ------------------------------------------------------------------
  testWidgets('audit: library guest populated', (tester) async {
    setPhone(tester);
    final store = await readyStore();
    for (final m in _safeItems.take(6)) {
      await store.toggleGuestBookmark(m);
    }
    await store.recordContinue(
        _safeItems[0], 'https://fake.invalid/katana/one-piece/c5');
    await store.recordContinue(
        _safeItems[2], 'https://fake.invalid/manhuahot/solo-leveling/c10');
    await tester.runAsync(() async {
      await DownloadManager.instance.init();
    });
    await tester.pumpWidget(
        app(store, LibraryScreen(onGoBrowse: () {})));
    await pumpFrames(tester);
    expect(find.byKey(const ValueKey('library-tab-Bookmarks')),
        findsOneWidget);
    expect(find.text('Continue Reading'), findsNothing,
        reason: 'v1.8.6: no duplicate slider in Library');
    drainErrors(tester, 'library-guest-populated');
    await golden(
        tester, find.byType(LibraryScreen), 'library_guest_populated');
    // History tab.
    await tester.tap(find.byKey(const ValueKey('library-tab-History')));
    await pumpFrames(tester, n: 4);
    drainErrors(tester, 'library-history-tab');
    await golden(
        tester, find.byType(LibraryScreen), 'library_guest_history');
    // Downloads tab (empty): give the DownloadManager init future a
    // real-time window AFTER the tab mounts, then confirm the empty
    // state resolves.
    await tester.tap(find.byKey(const ValueKey('library-tab-Downloads')));
    await tester.runAsync(() async {
      await DownloadManager.instance.init();
      await Future<void>.delayed(const Duration(seconds: 2));
    });
    await pumpFrames(tester, n: 6);
    // ignore: avoid_print
    print('AUDIT downloads-tab empty-state visible: '
        '${find.textContaining('No downloads yet').evaluate().isNotEmpty} '
        'shimmerBoxes=${find.byType(ShimmerBox).evaluate().length}');
    drainErrors(tester, 'library-downloads-tab');
    await golden(
        tester, find.byType(LibraryScreen), 'library_guest_downloads');
    await settle(tester, store);
  }, timeout: const Timeout(Duration(minutes: 3)));

  // ------------------------------------------------------------------
  // 3. Library at 2x system text scale (giant-title mechanism check).
  // ------------------------------------------------------------------
  testWidgets('audit: library guest populated textscale 2x', (tester) async {
    setPhone(tester);
    final store = await readyStore();
    await tester.runAsync(() async {
      await DownloadManager.instance.init();
    });
    await tester.pumpWidget(app(store, LibraryScreen(onGoBrowse: () {}),
        textScale: 2.0));
    await pumpFrames(tester);
    drainErrors(tester, 'library-textscale-2x');
    await golden(tester, find.byType(LibraryScreen),
        'library_guest_populated_scale2');
    await settle(tester, store);
  }, timeout: const Timeout(Duration(minutes: 3)));

  // ------------------------------------------------------------------
  // 4. Home safe (MainShell: header + nav + hero + sections).
  // ------------------------------------------------------------------
  testWidgets('audit: home safe', (tester) async {
    setPhone(tester);
    final store = await readyStore();
    // Logo must be decoded before the screen mounts (see warmLogo):
    // the hero placeholder paints it, and the decode otherwise races
    // the golden capture (v1.4.9: regenerated golden caught the hero
    // logo-absent).
    await warmLogo(tester);
    await tester.pumpWidget(app(store, const MainShell()));
    var shown = false;
    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(milliseconds: 300));
      if (find.text('One Piece').evaluate().isNotEmpty) {
        shown = true;
        break;
      }
    }
    expect(shown, isTrue, reason: 'home safe must show titles');
    await pumpFrames(tester, n: 6);
    drainErrors(tester, 'home-safe');
    await golden(tester, find.byType(MainShell), 'home_safe');
    await settle(tester, store);
  }, timeout: const Timeout(Duration(minutes: 3)));

  // ------------------------------------------------------------------
  // 5. Home adult 18+ (MainShell).
  // ------------------------------------------------------------------
  testWidgets('audit: home adult', (tester) async {
    setPhone(tester);
    final store = await readyStore(adult: true);
    // Logo must be decoded before the screen mounts (see warmLogo):
    // the hero placeholder paints it, and the decode otherwise races
    // the golden capture (v1.4.9: regenerated golden caught the hero
    // logo-absent).
    await warmLogo(tester);
    await tester.pumpWidget(app(store, const MainShell()));
    var shown = false;
    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(milliseconds: 300));
      if (find.text('Summer Slurp').evaluate().isNotEmpty) {
        shown = true;
        break;
      }
    }
    expect(shown, isTrue, reason: 'home adult must show titles');
    await pumpFrames(tester, n: 6);
    drainErrors(tester, 'home-adult');
    await golden(tester, find.byType(MainShell), 'home_adult');
    await settle(tester, store);
  }, timeout: const Timeout(Duration(minutes: 3)));

  // ------------------------------------------------------------------
  // 6. Browse safe.
  // ------------------------------------------------------------------
  testWidgets('audit: browse safe', (tester) async {
    setPhone(tester);
    final store = await readyStore();
    // Logo must be decoded before the screen mounts (see warmLogo):
    // the fallback tiles paint it, and the decode otherwise races
    // the golden capture.
    await warmLogo(tester);
    await tester.pumpWidget(app(store, const BrowseScreen()));
    var shown = false;
    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(milliseconds: 300));
      if (find.text('One Piece').evaluate().isNotEmpty) {
        shown = true;
        break;
      }
    }
    expect(shown, isTrue, reason: 'browse safe must show titles');
    // Settle every Entrance before the golden (see settleEntrances):
    // the logo is precached above, the animations still need the time.
    await settleEntrances(tester);
    drainErrors(tester, 'browse-safe');
    await golden(tester, find.byType(BrowseScreen), 'browse_safe');
    await settle(tester, store);
  }, timeout: const Timeout(Duration(minutes: 3)));

  // ------------------------------------------------------------------
  // 7. Browse adult: chooser (not yet chosen).
  // ------------------------------------------------------------------
  testWidgets('audit: browse adult chooser', (tester) async {
    setPhone(tester);
    final store = await readyStore(adult: true);
    await store.setBrowseContent(null);
    await tester.pumpWidget(app(store, const BrowseScreen()));
    await pumpFrames(tester, n: 6);
    expect(find.text('What do you want to browse?'), findsOneWidget);
    drainErrors(tester, 'browse-adult-chooser');
    await golden(
        tester, find.byType(BrowseScreen), 'browse_adult_chooser');
    await settle(tester, store);
  }, timeout: const Timeout(Duration(minutes: 3)));

  // ------------------------------------------------------------------
  // 8. Browse adult: chooser = adult.
  // ------------------------------------------------------------------
  testWidgets('audit: browse adult chosen', (tester) async {
    setPhone(tester);
    final store = await readyStore(adult: true);
    await store.setBrowseContent('adult');
    await tester.pumpWidget(app(store, const BrowseScreen()));
    var shown = false;
    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(milliseconds: 300));
      if (find.text('Summer Slurp').evaluate().isNotEmpty) {
        shown = true;
        break;
      }
    }
    expect(shown, isTrue, reason: 'browse adult must show titles');
    await pumpFrames(tester, n: 4);
    drainErrors(tester, 'browse-adult');
    await golden(tester, find.byType(BrowseScreen), 'browse_adult');
    await settle(tester, store);
  }, timeout: const Timeout(Duration(minutes: 3)));

  // ------------------------------------------------------------------
  // 9. Detail: manga (Hajime no Ippo, 1520 ch) — good-reference shape.
  // ------------------------------------------------------------------
  testWidgets('audit: detail manga', (tester) async {
    setPhone(tester);
    final store = await readyStore();
    final manga = _safeItems.firstWhere((m) => m.title == 'Hajime no Ippo');
    // Warm the logo so the hero badge deterministically paints: without
    // this the asset decode races the capture (the 2.80% / 9216 px
    // diff was the badge absent in the test render; v1.4.9 gate).
    await warmLogo(tester);
    await tester.pumpWidget(app(store, DetailScreen(manga: manga)));
    var shown = false;
    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(milliseconds: 300));
      if (find.byKey(const Key('detail-action-row')).evaluate().isNotEmpty) {
        shown = true;
        break;
      }
    }
    expect(shown, isTrue, reason: 'detail manga must load');
    await pumpFrames(tester, n: 6);
    drainErrors(tester, 'detail-manga');
    await golden(tester, find.byType(DetailScreen), 'detail_manga');
    await settle(tester, store);
  }, timeout: const Timeout(Duration(minutes: 3)));

  // ------------------------------------------------------------------
  // 10. Detail: manhwa (Solo Leveling).
  // ------------------------------------------------------------------
  testWidgets('audit: detail manhwa', (tester) async {
    setPhone(tester);
    final store = await readyStore();
    final manga = _safeItems.firstWhere((m) => m.title == 'Solo Leveling');
    // Solo Leveling is bookmarked by the library-populated test
    // (it bookmarks _safeItems.take(6)), so in a file run the button
    // reads 'In your library' and the wait below never matches
    // ('detail manhwa must load' failed in the full run, passed
    // alone). Unbookmark it first so this test renders the
    // unbookmarked state its golden shows, alone or in a file run.
    if (store.isGuestBookmarked(manga.id)) {
      await store.toggleGuestBookmark(manga);
    }
    // Warm the logo so the cover fallback deterministically shows
    // the XCOMIX badge: without this the asset decode races the
    // capture and the golden flips between the badge and the bare
    // 'S' letter (the stale master caught the letter).
    await warmLogo(tester);
    await tester.pumpWidget(app(store, DetailScreen(manga: manga)));
    var shown = false;
    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(milliseconds: 300));
      if (find.byKey(const Key('detail-action-row')).evaluate().isNotEmpty) {
        shown = true;
        break;
      }
    }
    expect(shown, isTrue, reason: 'detail manhwa must load');
    await pumpFrames(tester, n: 6);
    drainErrors(tester, 'detail-manhwa');
    await golden(tester, find.byType(DetailScreen), 'detail_manhwa');
    await settle(tester, store);
  }, timeout: const Timeout(Duration(minutes: 3)));

  // ------------------------------------------------------------------
  // 11. Detail: adult (Summer Slurp) in 18+ mode.
  // ------------------------------------------------------------------
  testWidgets('audit: detail adult', (tester) async {
    setPhone(tester);
    final store = await readyStore(adult: true);
    final manga = _adultItems.firstWhere((m) => m.title == 'Summer Slurp');
    await tester.pumpWidget(app(store, DetailScreen(manga: manga)));
    var shown = false;
    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(milliseconds: 300));
      if (find.byKey(const Key('detail-action-row')).evaluate().isNotEmpty) {
        shown = true;
        break;
      }
    }
    expect(shown, isTrue, reason: 'detail adult must load');
    await pumpFrames(tester, n: 6);
    drainErrors(tester, 'detail-adult');
    await golden(tester, find.byType(DetailScreen), 'detail_adult');
    await settle(tester, store);
  }, timeout: const Timeout(Duration(minutes: 3)));

  // ------------------------------------------------------------------
  // 12. Reader webtoon, pages failing (fake URLs) — error-tile layout.
  // ------------------------------------------------------------------
  testWidgets('audit: reader webtoon pages failing', (tester) async {
    setPhone(tester);
    final store = await readyStore();
    final manga = _safeItems.firstWhere((m) => m.title == 'One Piece');
    final detail = _detailFor(manga);
    final ch = detail.chapters.first;
    await tester.pumpWidget(app(
        store,
        ReaderScreen(
            manga: manga, chapter: ch, allChapters: detail.chapters)));
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      await tester.pump(const Duration(milliseconds: 500));
      // Break ONLY on the failure UI. '1 / 5' must NOT be a break
      // condition: the page indicator appears as soon as the chapter
      // loads, while page 1 is still in its ~3 s 3-attempt retry —
      // breaking on it captures the still-loading black page (that
      // is what the stale master shows). The intended capture is the
      // failure card, which appears once the retries give up.
      if (find.textContaining('Could not load').evaluate().isNotEmpty ||
          find.textContaining('Retry').evaluate().isNotEmpty) {
        break;
      }
    }
    await pumpFrames(tester, n: 4);
    drainErrors(tester, 'reader-webtoon-fail');
    await golden(tester, find.byType(ReaderScreen), 'reader_webtoon_fail');
    await settle(tester, store);
    // Final drain (same pattern as the paged reader): the 5 page
    // fetches fail on ~3 s retries, so their image errors land
    // during/after the golden, past the drain above.
    drainErrors(tester, 'reader-webtoon-fail-final');
  }, timeout: const Timeout(Duration(minutes: 3)));


  // ------------------------------------------------------------------
  // 14. Messages guest (sign-in prompt).
  // ------------------------------------------------------------------
  testWidgets('audit: messages guest', (tester) async {
    setPhone(tester);
    final store = await readyStore();
    await tester.pumpWidget(app(store, const MessagesScreen()));
    await pumpFrames(tester, n: 6);
    expect(find.text('Sign in to see your messages.'), findsOneWidget);
    drainErrors(tester, 'messages-guest');
    await golden(tester, find.byType(MessagesScreen), 'messages_guest');
    await settle(tester, store);
  }, timeout: const Timeout(Duration(minutes: 3)));

  // ------------------------------------------------------------------
  // 15. Home safe at 2x text scale (does the grid survive?).
  // ------------------------------------------------------------------
  testWidgets('audit: home safe textscale 2x', (tester) async {
    setPhone(tester);
    final store = await readyStore();
    // Seed the same Continue Reading items the file run gets from
    // the library-populated test (One Piece c5, Solo Leveling c10):
    // the master golden shows that section, and without seeding
    // this test's render depends on which tests ran before it
    // (21.50% diff alone vs 0.72% in the file run). recordContinue
    // is keyed by manga id, so re-recording in a file run only
    // refreshes the timestamps, not the content or order.
    await store.recordContinue(
        _safeItems[0], 'https://fake.invalid/katana/one-piece/c5');
    await store.recordContinue(
        _safeItems[2], 'https://fake.invalid/manhuahot/solo-leveling/c10');
    // Logo must be decoded before the screen mounts (see warmLogo).
    await warmLogo(tester);
    await tester.pumpWidget(
        app(store, const MainShell(), textScale: 2.0));
    var shown = false;
    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(milliseconds: 300));
      if (find.text('One Piece').evaluate().isNotEmpty) {
        shown = true;
        break;
      }
    }
    expect(shown, isTrue, reason: 'home safe 2x must show titles');
    // Settle every Entrance before the golden (see settleEntrances):
    // at 2x the Continue Reading rail + Popular grid both animate.
    await settleEntrances(tester);
    drainErrors(tester, 'home-safe-2x');
    await golden(tester, find.byType(MainShell), 'home_safe_scale2');
    await settle(tester, store);
  }, timeout: const Timeout(Duration(minutes: 3)));

  // ------------------------------------------------------------------
  // 16. Library signed-in, backend unreachable: must show the error
  // state with Retry, never the "No bookmarks yet" empty state.
  // ------------------------------------------------------------------
  testWidgets('audit: library signed-in backend down', (tester) async {
    _mockLoggedIn = true;
    setPhone(tester);
    final store = await readyStore();
    expect(store.loggedIn, isTrue);
    await tester.runAsync(() async {
      await DownloadManager.instance.init();
    });
    await tester.pumpWidget(
        app(store, LibraryScreen(onGoBrowse: () {})));
    // Let the 40s API timeout fire in fake time.
    await tester.pump(const Duration(seconds: 60));
    await tester.pump(const Duration(seconds: 60));
    await pumpFrames(tester, n: 4);
    // ignore: avoid_print
    print('AUDIT signed-in library: error visible='
        '${find.text('Could not load your library.').evaluate().isNotEmpty} '
        'empty visible='
        '${find.text('No bookmarks yet').evaluate().isNotEmpty}');
    drainErrors(tester, 'library-signedin-down');
    await golden(tester, find.byType(LibraryScreen),
        'library_signedin_backend_down');
    await settle(tester, store);
  }, timeout: const Timeout(Duration(minutes: 4)));

  // ------------------------------------------------------------------
  // 17. Messages signed-in, backend unreachable: error state, not a
  // bare empty list and not an endless shimmer.
  // ------------------------------------------------------------------
  testWidgets('audit: messages signed-in backend down', (tester) async {
    _mockLoggedIn = true;
    setPhone(tester);
    final store = await readyStore();
    expect(store.loggedIn, isTrue);
    await tester.pumpWidget(app(store, const MessagesScreen()));
    await tester.pump(const Duration(seconds: 60));
    await tester.pump(const Duration(seconds: 60));
    await pumpFrames(tester, n: 4);
    // ignore: avoid_print
    print('AUDIT signed-in messages: error visible='
        '${find.textContaining("aren't available").evaluate().isNotEmpty} '
        'empty visible='
        '${find.textContaining('No messages yet').evaluate().isNotEmpty}');
    drainErrors(tester, 'messages-signedin-down');
    await golden(
        tester, find.byType(MessagesScreen), 'messages_signedin_down');
    await settle(tester, store);
  }, timeout: const Timeout(Duration(minutes: 4)));
}
