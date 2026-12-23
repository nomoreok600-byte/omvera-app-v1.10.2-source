// v1.8.5 notifications: clear-all actually clears (UI + badge
// signal), swipe delete, mark-all, tap routing per type, and the
// new-chapter checker dedup / no-flood baseline rules.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/new_chapter_checker.dart';
import 'package:xcomix/new_chapter_notifications.dart';
import 'package:xcomix/screens/messages.dart';
import 'package:xcomix/screens/notifications.dart';
import 'package:xcomix/screens/social.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

import 'audit_part2_harness.dart';

NotificationItem _n(String id, String type, {bool read = false}) =>
    NotificationItem(
      id: id,
      type: type,
      title: 'Title $id',
      body: 'Body $id',
      read: read,
      mangaKey: type == 'new_chapter' ? 'katana--one-piece' : '',
      chapterKey: type == 'new_chapter' ? 'ch-12' : '',
    );

class _MemStore implements LastKnownChapterStore {
  final Map<String, Chapter> map = {};
  @override
  String? lastKnownNumber(String mangaId) => map[mangaId]?.number;
  @override
  String? lastKnownId(String mangaId) => map[mangaId]?.id;
  @override
  Future<void> saveLastKnown(Manga manga, Chapter chapter) async {
    map[manga.id] = chapter;
  }
}

Manga _manga(String id) => Manga(
      id: id,
      slug: id,
      title: 'Series $id',
      coverUrl: '',
      status: 'Ongoing',
      type: 'Manga',
      isAdult: false,
    );

