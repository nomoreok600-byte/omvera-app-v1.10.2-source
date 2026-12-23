// App update check (v1.4.0): once per launch, fire-and-forget, never
// blocks the UI. GET /api/app/version; when the published version_code
// is greater than this build's own version_code (from
// package_info_plus — never hardcoded), show an update prompt:
// mandatory → non-dismissible dialog with a Download button; optional
// → dismissible dialog with Download + "Later", remembering the
// dismissed version_code so it does not nag again for that version.
// {version: null} or any failure → do nothing (no prompt, no error).
// The check reads the published version from the server every launch.
import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import 'api.dart';
import 'fx.dart';
import 'theme.dart';

class AppUpdateChecker {
  static const _kDismissedVersion = 'xcomix_update_dismissed_version';

  /// Pure decision logic, unit-testable: prompt only when a version is
  /// published and newer than this build, and (for optional updates)
  /// not already dismissed for that version.
  static bool shouldShowPrompt({
    required AppVersionInfo? published,
    required int currentVersionCode,
    required int? dismissedVersionCode,
  }) {
    if (published == null) return false;
    // Split-per-abi builds carry codes >=1000 (arm64 2xxx). A low code
    // means a fat/dev build; never trap it in a mandatory-update loop.
    if (currentVersionCode < 1000) return false;
    if (published.versionCode <= currentVersionCode) return false;
    if (published.apkUrl.isEmpty) return false;
    if (!published.mandatory && dismissedVersionCode == published.versionCode) {
      return false;
    }
    return true;
  }

  /// Run the check once per launch. Fire-and-forget: callers must not
  /// await this. Never throws, never shows an error.
  static Future<void> checkOnce(BuildContext context, XcomixApi api) async {
    try {
      final published = await api.fetchAppVersion();
      if (published == null) return;
      final info = await PackageInfo.fromPlatform();
      final current = int.tryParse(info.buildNumber) ?? 0;
      final prefs = await SharedPreferences.getInstance();
      final dismissed = prefs.getInt(_kDismissedVersion);
      if (!shouldShowPrompt(
        published: published,
        currentVersionCode: current,
        dismissedVersionCode: dismissed,
      )) {
        return;
      }
      if (!context.mounted) return;
      await _showPrompt(context, published, prefs);
    } catch (_) {
      // No prompt, no error — the check is best effort.
    }
  }

  static Future<void> _showPrompt(
    BuildContext context,
    AppVersionInfo published,
    SharedPreferences prefs,
  ) async {
    await showDialog(
      context: context,
      barrierDismissible: !published.mandatory,
      builder: (ctx) => PopScope(
        // Mandatory updates cannot be dismissed (no back-button escape).
        canPop: !published.mandatory,
        child: AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
          ),
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedLogo(
                adult: Theme.of(ctx).colorScheme.secondary == XcomixTheme.ember,
                logoSize: 32,
                fontSize: 18,
              ),
              const SizedBox(height: 12),
              Text(
                'Update available — ${published.versionName}',
                style: XcomixTheme.titleMedium,
              ),
            ],
          ),
          content: Text(
            published.changelog.isNotEmpty
                ? published.changelog
                : 'A new version of Omvera is available.',
            style: const TextStyle(color: XcomixTheme.dimText),
          ),
          actions: [
            if (!published.mandatory)
              TextButton(
                onPressed: () async {
                  await prefs.setInt(_kDismissedVersion, published.versionCode);
                  if (ctx.mounted) Navigator.of(ctx).pop();
                },
                child: const Text('Later'),
              ),
            FilledButton(
              onPressed: () async {
                // https only; mandatory prompt stays until the
                // download actually launches (v1.8.2).
                final uri = Uri.tryParse(published.apkUrl);
                var launched = false;
                if (uri != null && uri.scheme == 'https') {
                  try {
                    launched = await launchUrl(uri,
                        mode: LaunchMode.externalApplication);
                  } catch (e) { debugPrint('ignored error: $e'); }
                }
                if (!ctx.mounted) return;
                if (launched) {
                  Navigator.of(ctx).pop();
                } else {
                  ScaffoldMessenger.of(ctx).showSnackBar(
                    const SnackBar(
                      content: Text(
                          'Could not open the download. Please try again later.'),
                    ),
                  );
                }
              },
              child: const Text('Download'),
            ),
          ],
        ),
      ),
    );
  }
}

/// Current app version name for About screens (from package_info_plus,
/// never hardcoded). Returns '' when unavailable.
Future<String> currentAppVersionName() async {
  try {
    final info = await PackageInfo.fromPlatform();
    return info.version;
  } catch (_) {
    return '';
  }
}
