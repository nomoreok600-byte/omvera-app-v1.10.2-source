// New-chapter detection (v1.4.9, item 13): pure logic, no plugins.
//
// The background worker and the Settings "Check now" action both run
// through [NewChapterChecker.check]: for each watched title it fetches
// the chapter list, takes the latest chapter (lists are oldest ->
// newest), and compares it with the stored last-known chapter for
// that title. A newer chapter triggers [onNewChapter] once; the
// last-known chapter is then updated so a re-run never re-notifies
// for the same chapter.
//
// Deliberately plugin-free so the rules are unit-testable without a
// device: the fetcher, the last-known store and the notifier are all
// injected. The worker in new_chapter_notifications.dart wires the
// real catalog, SharedPreferences and flutter_local_notifications.
import '../models.dart';
import 'package:flutter/foundation.dart';
import '../sources/common.dart';

/// Fetches a title's chapter list (oldest -> newest).
typedef ChapterListFetcher = Future<List<Chapter>> Function(Manga manga);

/// Where the last-known chapter per title lives.
abstract class LastKnownChapterStore {
  /// Stored latest chapter number for [mangaId], or null if the title
  /// has never been checked.
  String? lastKnownNumber(String mangaId);

  /// Stored latest chapter id for [mangaId], or null if never checked.
  String? lastKnownId(String mangaId);

  /// Remember [chapter] as the latest known chapter for [manga].
  Future<void> saveLastKnown(Manga manga, Chapter chapter);
}

class NewChapterCheckResult {
  /// Titles whose chapter list fetched successfully.
  final int checked;

  /// Titles whose fetch threw or timed out (retried next run).
  final int failed;

  /// Titles seen for the first time: stored silently, NOT notified.
  /// A first run must never notify for every bookmarked title at
  /// once — it baselines, and only later chapters notify.
  final int baselined;

  /// Titles with a newer chapter, in the order they were notified.
  final List<({Manga manga, Chapter chapter})> notified;

  const NewChapterCheckResult({
    required this.checked,
    required this.failed,
    required this.baselined,
    required this.notified,
  });
}

class NewChapterChecker {
  /// Latest chapter of a list: the last chapter with a number; an
  /// empty list has no latest chapter.
  static Chapter? latestChapter(List<Chapter> chapters) {
    for (var i = chapters.length - 1; i >= 0; i--) {
      if (chapters[i].number.trim().isNotEmpty) return chapters[i];
    }
    return chapters.isEmpty ? null : chapters.last;
  }

  /// True when [latest] is newer than the stored chapter. A title
  /// with nothing stored is NOT newer — it baselines (see
  /// [NewChapterCheckResult.baselined]). Numbers compare numerically
  /// ("2" < "10"); when either number is missing or non-numeric, a
  /// different chapter id counts as newer.
  static bool isNewer(
    Chapter latest, {
    String? knownNumber,
    String? knownId,
  }) {
    if (knownNumber == null && knownId == null) return false;
    if (knownNumber != null &&
        knownNumber.isNotEmpty &&
        latest.number.isNotEmpty) {
      return compareChapterNumbers(latest.number, knownNumber) > 0;
    }
    return latest.id != knownId;
  }

  /// Check [titles] for new chapters.
  ///
  /// - [maxTitles] caps how many titles one run touches (the worker
  ///   must stay cheap); [perTitleTimeout] bounds a single fetch
  ///   (the catalog's activity-bounded fetches can still stack
  ///   fallbacks, so the timeout is the hard ceiling); [deadline]
  ///   stops the run early when the worker's total budget is spent.
  /// - A failed fetch is counted in [NewChapterCheckResult.failed]
  ///   and never throws: the title is simply retried next run, with
  ///   nothing shown to the user.
  Future<NewChapterCheckResult> check({
    required List<Manga> titles,
    required ChapterListFetcher fetchChapters,
    required LastKnownChapterStore lastKnown,
    required Future<void> Function(Manga manga, Chapter chapter)
        onNewChapter,
    int maxTitles = 20,
    Duration perTitleTimeout = const Duration(seconds: 60),
    DateTime? deadline,
  }) async {
    final notified = <({Manga manga, Chapter chapter})>[];
    var checked = 0;
    var failed = 0;
    var baselined = 0;
    for (final manga in titles.take(maxTitles)) {
      if (deadline != null && DateTime.now().isAfter(deadline)) break;
      List<Chapter> chapters;
      try {
        chapters =
            await fetchChapters(manga).timeout(perTitleTimeout);
      } catch (_) {
        failed++;
        continue;
      }
      checked++;
      final latest = latestChapter(chapters);
      if (latest == null) continue;
      final knownNumber = lastKnown.lastKnownNumber(manga.id);
      final knownId = lastKnown.lastKnownId(manga.id);
      if (knownNumber == null && knownId == null) {
        await lastKnown.saveLastKnown(manga, latest);
        baselined++;
        continue;
      }
      if (isNewer(latest,
          knownNumber: knownNumber, knownId: knownId)) {
        // Per-title guard (v1.8.2): a throwing notifier must not
        // abort the whole run or leave this title to re-notify
        // forever — baseline is saved either way.
        try {
          await onNewChapter(manga, latest);
          notified.add((manga: manga, chapter: latest));
        } catch (_) {
          failed++;
        } finally {
          try {
            await lastKnown.saveLastKnown(manga, latest);
          } catch (e) { debugPrint('ignored error: $e'); }
        }
      } else if (knownNumber != null &&
          latest.number.isNotEmpty &&
          compareChapterNumbers(latest.number, knownNumber) == 0 &&
          latest.id != knownId) {
        // Same chapter number, new id (the chapter was re-hosted):
        // move the baseline so it can never re-notify, without
        // notifying for a chapter the user already knew about.
        await lastKnown.saveLastKnown(manga, latest);
      }
    }
    return NewChapterCheckResult(
      checked: checked,
      failed: failed,
      baselined: baselined,
      notified: notified,
    );
  }
}
