/// v1.5.2 sequenced items 2 + 3.
///
/// ITEM 2 — notification permission vs toggle truth (Agent D's D19
/// gap). The Settings toggle read only the prefs bool (default ON),
/// but on a fresh install the Android 13+ permission is never
/// requested until the user toggles it — so notifications could
/// silently never appear while the toggle showed ON. The fix:
/// `NewChapterNotifications.areNotificationsEnabled()` (delegating
/// to `AndroidFlutterLocalNotificationsPlugin.areNotificationsEnabled()`
/// — verified in the installed flutter_local_notifications v19.5.0)
/// and `SettingsScreen._load` reflects it: toggle OFF + hint when
/// the system permission is denied.
///
/// The unit/widget tests drive the REAL plugin path: the Android
/// platform implementation is registered exactly as the app's plugin
/// registrant does on a device
/// (`AndroidFlutterLocalNotificationsPlugin.registerWith()`), the
/// target platform is overridden to Android, and the
/// `dexterous.com/flutter/local_notifications` method channel is
/// mocked. On the old tree there is no `areNotificationsEnabled` at
/// all, so `_load` never consults the system — the toggle stays ON
/// and the hint never appears, and these tests fail.
///
/// ITEM 3 — search partial-results signal (Agent B's open item).
/// `catalog.search` returned no `partial`/`failedSources`, so Search
/// could not show a partial notice like Browse does — a
/// partially-failed search was silent. The fix extends the search
/// record the same way `browsePage` returns
/// `({items, total, hasMore, partial, failedSources})`, reuses the
/// existing `_guardedWithImmediateRetry` (no new retry, no budget
/// timer — Agent B's C3), and shows the same generic partial notice
/// + Retry in Search (no source names, same wording as Browse).
///
/// Fail-on-old proof: revert the lib changes (catalog.dart search
/// record, search.dart notice, new_chapter_notifications.dart +
/// settings.dart) and these tests fail — the record has no partial
/// field (compile error in the catalog tests) and the toggle/notice
/// never reflect the denied/partial state.
///
/// Run with:
///   TMPDIR=~/workspace/.tmp-flutter-seq flutter test test/v152_seq_search_notify_test.dart
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/catalog.dart';
import 'package:xcomix/downloads.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/new_chapter_notifications.dart';
import 'package:xcomix/screens/search.dart';
import 'package:xcomix/screens/settings.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

const _notifyChannel =
    MethodChannel('dexterous.com/flutter/local_notifications');

Manga _title(String title) {
  final slug = title.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-');
  return Manga(
    id: 'katana--$slug',
    slug: slug,
    title: title,
    coverUrl: '',
    status: 'Ongoing',
    type: 'Manga',
    isAdult: false,
  );
}

/// Minimal SourceClient fake with scripted search behaviour.
class _SearchSource implements SourceClient {
  _SearchSource({
    required this.key,
    required this.origin,
    required this.isAdult,
    this.searchFailuresLeft = 0,
    this.searchItems = const [],
  });

  @override
  final String key;
  @override
  final String origin;
  @override
  final bool isAdult;
  @override
  String get defaultType => 'Manga';

  int searchFailuresLeft;
  int searchCalls = 0;
  final List<ListItem> searchItems;

  Never _throw() => throw StateError('fake search failure for $key');

  @override
  Future<List<ListItem>> latest({int page = 1}) async => searchItems;

  @override
  Future<List<ListItem>> popular() async => searchItems;

  @override
  Future<List<ListItem>> completed({int page = 1}) async => searchItems;

  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async {
    searchCalls++;
    if (searchFailuresLeft > 0) {
      searchFailuresLeft--;
      _throw();
    }
    return searchItems;
  }

  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async =>
      searchItems;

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

/// Catalog whose search() is scripted: [partial] per call, and an
/// optional throw for the total-failure widget test.
class _ScriptedSearchCatalog extends CatalogService {
  _ScriptedSearchCatalog({required this.items, this.partial = false});

