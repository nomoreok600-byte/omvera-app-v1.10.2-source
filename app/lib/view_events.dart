// View events (v1.4.0): fire-and-forget reporting of detail views and
// chapter opens to POST /api/views, for the admin panel's analytics.
//
// Rules: never block reading, never show errors to the user, never
// retry forever (a batch is dropped after 2 failed attempts). Detail
// events are deduped — one per manga per session, not one per rebuild.
// Batches flush every 30s, when 10 events are queued, or when the app
// goes to the background (MainShell calls [flush] on pause).
import 'dart:async';

/// One view event, as sent to the backend.
typedef ViewEvent = Map<String, dynamic>;

class ViewEventReporter {
  final Future<void> Function(List<ViewEvent> events) post;
  final Duration flushInterval;
  final int batchSize;

  final List<ViewEvent> _queue = [];
  final Set<String> _seenDetails = {};
  Timer? _timer;
  int _attempts = 0;
  bool _flushing = false;

  ViewEventReporter({
    required this.post,
    this.flushInterval = const Duration(seconds: 30),
    this.batchSize = 10,
  }) {
    _timer = Timer.periodic(flushInterval, (_) => unawaited(flush()));
  }

  int get pendingCount => _queue.length;

  /// Test hook: events currently queued (copies, never the live list).
  List<ViewEvent> get queuedForTest => List.of(_queue);

  /// A series detail screen opened. One event per manga per session.
  void recordDetail(String mangaKey, {String? title}) {
    if (mangaKey.isEmpty) return;
    if (!_seenDetails.add(mangaKey)) return;
    _enqueue({
      'manga_key': mangaKey,
      'event': 'detail',
      if (title != null && title.isNotEmpty) 'title': title,
    });
  }

  /// A chapter opened (every open counts — re-reads are real reads).
  void recordChapter(String mangaKey, String chapterKey, {String? title}) {
    if (mangaKey.isEmpty || chapterKey.isEmpty) return;
    _enqueue({
      'manga_key': mangaKey,
      'chapter_key': chapterKey,
      'event': 'chapter',
      if (title != null && title.isNotEmpty) 'title': title,
    });
  }

  void _enqueue(ViewEvent event) {
    _queue.add(event);
    if (_queue.length >= batchSize) unawaited(flush());
  }

  /// Flush the queued batch now. On failure the batch is kept for one
  /// retry; after 2 failed attempts it is dropped silently.
  Future<void> flush() async {
    if (_flushing || _queue.isEmpty) return;
    _flushing = true;
    final batch = List<ViewEvent>.of(_queue);
    try {
      await post(batch);
      _queue.removeWhere((e) => batch.contains(e));
      _attempts = 0;
    } catch (_) {
      _attempts += 1;
      if (_attempts >= 2) {
        _queue.removeWhere((e) => batch.contains(e));
        _attempts = 0;
      }
      // Otherwise keep the batch for the next flush (one retry only).
    } finally {
      _flushing = false;
    }
  }

  void dispose() {
    _timer?.cancel();
    _timer = null;
  }
}
