// Unit tests for the v1.4.0 view-events reporter, feedback
// validation and update-prompt decision logic. No network, no backend.
import 'package:flutter_test/flutter_test.dart';
import 'package:xcomix/api.dart';
import 'package:xcomix/app_update.dart';
import 'package:xcomix/screens/feedback.dart';
import 'package:xcomix/view_events.dart';

void main() {
  group('ViewEventReporter', () {
    test('dedupes detail events per manga per session', () async {
      final posted = <List<Map<String, dynamic>>>[];
      final reporter = ViewEventReporter(
        post: (events) async => posted.add(events),
        flushInterval: const Duration(minutes: 10),
      );
      reporter.recordDetail('katana--one-piece', title: 'One Piece');
      reporter.recordDetail('katana--one-piece', title: 'One Piece');
      reporter.recordDetail('katana--fairy-tail', title: 'Fairy Tail');
      expect(reporter.pendingCount, 2);
      await reporter.flush();
      expect(posted, hasLength(1));
      expect(posted.first, hasLength(2));
      expect(reporter.pendingCount, 0);
      reporter.dispose();
    });

    test('chapter events are not deduped; batch flushes at 10', () async {
      final posted = <List<Map<String, dynamic>>>[];
      final reporter = ViewEventReporter(
        post: (events) async => posted.add(events),
        flushInterval: const Duration(minutes: 10),
      );
      for (var i = 0; i < 10; i++) {
        reporter.recordChapter('katana--one-piece', 'ch-$i');
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(posted, hasLength(1));
      expect(posted.first, hasLength(10));
      reporter.dispose();
    });

    test('drops the batch after 2 failed attempts, never retries forever',
        () async {
      var attempts = 0;
      final reporter = ViewEventReporter(
        post: (events) async {
          attempts += 1;
          throw Exception('backend down');
        },
        flushInterval: const Duration(minutes: 10),
      );
      reporter.recordDetail('katana--one-piece');
      await reporter.flush();
      expect(reporter.pendingCount, 1, reason: 'kept for one retry');
      await reporter.flush();
      expect(reporter.pendingCount, 0, reason: 'dropped after 2 failures');
      expect(attempts, 2);
      reporter.dispose();
    });
  });

  group('feedback validation', () {
    test('title 3–120 chars', () {
      expect(validateFeedbackTitle('ab'), isNotNull);
      expect(validateFeedbackTitle('abc'), isNull);
      expect(validateFeedbackTitle('x' * 120), isNull);
      expect(validateFeedbackTitle('x' * 121), isNotNull);
    });

    test('body 10–4000 chars', () {
      expect(validateFeedbackBody('too short'), isNotNull);
      expect(validateFeedbackBody('long enough body'), isNull);
      expect(validateFeedbackBody('x' * 4000), isNull);
      expect(validateFeedbackBody('x' * 4001), isNotNull);
    });
  });

  group('update prompt decision', () {
    AppVersionInfo v({int code = 9, bool mandatory = false, String url = 'https://x.com/app.apk'}) =>
        AppVersionInfo(
          versionName: '1.4.1',
          versionCode: code,
          apkUrl: url,
          changelog: 'Fixes.',
          mandatory: mandatory,
        );

    test('no prompt when nothing published or not newer', () {
      expect(
        AppUpdateChecker.shouldShowPrompt(
            published: null, currentVersionCode: 8, dismissedVersionCode: null),
        isFalse);
      expect(
        AppUpdateChecker.shouldShowPrompt(
            published: v(code: 8), currentVersionCode: 8, dismissedVersionCode: null),
        isFalse);
      expect(
        AppUpdateChecker.shouldShowPrompt(
            published: v(code: 7), currentVersionCode: 8, dismissedVersionCode: null),
        isFalse);
    });

    test('optional update prompts once, then respects dismissal', () {
      expect(
        AppUpdateChecker.shouldShowPrompt(
            published: v(code: 9), currentVersionCode: 8, dismissedVersionCode: null),
        isTrue);
      expect(
        AppUpdateChecker.shouldShowPrompt(
            published: v(code: 9), currentVersionCode: 8, dismissedVersionCode: 9),
        isFalse);
      // A newer version after dismissal prompts again.
      expect(
        AppUpdateChecker.shouldShowPrompt(
            published: v(code: 10), currentVersionCode: 8, dismissedVersionCode: 9),
        isTrue);
    });

    test('mandatory update ignores dismissal and has no apk_url guard', () {
      expect(
        AppUpdateChecker.shouldShowPrompt(
            published: v(code: 9, mandatory: true),
            currentVersionCode: 8,
            dismissedVersionCode: 9),
        isTrue);
      expect(
        AppUpdateChecker.shouldShowPrompt(
            published: v(code: 9, url: ''),
            currentVersionCode: 8,
            dismissedVersionCode: null),
        isFalse);
    });
  });
}