  final List<Manga> items;
  bool partial;
  bool throwAll = false;
  int searchCalls = 0;

  @override
  Future<
      ({
        List<Manga> items,
        int total,
        bool partial,
        List<String> failedSources,
      })> search(
    String q, {
    int page = 0,
    int limit = 48,
    bool adult = false,
  }) async {
    searchCalls++;
    if (throwAll) throw const CatalogUnavailableException();
    return (
      items: items,
      total: items.length,
      partial: partial,
      failedSources: partial ? const ['katana'] : const <String>[],
    );
  }
}

class _TestStore extends AppStore {
  final CatalogService _fake;
  _TestStore(this._fake);

  @override
  CatalogService get catalog => _fake;
}

class _FakePathProvider extends PathProviderPlatform {
  final String docsPath;
  _FakePathProvider(this.docsPath);

  @override
  Future<String?> getApplicationDocumentsPath() async => docsPath;

  @override
  Future<String?> getTemporaryPath() async => docsPath;
}

/// Register the Android notifications implementation + mock its
/// channel, so `areNotificationsEnabled()` runs the real plugin path
/// on the test host. [enabled] is the scripted answer to
/// `areNotificationsEnabled` (null = the channel returns null).
/// Returns a restore callback: widget tests MUST call it at the end
/// of the test body (before returning) — the binding verifies that
/// no foundation debug variable is still changed when the body ends,
/// and tearDown runs too late for that. It is also registered as a
/// tearDown, so a test that throws mid-way still restores.
void Function() _mockAndroidNotifications(bool? enabled) {
  // The platform instance is `late` with no default: nothing has
  // registered it on the test host until registerWith() runs, so
  // reading the previous value can throw — tolerate that and only
  // restore when there was one.
  FlutterLocalNotificationsPlatform? prevInstance;
  try {
    prevInstance = FlutterLocalNotificationsPlatform.instance;
  } catch (_) {
    prevInstance = null;
  }
  final prevTarget = debugDefaultTargetPlatformOverride;
  debugDefaultTargetPlatformOverride = TargetPlatform.android;
  AndroidFlutterLocalNotificationsPlugin.registerWith();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
    _notifyChannel,
    (call) async {
      if (call.method == 'areNotificationsEnabled') return enabled;
      return null;
    },
  );
  void restore() {
    debugDefaultTargetPlatformOverride = prevTarget;
    if (prevInstance != null) {
      FlutterLocalNotificationsPlatform.instance = prevInstance;
    }
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_notifyChannel, null);
  }

  addTearDown(restore);
  return restore;
}

