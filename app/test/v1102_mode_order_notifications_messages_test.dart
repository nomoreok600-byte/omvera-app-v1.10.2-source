// v1.10.2: canonical mode order (Anime, Movies, Drama, Manga,
// Novels) everywhere + name-based persistence, notifications
// single-state rendering (no skeleton, spinner cold-only, no
// double load, double-push guard), and the Messages compose FAB
// lifted clear of the floating bottom nav.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/fx.dart';
import 'package:xcomix/novels/media_switcher.dart';
import 'package:xcomix/screens/messages.dart';
import 'package:xcomix/screens/notifications.dart';
import 'package:xcomix/screens/onboarding.dart';
import 'package:xcomix/search_ui.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

import 'audit_part2_harness.dart';

const _order = ['Anime', 'Movies', 'Drama', 'Manga', 'Novels'];

Future<AppStore> _realStore(Map<String, Object> prefs) async {
  SharedPreferences.setMockInitialValues(prefs);
  final store = AppStore();
  await store.init();
  return store;
}

Widget _app(AppStore store, Widget home) =>
    ChangeNotifierProvider<AppStore>.value(
      value: store,
      child: MaterialApp(theme: XcomixTheme.themeFor(false), home: home),
    );

void _phone(WidgetTester tester, [Size size = const Size(390, 844)]) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
}

