import 'models.dart';
import 'sources/common.dart';

/// Explicit per-series read marks (v1.7.7).
///
/// The app previously had no per-chapter read flag: the reader stored
/// only the last-read chapter locally, plus (when signed in) one
/// server-history row per opened chapter. This model is the explicit
/// local overlay on top of that history:
///  * [readIds]/[readNumbers] — chapters the user marked read (or
///    opened in the reader, which records the same mark).
///  * [unreadIds]/[unreadNumbers] — explicit "not read" overrides.
///    An unread override always wins over history, so marking a
///    chapter unread dims/undims it immediately without deleting the
///    server-history row (there is no history-delete API, and the
///    history tab keeps its record).
/// Numbers ride along with ids so the same chapter still matches when
/// a series is opened from another copy whose chapter ids differ.
class ReadMarks {
  final Set<String> readIds;
  final Set<String> unreadIds;
  final Set<String> readNumbers;
  final Set<String> unreadNumbers;

  const ReadMarks({
    this.readIds = const {},
    this.unreadIds = const {},
    this.readNumbers = const {},
    this.unreadNumbers = const {},
  });

  factory ReadMarks.fromJson(Map<String, dynamic> j) => ReadMarks(
        readIds: _strings(j['read_ids']),
        unreadIds: _strings(j['unread_ids']),
        readNumbers: _strings(j['read_numbers']),
        unreadNumbers: _strings(j['unread_numbers']),
      );

  static Set<String> _strings(dynamic v) =>
      v is List ? v.map((e) => '$e').where((e) => e.isNotEmpty).toSet() : {};

  Map<String, dynamic> toJson() => {
        'read_ids': readIds.toList()..sort(),
        'unread_ids': unreadIds.toList()..sort(),
        'read_numbers': readNumbers.toList()..sort(),
        'unread_numbers': unreadNumbers.toList()..sort(),
      };

  bool get isEmpty =>
      readIds.isEmpty &&
      unreadIds.isEmpty &&
      readNumbers.isEmpty &&
      unreadNumbers.isEmpty;

  static String numberKey(Chapter c) {
    final n = c.number.isNotEmpty ? c.number : chapterNumberFromId(c.id);
    return n.isEmpty ? '' : normalizeChapterNumber(n);
  }

  /// Explicit mark for [c]: true = read, false = unread, null = no
  /// explicit mark (fall back to history).
  bool? explicitFor(Chapter c) {
    // Id marks win over number marks (v1.8.2): a number mark is the
    // cross-copy fallback and must not override this copy's own
    // explicit mark (duplicate numbers/volume resets).
    if (unreadIds.contains(c.id)) return false;
    if (readIds.contains(c.id)) return true;
    final n = numberKey(c);
    if (n.isNotEmpty && unreadNumbers.contains(n)) return false;
    if (n.isNotEmpty && readNumbers.contains(n)) return true;
    return null;
  }

  ReadMarks mark(Chapter c, bool read) {
    final n = numberKey(c);
    final rIds = {...readIds};
    final uIds = {...unreadIds};
    final rNums = {...readNumbers};
    final uNums = {...unreadNumbers};
    if (read) {
      rIds.add(c.id);
      uIds.remove(c.id);
      if (n.isNotEmpty) {
        rNums.add(n);
        uNums.remove(n);
      }
    } else {
      uIds.add(c.id);
      rIds.remove(c.id);
      if (n.isNotEmpty) {
        uNums.add(n);
        rNums.remove(n);
      }
    }
    return ReadMarks(
      readIds: rIds,
      unreadIds: uIds,
      readNumbers: rNums,
      unreadNumbers: uNums,
    );
  }

  ReadMarks markAll(Iterable<Chapter> chapters, bool read) {
    // O(n) batch (v1.8.2): mark() copies four sets per chapter,
    // making mark-all on 1,000 chapters quadratic.
    final rIds = {...readIds};
    final uIds = {...unreadIds};
    final rNums = {...readNumbers};
    final uNums = {...unreadNumbers};
    for (final c in chapters) {
      final n = numberKey(c);
      if (read) {
        rIds.add(c.id);
        uIds.remove(c.id);
        if (n.isNotEmpty) {
          rNums.add(n);
          uNums.remove(n);
        }
      } else {
        uIds.add(c.id);
        rIds.remove(c.id);
        if (n.isNotEmpty) {
          uNums.add(n);
          rNums.remove(n);
        }
      }
    }
    return ReadMarks(
        readIds: rIds,
        unreadIds: uIds,
        readNumbers: rNums,
        unreadNumbers: uNums);
  }
}

/// Resolve the read state of every chapter in [chapters] (oldest →
/// newest) from explicit [marks] plus the ids/numbers known from
/// history ([historyChapterIds]) and the last-read chapter
/// ([lastReadChapterId]). Explicit unread always wins; explicit read
/// next; then history/last-read matches by id or chapter number.
Set<String> resolveReadChapterIds({
  required List<Chapter> chapters,
  required ReadMarks marks,
  Set<String> historyChapterIds = const {},
  String? lastReadChapterId,
}) {
  final historyNumbers = <String>{
    for (final id in historyChapterIds) chapterNumberFromId(id),
    if (lastReadChapterId != null) chapterNumberFromId(lastReadChapterId),
  }..remove('');
  // Number-based history matching only when the number is unique
  // in this list (v1.8.2): duplicate numbers (volume resets,
  // duplicate releases) must not all dim from one history row.
  final numberCounts = <String, int>{};
  for (final c in chapters) {
    final n = ReadMarks.numberKey(c);
    if (n.isNotEmpty) numberCounts[n] = (numberCounts[n] ?? 0) + 1;
  }
  final out = <String>{};
  for (final c in chapters) {
    final explicit = marks.explicitFor(c);
    if (explicit == false) continue;
    if (explicit == true ||
        historyChapterIds.contains(c.id) ||
        c.id == lastReadChapterId) {
      out.add(c.id);
      continue;
    }
    final n = ReadMarks.numberKey(c);
    if (n.isNotEmpty &&
        numberCounts[n] == 1 &&
        historyNumbers.contains(n)) {
      out.add(c.id);
    }
  }
  return out;
}

/// Chapter download-selection state (v1.7.7): the set of chapter ids
/// chosen in the detail page's selection mode, with the bulk actions
/// the UI offers. Pure logic so it is unit-testable without widgets.
/// Chapters that are already downloaded or actively downloading are
/// never selectable — the caller passes the selectable universe.
class ChapterSelection {
  final Set<String> selected;

  const ChapterSelection([this.selected = const {}]);

  int get count => selected.length;
  bool get isEmpty => selected.isEmpty;
  bool contains(String chapterId) => selected.contains(chapterId);

  ChapterSelection toggle(String chapterId) {
    final next = {...selected};
    if (!next.remove(chapterId)) next.add(chapterId);
    return ChapterSelection(next);
  }

  ChapterSelection selectAll(Iterable<Chapter> chapters) =>
      ChapterSelection(chapters.map((c) => c.id).toSet());

  ChapterSelection clear() => const ChapterSelection();

  /// Keep only ids that are still selectable (e.g. after a download
  /// finished while selection mode was open).
  ChapterSelection retainSelectable(Set<String> selectableIds) =>
      ChapterSelection(selected.intersection(selectableIds));

  /// The selected chapters in list order (oldest → newest as given).
  List<Chapter> inOrder(List<Chapter> chapters) =>
      chapters.where((c) => selected.contains(c.id)).toList();
}