Chapter _ch(String n) =>
    Chapter(id: 'ch-$n', mangaId: 'm', number: n, title: '');

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null,
    );
    for (final family in ['Roboto', 'MaterialIcons']) {
      final loader = FontLoader(family);
      final files = family == 'Roboto'
          ? [
              'test/fonts/Roboto-Regular.ttf',
              'test/fonts/Roboto-Medium.ttf',
              'test/fonts/Roboto-Bold.ttf',
            ]
          : ['test/fonts/MaterialIcons-Regular.otf'];
      for (final file in files) {
        final bytes = await File(file).readAsBytes();
        loader.addFont(Future.value(ByteData.view(bytes.buffer)));
      }
      await loader.load();
    }
    HttpOverrides.global = AuditHttpOverrides();
  });

  tearDownAll(() => HttpOverrides.global = null);

  Future<AuditStore> pumpNotifs(
    WidgetTester tester, {
    required List<NotificationItem> items,
    Future<int> Function()? clearAll,
    Future<void> Function(String)? deleteOne,
    Future<void> Function()? markAll,
  }) async {
    auditSetPhone(tester);
    final store = auditSignedInStore();
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: NotificationsScreen(
            fetchNotifications: () async => items,
            clearAllNotifications: clearAll,
            deleteNotification: deleteOne,
            markAllRead: markAll,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    return store;
  }

  testWidgets('clear all empties list and bumps badge signal', (tester) async {
    var cleared = 0;
    final store = await pumpNotifs(
      tester,
      items: [_n('1', 'message'), _n('2', 'post_like'), _n('3', 'new_chapter')],
      clearAll: () async {
        cleared = 3;
        return 3;
      },
    );
    expect(find.text('Title 1'), findsOneWidget);
    final before = store.notificationsChanged.value;
    await tester.tap(find.byKey(const Key('notifications-clear-all')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Clear all notifications?'), findsOneWidget);
    await tester.tap(find.byKey(const Key('notifications-clear-confirm')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    expect(cleared, 3);
    expect(find.text('Title 1'), findsNothing);
    expect(find.textContaining('No notifications yet'), findsOneWidget);
    expect(store.notificationsChanged.value, greaterThan(before),
        reason: 'bell badge must re-sync to zero immediately');
  });

  testWidgets('clear all failure restores list', (tester) async {
    await pumpNotifs(
      tester,
      items: [_n('1', 'message')],
      clearAll: () async => throw Exception('down'),
    );
    await tester.tap(find.byKey(const Key('notifications-clear-all')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byKey(const Key('notifications-clear-confirm')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Title 1'), findsOneWidget,
        reason: 'never show a fake empty list');
    expect(find.textContaining('Could not clear'), findsOneWidget);
  });

  testWidgets('swipe deletes one notification', (tester) async {
    String? deleted;
    await pumpNotifs(
      tester,
      items: [_n('1', 'message'), _n('2', 'post_like')],
      deleteOne: (id) async => deleted = id,
    );
    await tester.drag(find.text('Title 1'), const Offset(-400, 0));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    expect(deleted, '1');
    expect(find.text('Title 1'), findsNothing);
    expect(find.text('Title 2'), findsOneWidget);
  });

  testWidgets('mark all read clears unread dots and bumps badge',
      (tester) async {
    var marked = false;
    final store = await pumpNotifs(
      tester,
      items: [_n('1', 'message'), _n('2', 'post_like')],
      markAll: () async => marked = true,
    );
    expect(find.text('Mark all read'), findsOneWidget);
    await tester.tap(find.text('Mark all read'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(marked, isTrue);
    expect(find.text('Mark all read'), findsNothing);
    expect(store.notificationsChanged.value, greaterThan(0));
  });

  testWidgets('message notification tap opens Messages', (tester) async {
    await pumpNotifs(tester, items: [_n('1', 'message', read: true)]);
    await tester.tap(find.text('Title 1'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(MessagesScreen), findsOneWidget);
  });

  testWidgets('post_like notification tap opens Social Community',
      (tester) async {
    await pumpNotifs(tester, items: [_n('1', 'post_like', read: true)]);
    await tester.tap(find.text('Title 1'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(SocialScreen), findsOneWidget);
  });

  test('checker: first run baselines silently, no flood', () async {
    final store = _MemStore();
    final notified = <String>[];
    final result = await NewChapterChecker().check(
      titles: [_manga('a'), _manga('b'), _manga('c')],
      fetchChapters: (m) async => [_ch('1'), _ch('2')],
      lastKnown: store,
      onNewChapter: (m, c) async => notified.add(m.id),
    );
    expect(result.baselined, 3);
    expect(notified, isEmpty);
  });

  test('checker: new chapter notifies once, re-check dedups', () async {
    final store = _MemStore();
    var latest = '2';
    final notified = <String>[];
    Future<NewChapterCheckResult> run() => NewChapterChecker().check(
          titles: [_manga('a')],
          fetchChapters: (m) async => [_ch('1'), _ch(latest)],
          lastKnown: store,
          onNewChapter: (m, c) async => notified.add('${m.id}:${c.number}'),
        );
    await run(); // baseline at 2
    latest = '3';
    final r2 = await run();
    expect(r2.notified.length, 1);
    expect(notified, ['a:3']);
    final r3 = await run(); // same chapter again
    expect(r3.notified, isEmpty);
    expect(notified, ['a:3'], reason: 'no duplicates on re-check');
  });

  test('checker: one poison title does not starve the rest', () async {
    final store = _MemStore();
    store.map['b'] = _ch('1');
    final notified = <String>[];
    final result = await NewChapterChecker().check(
      titles: [_manga('poison'), _manga('b')],
      fetchChapters: (m) async {
        if (m.id == 'poison') throw Exception('source down');
        return [_ch('1'), _ch('2')];
      },
      lastKnown: store,
      onNewChapter: (m, c) async => notified.add(m.id),
    );
    expect(result.failed, 1);
    expect(notified, ['b']);
  });

  test('foreground check throttles to hourly and stamps last check', () async {
    SharedPreferences.setMockInitialValues({
      NewChapterNotifications.kEnabled: true,
    });
    final service = NewChapterNotifications();
    await service.runForegroundCheckIfDue();
    final prefs = await SharedPreferences.getInstance();
    final first = prefs.getInt(NewChapterNotifications.kLastCheckAt);
    expect(first, isNotNull);
    await service.runForegroundCheckIfDue();
    expect(prefs.getInt(NewChapterNotifications.kLastCheckAt), first,
        reason: 'second call inside the hour is a no-op');
  });
}
