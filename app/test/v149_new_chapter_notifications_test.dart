// v1.4.9 regression tests — local new-chapter notifications
// (item 13). Local only: no server, no Firebase/FCM. A periodic
// background task checks the user's bookmarked titles and shows a
// local notification when a newer chapter appears.
//
// What is pinned here:
// - the checker rules (NewChapterChecker): first run baselines
//   silently, a newer chapter notifies once, a re-run never
//   re-notifies, a failed fetch never crashes the run, the per-run
//   caps (max titles, deadline) are respected;
// - the toggle (NewChapterNotifications.setEnabled): on schedules
//   the periodic work, off cancels it, a denied permission schedules
//   nothing and leaves the toggle off, without crashing;
// - the watched-title set (guest bookmarks + cached server library,
//   de-duplicated, current-mode only);
// - the tap payload round-trip and the stable notification id.
//
// Run with: flutter test test/v149_new_chapter_notifications_test.dart
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/new_chapter_checker.dart';
import 'package:xcomix/new_chapter_notifications.dart';
import 'package:xcomix/sources/common.dart';

class _MemoryLastKnown implements LastKnownChapterStore {
  final numbers = <String, String>{};
  final ids = <String, String>{};

  @override
  String? lastKnownNumber(String mangaId) => numbers[mangaId];

  @override
  String? lastKnownId(String mangaId) => ids[mangaId];

  @override
  Future<void> saveLastKnown(Manga manga, Chapter chapter) async {
    numbers[manga.id] = chapter.number;
    ids[manga.id] = chapter.id;
  }
}

class _FakeScheduler implements BackgroundWorkScheduler {
  int registered = 0;
  int cancelled = 0;
  Duration? lastFrequency;

  @override
  Future<void> registerPeriodic({
    required String uniqueName,
    required String taskName,
    required Duration frequency,
  }) async {
    registered++;
    lastFrequency = frequency;
  }

  @override
  Future<void> cancel(String uniqueName) async {
    cancelled++;
  }
}

Manga _manga(String slug, String title, {bool adult = false}) => makeManga(
      source: adult ? 'buddy' : 'katana',
      sourceUrl: 'https://up-fake.invalid/manga/$slug',
      title: title,
      coverUrl: '',
      isAdult: adult,
    );

Chapter _ch(String mangaId, String number) => Chapter(
      id: '$mangaId--c$number',
      mangaId: mangaId,
      number: number,
      title: 'Chapter $number',
    );