void main() {
  late Directory tmpDocs;

  setUpAll(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null,
    );
    tmpDocs = await Directory.systemTemp.createTemp('xcomix-v152-seq-');
    PathProviderPlatform.instance = _FakePathProvider(tmpDocs.path);
    await DownloadManager.instance.init();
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
  });

  setUp(() {
    SharedPreferences.setMockInitialValues(
        {NewChapterNotifications.kEnabled: true});
  });

  Future<void> settleProbes(WidgetTester tester) async {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
  }

  Future<void> settleStore(WidgetTester tester, AppStore store) async {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(seconds: 2));
    });
    await tester.pump(const Duration(seconds: 6));
    store.dispose();
  }

  Future<_TestStore> pumpSearch(
    WidgetTester tester, {
    required CatalogService catalog,
  }) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = _TestStore(catalog);
    await store.init();
    await settleProbes(tester);
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: const Scaffold(body: SearchScreen()),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    return store;
  }

  Future<AppStore> pumpSettings(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390 * 3, 3000 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = AppStore();
    await store.init();
    await settleProbes(tester);
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: const SettingsScreen(),
        ),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 300));
      if (find.text('0 B').evaluate().isNotEmpty) break;
    }
    return store;
  }

  /// Let any in-flight probe from init finish, then dispose the store
  /// INSIDE the test body (not in a tearDown): the binding verifies
  /// no timer is pending when the body ends, and the store's
  /// view-event flush timer counts.
  Future<void> settleSettings(WidgetTester tester, AppStore store) async {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(seconds: 2));
    });
    await tester.pump(const Duration(seconds: 6));
    store.dispose();
  }

  /// Value of the notifications toggle (the FIRST Switch in the
  /// Settings list — the 18+ switch comes later).
  // The notify switch is the one in the same tile row as its label
  // (download switches now precede it in Settings, v1.7.7).
  bool notifySwitchValue(WidgetTester tester) {
    final label = find.text('Notify me of new chapters');
    final row = find.ancestor(of: label, matching: find.byType(ListTile)).first;
    return tester
        .widget<Switch>(
            find.descendant(of: row, matching: find.byType(Switch)))
        .value;
  }

  group('item 2 — notification permission vs toggle truth', () {
    test('areNotificationsEnabled() reports a denied permission', () async {
      final restore = _mockAndroidNotifications(false);
      expect(await NewChapterNotifications().areNotificationsEnabled(),
          isFalse);
      restore();
    });

    test('areNotificationsEnabled() reports a granted permission',
        () async {
      final restore = _mockAndroidNotifications(true);
      expect(await NewChapterNotifications().areNotificationsEnabled(),
          isTrue);
      restore();
    });

    test('areNotificationsEnabled() reads a null answer as allowed',
        () async {
      final restore = _mockAndroidNotifications(null);
      expect(await NewChapterNotifications().areNotificationsEnabled(),
          isTrue,
          reason: 'unknown must never flip the toggle off — only a '
              'definite denial may');
      restore();
    });

    testWidgets('denied system permission: toggle OFF + hint', (tester) async {
      // Prefs say ON (fresh-install default), the OS says denied.
      // The old tree shows the toggle ON with the "every 2 hours"
      // subtitle; the new tree shows it OFF with the blocked hint.
      final restore = _mockAndroidNotifications(false);
      final store = await pumpSettings(tester);
      expect(find.text('Notify me of new chapters'), findsOneWidget);
      expect(notifySwitchValue(tester), isFalse,
          reason: 'the toggle must reflect the denied system '
              'permission, not the prefs default');
      expect(
          find.text(
              'Notifications are blocked in system settings — enable them for Omvera, then turn this on again'),
          findsOneWidget);
      expect(
          find.text(
              'Checks your library every 2 hours, even when the app is closed'),
          findsNothing);
      await settleSettings(tester, store);
      restore();
    });

    testWidgets('granted system permission: toggle ON, no hint',
        (tester) async {
      final restore = _mockAndroidNotifications(true);
      final store = await pumpSettings(tester);
      expect(notifySwitchValue(tester), isTrue);
      expect(
          find.text(
              'Notifications are blocked in system settings — enable them for Omvera, then turn this on again'),
          findsNothing);
      expect(
          find.text(
              'Checks your library every 2 hours, even when the app is closed'),
          findsOneWidget);
      await settleSettings(tester, store);
      restore();
    });
  });

  group('item 3 — search partial-results signal', () {
    test('one source failing + one healthy: partial + failedSources',
        () async {
      final oldBackoff = catalogBrowseRetryBackoff;
      catalogBrowseRetryBackoff = Duration.zero;
      try {
        final failing = _SearchSource(
          key: 'katana',
          origin: 'https://mangakatana.com',
          isAdult: false,
          searchFailuresLeft: 99,
        );
        final healthy = _SearchSource(
          key: 'manganato',
          origin: 'https://www.manganato.gg',
          isAdult: false,
          searchItems: [
            const ListItem(
              url: 'https://www.manganato.gg/manga/healthy-one',
              title: 'Healthy One',
            ),
          ],
        );
        final catalog = CatalogService(
          safeSources: [failing, healthy],
          adultSources: const [],
        );
        final r = await catalog.search('one piece');
        expect(r.items.map((m) => m.title), ['Healthy One']);
        expect(r.partial, isTrue,
            reason: 'the healthy results are a partial set');
        expect(r.failedSources, ['katana']);
        expect(failing.searchCalls, 2,
            reason: 'the existing immediate retry still runs once');
        expect(healthy.searchCalls, 1);
      } finally {
        catalogBrowseRetryBackoff = oldBackoff;
      }
    });

    test('all sources failing: still the error state (throw)', () async {
      final oldBackoff = catalogBrowseRetryBackoff;
      catalogBrowseRetryBackoff = Duration.zero;
      try {
        final failing = _SearchSource(
          key: 'katana',
          origin: 'https://mangakatana.com',
          isAdult: false,
          searchFailuresLeft: 99,
        );
        final catalog = CatalogService(
          safeSources: [failing],
          adultSources: const [],
        );
        await expectLater(
          catalog.search('one piece'),
          throwsA(isA<CatalogUnavailableException>()),
        );
      } finally {
        catalogBrowseRetryBackoff = oldBackoff;
      }
    });

    test('clean search: partial false, failedSources empty', () async {
      final healthy = _SearchSource(
        key: 'katana',
        origin: 'https://mangakatana.com',
        isAdult: false,
        searchItems: [
          const ListItem(
            url: 'https://mangakatana.com/manga/healthy-one',
            title: 'Healthy One',
          ),
        ],
      );
      final catalog = CatalogService(
        safeSources: [healthy],
        adultSources: const [],
      );
      final r = await catalog.search('one piece');
      expect(r.items.map((m) => m.title), ['Healthy One']);
      expect(r.partial, isFalse);
      expect(r.failedSources, isEmpty);
    });

    testWidgets('partial search: results render clean, no notice (v1.8.5)',
        (tester) async {
      final catalog = _ScriptedSearchCatalog(
        items: [_title('Partial Hit')],
        partial: true,
      );
      final store = await pumpSearch(tester, catalog: catalog);
      await tester.enterText(find.byType(TextField), 'partial');
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Partial Hit'), findsOneWidget,
          reason: 'the healthy results must still render');
      expect(find.byKey(const Key('search-partial-notice')), findsNothing);
      expect(find.text("Some results couldn't be loaded"), findsNothing);
      expect(find.text('No titles found.'), findsNothing);
      await settleStore(tester, store);
    });

    testWidgets('partial search silently retries and merges (v1.8.5)',
        (tester) async {
      final catalog = _ScriptedSearchCatalog(
        items: [_title('Partial Hit')],
        partial: true,
      );
      final store = await pumpSearch(tester, catalog: catalog);
      await tester.enterText(find.byType(TextField), 'partial');
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Partial Hit'), findsOneWidget);
      expect(find.text('Retry'), findsNothing);
      expect(catalog.searchCalls, 1);
      catalog.partial = false;
      await tester.pump(const Duration(seconds: 11));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      expect(catalog.searchCalls, 2,
          reason: 'silent retry re-runs the query in the background');
      expect(find.text('Partial Hit'), findsOneWidget);
      await settleStore(tester, store);
    });

    testWidgets('clean search: no partial notice', (tester) async {
      final catalog = _ScriptedSearchCatalog(
        items: [_title('Clean Hit')],
        partial: false,
      );
      final store = await pumpSearch(tester, catalog: catalog);
      await tester.enterText(find.byType(TextField), 'clean');
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Clean Hit'), findsOneWidget);
      expect(find.byKey(const Key('search-partial-notice')), findsNothing);
      expect(find.text("Some results couldn't be loaded"), findsNothing);
      await settleStore(tester, store);
    });

    testWidgets('all sources failing: error state, no partial notice',
        (tester) async {
      final catalog = _ScriptedSearchCatalog(items: const [], partial: false)
        ..throwAll = true;
      final store = await pumpSearch(tester, catalog: catalog);
      await tester.enterText(find.byType(TextField), 'nothing');
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Search failed. Check your connection.'),
          findsOneWidget,
          reason: 'a total failure keeps the error state with Retry');
      expect(find.byKey(const Key('search-partial-notice')), findsNothing,
          reason: 'the partial notice is only for results on screen');
      await settleStore(tester, store);
    });
  });
}