void main() {
  group('mode order', () {
    test('enums are Anime, Movies, Drama, Manga, Novels', () {
      expect(MediaMode.values.map((m) => m.name),
          ['anime', 'movies', 'drama', 'manga', 'novels']);
      expect(SearchMode.values.map((m) => m.name),
          ['anime', 'movies', 'drama', 'manga', 'novels']);
      expect(kMediaSwitcherOrder.map((e) => e.$3), _order);
      expect(kMediaSwitcherOrder.map((e) => e.$1), MediaMode.values);
    });

    test('persisted mode is by name: reorder cannot remap users', () async {
      for (final mode in MediaMode.values) {
        final store = await _realStore({'xcomix_media_mode': mode.name});
        expect(store.media, mode, reason: 'stored ${mode.name}');
      }
      // Legacy encoding: Manga was an absent key.
      expect((await _realStore({})).media, MediaMode.manga);
      // Switching persists the name explicitly, Manga included.
      final store = await _realStore({});
      await store.setMediaMode(MediaMode.drama);
      var prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('xcomix_media_mode'), 'drama');
      await store.setMediaMode(MediaMode.manga);
      prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('xcomix_media_mode'), 'manga');
      expect((await _realStore({'xcomix_media_mode': 'manga'})).media,
          MediaMode.manga);
    });

    testWidgets('switcher order, no overflow at 320dp, tap switches',
        (tester) async {
      _phone(tester, const Size(320, 640));
      final store = await tester.runAsync(() => _realStore({}));
      await tester.pumpWidget(_app(
        store!,
        const Scaffold(
          body: Padding(
            padding: EdgeInsets.all(16),
            child: MediaSwitcher(),
          ),
        ),
      ));
      await tester.pump();
      expect(tester.takeException(), isNull);
      final xs = [for (final l in _order) tester.getCenter(find.text(l)).dx];
      expect(xs, orderedEquals([...xs]..sort()),
          reason: 'labels left-to-right: $_order');
      await tester.tap(find.byKey(const Key('media-switcher-drama')));
      await tester.pump();
      expect(store.media, MediaMode.drama);
      await tester.tap(find.byKey(const Key('media-switcher-anime')));
      await tester.pump();
      expect(store.media, MediaMode.anime);
    });

    testWidgets('guide first-page chips in canonical order', (tester) async {
      _phone(tester);
      final store = await tester.runAsync(() => _realStore({}));
      await tester
          .pumpWidget(_app(store!, const OnboardingScreen(firstRun: false)));
      await tester.pump(const Duration(milliseconds: 500));
      // Chips wrap; reading order = row by row, left to right.
      final pos = {
        for (final l in _order) l: tester.getTopLeft(find.text(l)),
      };
      final sorted = [..._order]..sort((a, b) {
          final dy = pos[a]!.dy.compareTo(pos[b]!.dy);
          return dy != 0 ? dy : pos[a]!.dx.compareTo(pos[b]!.dx);
        });
      expect(sorted, _order);
    });
  });

  group('notifications single state', () {
    const stateKeys = [
      'notifications-state-sign-in',
      'notifications-state-loading',
      'notifications-state-error',
      'notifications-state-empty',
      'notifications-state-list',
    ];

    void expectOnlyState(WidgetTester tester, String key) {
      for (final k in stateKeys) {
        expect(find.byKey(Key(k)), k == key ? findsOneWidget : findsNothing,
            reason: 'exactly one state: $key');
      }
      expect(find.byType(ShimmerBox), findsNothing,
          reason: 'no skeleton in notifications');
      expect(find.byType(AnimatedSwitcher), findsNothing);
      expect(find.text('Notifications'), findsOneWidget,
          reason: 'single title');
    }

    Future<void> pump(WidgetTester tester, Widget screen) async {
      _phone(tester);
      await tester.pumpWidget(_app(auditSignedInStore(), screen));
      await tester.pump();
    }

    testWidgets('loading: spinner only, then empty only, one fetch',
        (tester) async {
      final completer = Completer<List<NotificationItem>>();
      var fetches = 0;
      await pump(
        tester,
        NotificationsScreen(fetchNotifications: () {
          fetches++;
          return completer.future;
        }),
      );
      expectOnlyState(tester, 'notifications-state-loading');
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      completer.complete([]);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expectOnlyState(tester, 'notifications-state-empty');
      expect(find.byType(CircularProgressIndicator), findsNothing);
      // Double-load regression: settling must not refetch and
      // flip empty -> loading -> empty.
      await tester.pump(const Duration(seconds: 1));
      expect(fetches, 1);
      expectOnlyState(tester, 'notifications-state-empty');
    });

    testWidgets('error: error state only', (tester) async {
      await pump(
        tester,
        NotificationsScreen(
            fetchNotifications: () async => throw Exception('down')),
      );
      await tester.pump(const Duration(milliseconds: 300));
      expectOnlyState(tester, 'notifications-state-error');
      expect(find.textContaining("aren't available"), findsOneWidget);
    });

    testWidgets('list: list only, with group header', (tester) async {
      await pump(
        tester,
        NotificationsScreen(
          fetchNotifications: () async => [
            NotificationItem(
              id: '1',
              type: 'message',
              title: 'Title 1',
              body: 'Body 1',
              createdAt: DateTime.now().toIso8601String(),
            ),
          ],
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      expectOnlyState(tester, 'notifications-state-list');
      expect(find.text('Title 1'), findsOneWidget);
      expect(find.text('Today'), findsOneWidget);
    });

    testWidgets('double push stacks exactly one screen', (tester) async {
      _phone(tester);
      final store = await tester.runAsync(() => _realStore({}));
      late BuildContext ctx;
      await tester.pumpWidget(_app(
        store!,
        Builder(builder: (context) {
          ctx = context;
          return const Scaffold(body: Text('home'));
        }),
      ));
      unawaited(pushNotifications(ctx, false));
      unawaited(pushNotifications(ctx, false));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(NotificationsScreen), findsOneWidget);
      expect(find.text('Notifications'), findsOneWidget);
      expectOnlyState(tester, 'notifications-state-sign-in');
    });
  });

  group('messages compose FAB', () {
    testWidgets('pencil FAB sits above the floating bottom nav',
        (tester) async {
      _phone(tester);
      await tester.pumpWidget(_app(
        auditSignedInStore(),
        Scaffold(
          extendBody: true,
          body: MessagesScreen(
            showAppBar: false,
            fetchConversations: () async => [
              Conversation(
                userId: '2',
                username: 'alice',
                avatarUrl: '',
                lastBody: 'hi',
                lastAt: '',
                lastFromMe: false,
                unread: 0,
              ),
            ],
          ),
          bottomNavigationBar: GlassNavBar(index: 2, onTap: (_) {}),
        ),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      final fab = find.byKey(const Key('messages-compose-fab'));
      expect(fab, findsOneWidget);
      final fabRect = tester.getRect(fab);
      final navRect = tester.getRect(find.byType(GlassNavBar));
      expect(fabRect.bottom, lessThanOrEqualTo(navRect.top),
          reason: 'FAB $fabRect must clear nav $navRect');
      // And it is actually tappable (not covered by the nav).
      await tester.tap(fab);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('New message'), findsWidgets);
    });
  });
}
