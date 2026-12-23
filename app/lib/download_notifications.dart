import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter/foundation.dart';

/// Download progress notification (v1.7.7): one ongoing notification
/// while chapters download, with Pause-all / Cancel-all actions.
/// Actions carry payloads ('download:pause-all' / 'download:cancel-all')
/// routed by NewChapterNotifications' response handler, which owns
/// the plugin initialization. Best-effort: every call swallows
/// failures — downloads must never break over a notification.
class DownloadNotifications {
  static const int notificationId = 7717001;
  static const String channelId = 'xcomix_downloads';
  static const String pauseAllPayload = 'download:pause-all';
  static const String cancelAllPayload = 'download:cancel-all';

  static final _plugin = FlutterLocalNotificationsPlugin();

  /// Set by DownloadManager: receives 'pause' / 'cancel' action ids
  /// from the notification buttons (routed by the plugin owner).
  static void Function(String actionId)? onAction;
  static DateTime? _lastShown;

  static Future<void> showProgress({
    required String title,
    required String body,
    required int percent,
  }) async {
    // Throttle: page completions can fire many times a second.
    final now = DateTime.now();
    if (_lastShown != null &&
        now.difference(_lastShown!) < const Duration(seconds: 1) &&
        percent < 100) {
      return;
    }
    _lastShown = now;
    try {
      await _plugin.show(
        notificationId,
        title,
        body,
        NotificationDetails(
          android: AndroidNotificationDetails(
            channelId,
            'Downloads',
            channelDescription: 'Chapter download progress',
            importance: Importance.low,
            priority: Priority.low,
            ongoing: true,
            onlyAlertOnce: true,
            showProgress: true,
            maxProgress: 100,
            progress: percent.clamp(0, 100),
            actions: const [
              AndroidNotificationAction('pause', 'Pause',
                  showsUserInterface: false),
              AndroidNotificationAction('cancel', 'Cancel',
                  showsUserInterface: false),
            ],
          ),
        ),
        payload: 'download:open',
      );
    } catch (e) { debugPrint('ignored error: $e'); }
  }

  static Future<void> showDone(String title, String body) async {
    try {
      await _plugin.show(
        notificationId,
        title,
        body,
        const NotificationDetails(
          android: AndroidNotificationDetails(
            channelId,
            'Downloads',
            channelDescription: 'Chapter download progress',
            importance: Importance.low,
            priority: Priority.low,
          ),
        ),
        payload: 'download:open',
      );
    } catch (e) { debugPrint('ignored error: $e'); }
  }

  static Future<void> cancel() async {
    try {
      await _plugin.cancel(notificationId);
    } catch (e) { debugPrint('ignored error: $e'); }
  }
}
