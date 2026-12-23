import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Download preferences (v1.7.7 advanced): Wi-Fi-only, auto-download
/// opt-ins, delete-after-reading and the storage-limit warning.
/// All defaults are OFF / unlimited — nothing changes for a user who
/// never opens these settings.
class DownloadSettings {
  static const kWifiOnly = 'xcomix_download_wifi_only';
  static const kAutoGlobal = 'xcomix_download_auto_global';
  static const kAutoSeries = 'xcomix_download_auto_series';
  static const kDeleteAfterRead = 'xcomix_download_delete_after_read';
  static const kStorageLimitMb = 'xcomix_download_storage_limit_mb';

  static const _channel = MethodChannel('top.xcomix.app/network');

  static Future<bool> wifiOnly() async =>
      (await SharedPreferences.getInstance()).getBool(kWifiOnly) ?? false;

  static Future<void> setWifiOnly(bool v) async =>
      (await SharedPreferences.getInstance()).setBool(kWifiOnly, v);

  static Future<bool> autoGlobal() async =>
      (await SharedPreferences.getInstance()).getBool(kAutoGlobal) ?? false;

  static Future<void> setAutoGlobal(bool v) async =>
      (await SharedPreferences.getInstance()).setBool(kAutoGlobal, v);

  static Future<Set<String>> autoSeriesIds() async =>
      ((await SharedPreferences.getInstance()).getStringList(kAutoSeries) ??
              const [])
          .toSet();

  static Future<bool> autoForSeries(String mangaId) async =>
      (await autoSeriesIds()).contains(mangaId);

  static Future<void> setAutoForSeries(String mangaId, bool v) async {
    final prefs = await SharedPreferences.getInstance();
    final ids = (prefs.getStringList(kAutoSeries) ?? const []).toSet();
    if (v) {
      ids.add(mangaId);
    } else {
      ids.remove(mangaId);
    }
    await prefs.setStringList(kAutoSeries, ids.toList()..sort());
  }

  static Future<bool> deleteAfterRead() async =>
      (await SharedPreferences.getInstance()).getBool(kDeleteAfterRead) ??
      false;

  static Future<void> setDeleteAfterRead(bool v) async =>
      (await SharedPreferences.getInstance()).setBool(kDeleteAfterRead, v);

  /// Storage warning threshold in MB; 0 = no warning.
  static Future<int> storageLimitMb() async =>
      (await SharedPreferences.getInstance()).getInt(kStorageLimitMb) ?? 0;

  static Future<void> setStorageLimitMb(int mb) async =>
      (await SharedPreferences.getInstance()).setInt(kStorageLimitMb, mb);

  /// True on Wi-Fi, false on mobile/other, null when the platform
  /// cannot say (tests, non-Android). Native check via MainActivity —
  /// no extra dependency for one boolean.
  static Future<bool?> isOnWifi() async {
    try {
      return await _channel.invokeMethod<bool>('isWifi');
    } catch (_) {
      return null;
    }
  }

  /// Whether downloads may run right now under the Wi-Fi-only rule.
  /// Unknown network type allows (a stuck queue is worse than a
  /// possible mobile-data page; on Android the channel always
  /// answers, so unknown only happens off-device).
  static bool wifiAllows({required bool wifiOnly, required bool? onWifi}) =>
      !wifiOnly || onWifi != false;

  /// Auto-download decision for one series: global OR per-series
  /// opt-in, strict mode partition, Wi-Fi rule respected.
  static bool shouldAutoDownload({
    required bool global,
    required bool perSeries,
    required bool seriesIsAdult,
    required bool adultMode,
    required bool wifiOnly,
    required bool? onWifi,
  }) {
    if (!global && !perSeries) return false;
    if (seriesIsAdult != adultMode) return false;
    return wifiAllows(wifiOnly: wifiOnly, onWifi: onWifi);
  }

  /// Storage-limit warning: true once downloads pass the user-set
  /// size. Limit 0 disables the warning.
  static bool storageWarning({required int totalBytes, required int limitMb}) {
    if (limitMb <= 0) return false;
    return totalBytes >= limitMb * 1024 * 1024;
  }
}