void main() {
  setUpAll(() {
    SharedPreferences.setMockInitialValues({});
  });

  // -------------------------------------------------------------------------
  // Checker rules.
  // -------------------------------------------------------------------------
  test('first run baselines silently: no notification, last-known saved',
      () async {
    final manga = _manga('alpha', 'Alpha Title');
    final known = _MemoryLastKnown();
    final notified = <({Manga manga, Chapter chapter})>[];
    final result = await NewChapterChecker().check(
      titles: [manga],
      fetchChapters: (_) async => [_ch('katana--alpha', '1')],
      lastKnown: known,
      onNewChapter: (m, c) async => notified.add((manga: m, chapter: c)),
    );
    expect(notified, isEmpty);
    expect(result.baselined, 1);
    expect(result.notified, isEmpty);
    expect(known.lastKnownNumber(manga.id), '1');
  });

  test('newer chapter notifies once and updates last-known', () async {
    final manga = _manga('alpha', 'Alpha Title');
    final known = _MemoryLastKnown();
    known.numbers[manga.id] = '5';
    known.ids[manga.id] = 'katana--alpha--c5';
    final notified = <({Manga manga, Chapter chapter})>[];
    final result = await NewChapterChecker().check(
      titles: [manga],
      fetchChapters: (_) async =>
          [_ch('katana--alpha', '5'), _ch('katana--alpha', '6')],
      lastKnown: known,
      onNewChapter: (m, c) async => notified.add((manga: m, chapter: c)),
    );
    expect(notified.length, 1);
    expect(notified.first.manga.title, 'Alpha Title');
    expect(notified.first.chapter.number, '6');
    expect(result.notified.length, 1);
    expect(known.lastKnownNumber(manga.id), '6');
  });

  test('no new chapter: no notification', () async {
    final manga = _manga('alpha', 'Alpha Title');
    final known = _MemoryLastKnown();
    known.numbers[manga.id] = '6';
    known.ids[manga.id] = 'katana--alpha--c6';
    final notified = <({Manga manga, Chapter chapter})>[];
    await NewChapterChecker().check(
      titles: [manga],
      fetchChapters: (_) async => [_ch('katana--alpha', '6')],
      lastKnown: known,
      onNewChapter: (m, c) async => notified.add((manga: m, chapter: c)),
    );
    expect(notified, isEmpty);
  });

  test('re-run does not re-notify for the same chapter', () async {
    final manga = _manga('alpha', 'Alpha Title');
    final known = _MemoryLastKnown();
    known.numbers[manga.id] = '5';
    known.ids[manga.id] = 'katana--alpha--c5';
    final notified = <({Manga manga, Chapter chapter})>[];
    Future<List<Chapter>> fetch(Manga _) async =>
        [_ch('katana--alpha', '5'), _ch('katana--alpha', '6')];
    Future<void> onNew(Manga m, Chapter c) async =>
        notified.add((manga: m, chapter: c));
    await NewChapterChecker()
        .check(titles: [manga], fetchChapters: fetch, lastKnown: known, onNewChapter: onNew);
    expect(notified.length, 1);
    await NewChapterChecker()
        .check(titles: [manga], fetchChapters: fetch, lastKnown: known, onNewChapter: onNew);
    expect(notified.length, 1, reason: 'second run must not notify again');
  });

  test('older latest chapter never notifies and never moves the baseline back',
      () async {
    final manga = _manga('alpha', 'Alpha Title');
    final known = _MemoryLastKnown();
    known.numbers[manga.id] = '10';
    known.ids[manga.id] = 'katana--alpha--c10';
    final notified = <({Manga manga, Chapter chapter})>[];
    await NewChapterChecker().check(
      titles: [manga],
      fetchChapters: (_) async => [_ch('katana--alpha', '9')],
      lastKnown: known,
      onNewChapter: (m, c) async => notified.add((manga: m, chapter: c)),
    );
    expect(notified, isEmpty);
    expect(known.lastKnownNumber(manga.id), '10');
  });

  test('a failing title does not stop the other titles', () async {
    final bad = _manga('bad', 'Bad Title');
    final good = _manga('good', 'Good Title');
    final known = _MemoryLastKnown();
    known.numbers[bad.id] = '1';
    known.numbers[good.id] = '1';
    final notified = <({Manga manga, Chapter chapter})>[];
    final result = await NewChapterChecker().check(
      titles: [bad, good],
      fetchChapters: (m) async {
        if (m.id == bad.id) throw Exception('source down');
        return [_ch('katana--good', '1'), _ch('katana--good', '2')];
      },
      lastKnown: known,
      onNewChapter: (m, c) async => notified.add((manga: m, chapter: c)),
    );
    expect(result.failed, 1);
    expect(result.checked, 1);
    expect(notified.length, 1);
    expect(notified.first.manga.title, 'Good Title');
  });

  test('deadline and max-titles caps are respected', () async {
    final titles = [
      for (var i = 0; i < 25; i++) _manga('t$i', 'Title $i'),
    ];
    final known = _MemoryLastKnown();
    var fetched = 0;
    final capped = await NewChapterChecker().check(
      titles: titles,
      fetchChapters: (_) async {
        fetched++;
        return [_ch('katana--x', '1')];
      },
      lastKnown: known,
      onNewChapter: (_, __) async {},
    );
    expect(capped.checked, NewChapterNotifications.maxTitlesPerRun);
    expect(fetched, NewChapterNotifications.maxTitlesPerRun);

    final pastDeadline = await NewChapterChecker().check(
      titles: titles,
      fetchChapters: (_) async => [_ch('katana--x', '1')],
      lastKnown: _MemoryLastKnown(),
      onNewChapter: (_, __) async {},
      deadline: DateTime.now().subtract(const Duration(seconds: 1)),
    );
    expect(pastDeadline.checked, 0);
  });

  test('latest chapter is the last one; numeric order beats string order',
      () async {
    expect(NewChapterChecker.latestChapter([]), isNull);
    final chapters = [_ch('m', '2'), _ch('m', '10'), _ch('m', '9')];
    expect(NewChapterChecker.latestChapter(chapters)!.number, '9',
        reason: 'lists are oldest -> newest, so the last row wins');
    expect(
        NewChapterChecker.isNewer(_ch('m', '10'),
            knownNumber: '9', knownId: 'm--c9'),
        isTrue);
    expect(
        NewChapterChecker.isNewer(_ch('m', '9'),
            knownNumber: '10', knownId: 'm--c10'),
        isFalse);
    // First sighting is never "newer" — it baselines.
    expect(
        NewChapterChecker.isNewer(_ch('m', '1')),
        isFalse);
  });

  // -------------------------------------------------------------------------
  // Toggle / scheduler / permission.
  // -------------------------------------------------------------------------
  test('toggle on schedules periodic work; toggle off cancels it', () async {
    await (await SharedPreferences.getInstance()).clear();
    final scheduler = _FakeScheduler();
    final service = NewChapterNotifications(
      scheduler: scheduler,
      permissionRequester: () async => true,
    );
    expect(await service.isEnabled(), isTrue,
        reason: 'default is on');
    expect(await service.setEnabled(true), isTrue);
    expect(scheduler.registered, 1);
    expect(scheduler.lastFrequency, const Duration(hours: 2));
    expect(await service.setEnabled(false), isFalse);
    expect(scheduler.cancelled, 1);
    expect(await service.isEnabled(), isFalse);
  });

  test('permission denied: no work scheduled, toggle stays off, no crash',
      () async {
    await (await SharedPreferences.getInstance()).clear();
    final scheduler = _FakeScheduler();
    final service = NewChapterNotifications(
      scheduler: scheduler,
      permissionRequester: () async => false,
    );
    expect(await service.setEnabled(true), isFalse);
    expect(scheduler.registered, 0);
    expect(scheduler.cancelled, 1,
        reason: 'any previously scheduled work is cancelled');
    expect(await service.isEnabled(), isFalse);
  });

  // -------------------------------------------------------------------------
  // Watched titles, payload, ids, prefs store.
  // -------------------------------------------------------------------------
  test('watched titles: guest + server, de-duplicated, current mode only',
      () async {
    final safe = _manga('safe-1', 'Safe One');
    final adult = _manga('adult-1', 'Adult One', adult: true);
    final prefs = await SharedPreferences.getInstance();
    await prefs.clear();
    await prefs.setStringList(
        'xcomix_guest_bookmarks', [jsonEncode(safe.toJson())]);
    await prefs.setString(
        'xcomix_cached_server_library',
        jsonEncode([
          LibraryEntry(id: safe.id, status: 'reading', manga: safe).toJson(),
          LibraryEntry(id: adult.id, status: 'reading', manga: adult)
              .toJson(),
        ]));
    // Safe mode (no xcomix_adult pref): only the safe title, once.
    var watched = NewChapterNotifications.watchedTitles(prefs);
    expect(watched.map((m) => m.id), [safe.id]);
    // Adult mode: only the adult title.
    await prefs.setString('xcomix_adult', '1');
    watched = NewChapterNotifications.watchedTitles(prefs);
    expect(watched.map((m) => m.id), [adult.id]);
  });

  test('tap payload round-trips; corrupt payload yields null', () {
    final manga = _manga('alpha', 'Alpha Title');
    final chapter = _ch(manga.id, '7');
    final payload = NewChapterNotifications.payloadFor(manga, chapter);
    final back = NewChapterNotifications.mangaFromPayload(payload);
    expect(back, isNotNull);
    expect(back!.id, manga.id);
    expect(back.title, 'Alpha Title');
    expect(back.source, 'katana');
    expect(back.isAdult, isFalse);
    expect(NewChapterNotifications.mangaFromPayload(null), isNull);
    expect(NewChapterNotifications.mangaFromPayload('not json'), isNull);
    expect(NewChapterNotifications.mangaFromPayload('{}'), isNotNull);
  });

  test('notification ids are stable per title', () {
    final a = NewChapterNotifications.notificationIdFor('katana--alpha');
    final b = NewChapterNotifications.notificationIdFor('katana--alpha');
    final c = NewChapterNotifications.notificationIdFor('katana--beta');
    expect(a, b);
    expect(a, isNot(c));
    expect(a, greaterThanOrEqualTo(0));
  });

  test('prefs last-known store round-trips', () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.clear();
    final store = PrefsLastKnownStore(prefs);
    final manga = _manga('alpha', 'Alpha Title');
    expect(store.lastKnownNumber(manga.id), isNull);
    await store.saveLastKnown(manga, _ch(manga.id, '4'));
    expect(store.lastKnownNumber(manga.id), '4');
    expect(store.lastKnownId(manga.id), '${manga.id}--c4');
    // A fresh store over the same prefs still reads it back.
    final store2 = PrefsLastKnownStore(prefs);
    expect(store2.lastKnownNumber(manga.id), '4');
  });
}
