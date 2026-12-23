import 'dart:io';

import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../adult_confirm_dialog.dart';
import '../api.dart';
import '../app_update.dart';
import '../download_settings.dart';
import '../downloads.dart';
import '../fx.dart';
import '../new_chapter_notifications.dart';
import '../reader_settings.dart';
import '../store.dart';
import '../theme.dart';
import '../widgets.dart';
import 'feedback.dart';
import 'home.dart';
import 'onboarding.dart';

/// Settings: reader defaults, downloads, content mode, account, about.
///
/// Reuses the reader's existing persistence key ('xcomix_reader_mode',
/// values 'webtoon' | 'paged') — the reader reads it when a chapter opens,
/// so a change here applies to the next chapter. There is no persistent
/// "keep screen on" toggle in the app (the reader already keeps the screen
/// awake while reading), so none is offered here.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  static const _kReaderMode = ReaderSettings.kMode;
  static const _kDownloadQuality = 'xcomix_download_quality';

  String _readerMode = 'webtoon';
  double _brightness = ReaderSettings.defaultBrightness;
  double _pageGap = ReaderSettings.defaultPageGap;
  String _quality = 'original';
  int _storageBytes = 0;
  bool _storageLoading = true;
  // Never fall back to a hardcoded version (v1.5.2 pattern, same as
  // the You screen): a stale fallback misleads anyone comparing
  // builds. Unknown is honest; the real version shows whenever it
  // is known.
  String _version = '';
  bool _clearing = false;
  // New-chapter notifications (v1.4.9, item 13): local background
  // checks of the user's bookmarked titles, no server involved.
  final _notifications = NewChapterNotifications();
  bool _notifyNewChapters = true;
  // v1.5.2: the user wants notifications (prefs ON) but the OS
  // permission is denied, so nothing can ever appear. The toggle
  // shows OFF in that case, with a hint — never a lying ON.
  bool _notifyBlocked = false;
  bool _checkingNow = false;
  // Download settings (v1.7.7), all default off/unlimited.
  bool _wifiOnly = false;
  bool _autoDownload = false;
  bool _deleteAfterRead = false;
  int _storageLimitMb = 0;
  bool _checkingUpdate = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    // System truth before the first setState: the prefs toggle
    // defaults ON, but a fresh install has never been asked for the
    // Android 13+ permission, so ON would be a lie when the OS
    // denies it. areNotificationsEnabled() reads "unknown" as
    // allowed, so this only ever turns the toggle off on a definite
    // denial — and the prefs wish is left untouched, so turning the
    // toggle on later still requests the permission.
    final systemOk = await _notifications.areNotificationsEnabled();
    if (!mounted) return;
    final wantsNotify = prefs.getBool(NewChapterNotifications.kEnabled) ?? true;
    setState(() {
      _readerMode =
          prefs.getString(_kReaderMode) == 'paged' ? 'paged' : 'webtoon';
      _brightness = ReaderSettings.clampBrightness(
          prefs.getDouble(ReaderSettings.kBrightness));
      _pageGap =
          ReaderSettings.clampPageGap(prefs.getDouble(ReaderSettings.kPageGap));
      _quality =
          prefs.getString(_kDownloadQuality) == 'saver' ? 'saver' : 'original';
      _notifyNewChapters = wantsNotify && systemOk;
      _notifyBlocked = wantsNotify && !systemOk;
      _wifiOnly = prefs.getBool(DownloadSettings.kWifiOnly) ?? false;
      _autoDownload = prefs.getBool(DownloadSettings.kAutoGlobal) ?? false;
      _deleteAfterRead =
          prefs.getBool(DownloadSettings.kDeleteAfterRead) ?? false;
      _storageLimitMb = prefs.getInt(DownloadSettings.kStorageLimitMb) ?? 0;
    });
    await _refreshStorage();
    final version = await currentAppVersionName();
    if (!mounted) return;
    setState(() {
      if (version.isNotEmpty) _version = version;
    });
  }

  Future<int> _dirSize(Directory dir) async {
    var total = 0;
    try {
      if (!await dir.exists()) return 0;
      await for (final e in dir.list(recursive: true, followLinks: false)) {
        try {
          if (e is File) total += await e.length();
        } catch (e) { debugPrint('ignored error: $e'); }
      }
    } catch (e) { debugPrint('ignored error: $e'); }
    return total;
  }

  Future<Directory> _downloadsDir() async {
    final docs = await getApplicationDocumentsDirectory();
    return Directory('${docs.path}/downloads');
  }

  Future<void> _refreshStorage() async {
    setState(() => _storageLoading = true);
    var total = 0;
    try {
      total += await _dirSize(await getTemporaryDirectory());
      total += await _dirSize(await _downloadsDir());
    } catch (e) { debugPrint('ignored error: $e'); }
    if (!mounted) return;
    setState(() {
      _storageBytes = total;
      _storageLoading = false;
    });
  }

  Future<void> _setReaderMode(String mode) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kReaderMode, mode);
    if (!mounted) return;
    setState(() => _readerMode = mode);
  }

  Future<void> _setBrightness(double value) async {
    final v = ReaderSettings.clampBrightness(value);
    setState(() => _brightness = v);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(ReaderSettings.kBrightness, v);
  }

  Future<void> _setPageGap(double value) async {
    final v = ReaderSettings.clampPageGap(value);
    setState(() => _pageGap = v);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(ReaderSettings.kPageGap, v);
  }

  Future<void> _setQuality(String quality) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kDownloadQuality, quality);
    if (!mounted) return;
    setState(() => _quality = quality);
  }

  /// "Notify me of new chapters" toggle (v1.4.9, item 13). Turning it
  /// on requests the system notification permission first: if the
  /// user denies it, the toggle stays off and a hint explains where
  /// to enable it. Turning it off cancels the periodic background
  /// check immediately.
  Future<void> _setNotifyNewChapters(bool value) async {
    final enabled = await _notifications.setEnabled(value);
    if (!mounted) return;
    setState(() {
      _notifyNewChapters = enabled;
      // Turning it on re-requests the permission: a grant clears the
      // blocked hint, a denial keeps it.
      _notifyBlocked = value && !enabled;
    });
    if (value && !enabled) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
              'Notifications are blocked — enable them for Omvera in system settings, then turn this on again.'),
        ),
      );
    }
  }

  /// Foreground check (v1.4.9, item 13): runs the same new-chapter
  /// check the background worker runs, over the same watched titles.
  /// v1.7.5: the result now distinguishes "checked, nothing new"
  /// from "couldn't check anything" — the old text said "No new
  /// chapters" when every title had failed to fetch.
  Future<void> _checkNow() async {
    if (_checkingNow) return;
    setState(() => _checkingNow = true);
    try {
      final prefs = await SharedPreferences.getInstance();
      final titles = NewChapterNotifications.watchedTitles(prefs);
      final chapterRes = titles.isNotEmpty
          ? await _notifications.runCheckNow(titles)
          : null;
      final animeFound = await _notifications.runAnimeEpisodeCheck();
      final movieFound = await _notifications.runMovieEpisodeCheck();
      await prefs.setInt(NewChapterNotifications.kLastCheckAt,
          DateTime.now().millisecondsSinceEpoch);
      final chaptersFound = chapterRes?.notified.length ?? 0;
      final totalFound = chaptersFound + animeFound + movieFound;
      if (!mounted) return;
      final message = totalFound > 0
          ? 'Found $totalFound new ${totalFound == 1 ? 'release' : 'releases'} — check your notifications.'
          : titles.isNotEmpty && (chapterRes?.checked ?? 0) == 0 && animeFound == 0 && movieFound == 0
              ? 'Could not check right now — try again later.'
              : 'No new chapters or episodes. The app checks again automatically.';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message)),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text('Could not check right now — try again later.')),
      );
    } finally {
      if (mounted) setState(() => _checkingNow = false);
    }
  }

  /// Manual update check (v1.5.2): the launch-time check
  /// (MainShell) is silent when there is no update, and Settings had
  /// no way to check at all — a user who heard about a new version
  /// could not ask. This runs the same version fetch and, when a
  /// newer build is published, shows the same update prompt the
  /// launch check shows. A manual check always prompts (it does not
  /// consult the launch prompt's "Later" dismissal — the user asked
  /// explicitly); when up to date, or when the check itself fails,
  /// it says so instead of doing nothing.
  Future<void> _checkForUpdates() async {
    if (_checkingUpdate) return;
    setState(() => _checkingUpdate = true);
    try {
      final api = context.read<AppStore>().api;
      final published = await api.fetchAppVersion();
      if (!mounted) return;
      if (published == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
                'Could not check for updates right now — try again later.'),
          ),
        );
        return;
      }
      final info = await PackageInfo.fromPlatform();
      if (!mounted) return;
      final current = int.tryParse(info.buildNumber) ?? 0;
      if (published.versionCode > current && published.apkUrl.isNotEmpty) {
        await _showUpdatePrompt(published);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'You are up to date${published.versionName.isNotEmpty ? ' — version ${published.versionName} is the latest' : ''}.',
            ),
          ),
        );
      }
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content:
              Text('Could not check for updates right now — try again later.'),
        ),
      );
    } finally {
      if (mounted) setState(() => _checkingUpdate = false);
    }
  }

  /// The update prompt, as shown by the launch-time check
  /// (AppUpdateChecker): mandatory → non-dismissible with Download;
  /// optional → dismissible with Download + Later. Kept local here
  /// because AppUpdateChecker's prompt is private and a manual check
  /// must always show it (see [_checkForUpdates]).
  Future<void> _showUpdatePrompt(AppVersionInfo published) async {
    await showDialog(
      context: context,
      barrierDismissible: !published.mandatory,
      builder: (ctx) => PopScope(
        canPop: !published.mandatory,
        child: AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
          ),
          title: Text(
            'Update available — ${published.versionName}',
            style: XcomixTheme.titleMedium,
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
                onPressed: () => Navigator.of(ctx).pop(),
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

  /// Opens the website in the browser. The tile used to have no tap
  /// handler at all (v1.5.2) — it looked tappable and did nothing.
  Future<void> _openWebsite() async {
    final uri = Uri.parse('https://xcomix.top');
    try {
      final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!ok && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not open the website. Please try again.'),
          ),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not open the website. Please try again.'),
          ),
        );
      }
    }
  }

  Future<void> _clearDir(Directory dir, String doneMessage) async {
    setState(() => _clearing = true);
    try {
      if (await dir.exists()) {
        await for (final e in dir.list(followLinks: false)) {
          try {
            await e.delete(recursive: true);
          } catch (e) { debugPrint('ignored error: $e'); }
        }
      }
      await _refreshStorage();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(doneMessage)),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(
                userFacingError(e) ?? 'Could not clear. Please try again.')),
      );
    } finally {
      if (mounted) setState(() => _clearing = false);
    }
  }

  Future<void> _clearImageCache() async {
    await _clearDir(await getTemporaryDirectory(), 'Image cache cleared');
  }

  Future<void> _clearDownloads() async {
    // Confirm + route through DownloadManager (v1.8.2): deleting
    // the directory directly left ghost entries in memory/index.
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Clear all downloads?'),
        content: const Text(
            'Every downloaded chapter on this device will be deleted.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Clear')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _clearing = true);
    try {
      await DownloadManager.instance.deleteAll();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Downloads cleared')),
      );
      await _refreshStorage();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(
                userFacingError(e) ?? 'Could not clear. Please try again.')),
      );
    } finally {
      if (mounted) setState(() => _clearing = false);
    }
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }

  Future<void> _onContentModeChanged(bool toAdult) async {
    final store = context.read<AppStore>();
    if (toAdult) {
      // v1.7.5: the ONE shared 18+ dialog — same as the mode switch.
      final ok = await showAdultConfirmDialog(context);
      // v1.7.4: the confirm still runs first; the switch itself
      // is instant (loading screen removed).
      if (ok == true) {
        if (!mounted) return;
        await switchModeInstantly(store, ContentMode.adult);
      }
    } else {
      await switchModeInstantly(store, ContentMode.safe);
    }
  }

  Future<void> _confirmSignOut() async {
    final store = context.read<AppStore>();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title:
            const Text('Sign out?', style: TextStyle(color: XcomixTheme.text)),
        content: const Text(
            'Your bookmarks stay on this device as local copies.',
            style: TextStyle(color: XcomixTheme.dimText)),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Sign out')),
        ],
      ),
    );
    if (ok == true) {
      await store.logout();
      if (mounted) Navigator.of(context).pop();
    }
  }

  void _showAuthSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      // Mode-aware sheet (v1.7.5 audit): the theme's bottomSheetTheme
      // is adultPanel in adult mode, background2 in safe mode.
      backgroundColor: context.read<AppStore>().adult
          ? XcomixTheme.adultPanel
          : XcomixTheme.background2,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => Padding(
        padding:
            EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
        child: const AuthForm(),
      ),
    );
  }

  Widget _switchTile({
    required IconData icon,
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    final adult = context.read<AppStore>().adult;
    return _tile(
      icon: icon,
      title: title,
      subtitle: subtitle,
      trailing: Switch(
        value: value,
        activeColor: XcomixTheme.modePrimary(adult),
        activeTrackColor: XcomixTheme.modeSecondary(adult).withOpacity(0.45),
        inactiveThumbColor: XcomixTheme.dimText,
        inactiveTrackColor: Colors.white.withOpacity(0.12),
        onChanged: onChanged,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AppStore>();
    // Scaffold background comes from the theme (v1.7.5 audit): the
    // theme's scaffoldBackgroundColor is mode-aware, so no explicit
    // color here — the old fixed background stayed safe-colored in
    // adult mode.
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        iconTheme: IconThemeData(color: XcomixTheme.modePrimary(store.adult)),
        title: const Text('Settings', style: XcomixTheme.titleMedium),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          // ---- Reader ----
          _sectionTitle('Reader'),
          _groupCard([
            _tile(
              icon: Icons.menu_book_outlined,
              title: 'Default reading mode',
              subtitle: 'Applies to the next chapter you open',
            ),
            _divider(),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
              child: Row(
                children: [
                  NeonPill(
                    label: 'Webtoon',
                    icon: Icons.view_stream,
                    selected: _readerMode == 'webtoon',
                    onTap: () => _setReaderMode('webtoon'),
                  ),
                  const SizedBox(width: 8),
                  NeonPill(
                    label: 'Paginated',
                    icon: Icons.view_carousel_outlined,
                    selected: _readerMode == 'paged',
                    onTap: () => _setReaderMode('paged'),
                  ),
                ],
              ),
            ),
            _divider(),
            _tile(
              icon: Icons.brightness_6_outlined,
              title: 'Reader brightness',
              subtitle: 'Dims pages inside the reader only',
              trailing: Text('${(_brightness * 100).round()}%',
                  style: const TextStyle(
                      color: XcomixTheme.dimText, fontSize: 13)),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Slider(
                key: const Key('settings-reader-brightness'),
                value: _brightness,
                min: ReaderSettings.minBrightness,
                max: ReaderSettings.maxBrightness,
                activeColor: XcomixTheme.modePrimary(store.adult),
                onChanged: _setBrightness,
              ),
            ),
            _divider(),
            _tile(
              icon: Icons.vertical_align_center,
              title: 'Page gap',
              subtitle: 'Spacing between pages in webtoon mode',
              trailing: Text(_pageGap == 0 ? 'None' : '${_pageGap.round()} px',
                  style: const TextStyle(
                      color: XcomixTheme.dimText, fontSize: 13)),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Slider(
                key: const Key('settings-reader-page-gap'),
                value: _pageGap,
                min: ReaderSettings.minPageGap,
                max: ReaderSettings.maxPageGap,
                divisions: 16,
                activeColor: XcomixTheme.modePrimary(store.adult),
                onChanged: _setPageGap,
              ),
            ),
            _divider(),
            _tile(
              icon: Icons.light_mode_outlined,
              title: 'Screen stays on while reading',
              subtitle: 'The reader keeps the screen awake automatically',
            ),
          ]),

          const SizedBox(height: 20),
          // ---- Downloads ----
          _sectionTitle('Downloads'),
          _groupCard([
            _tile(
              icon: Icons.image_outlined,
              title: 'Download quality',
              subtitle: 'Data saver downloads one chapter at a time',
            ),
            _divider(),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
              child: Row(
                children: [
                  NeonPill(
                    label: 'Original',
                    selected: _quality == 'original',
                    onTap: () => _setQuality('original'),
                  ),
                  const SizedBox(width: 8),
                  NeonPill(
                    label: 'Data saver',
                    selected: _quality == 'saver',
                    onTap: () => _setQuality('saver'),
                  ),
                ],
              ),
            ),
            _divider(),
            _switchTile(
              icon: Icons.wifi_outlined,
              title: 'Download on Wi-Fi only',
              subtitle: 'Pauses the queue on mobile data, resumes on Wi-Fi',
              value: _wifiOnly,
              onChanged: (v) async {
                await DownloadSettings.setWifiOnly(v);
                if (!mounted) return;
                setState(() => _wifiOnly = v);
                if (!v) DownloadManager.instance.resumeAll();
              },
            ),
            _divider(),
            _switchTile(
              icon: Icons.cloud_download_outlined,
              title: 'Auto-download new chapters',
              subtitle:
                  'For library series when a new chapter is found. Per-series option is on each series page.',
              value: _autoDownload,
              onChanged: (v) async {
                await DownloadSettings.setAutoGlobal(v);
                if (mounted) setState(() => _autoDownload = v);
              },
            ),
            _divider(),
            _switchTile(
              icon: Icons.auto_delete_outlined,
              title: 'Delete chapter after reading',
              subtitle: 'Removes the download once you finish the chapter',
              value: _deleteAfterRead,
              onChanged: (v) async {
                await DownloadSettings.setDeleteAfterRead(v);
                if (mounted) setState(() => _deleteAfterRead = v);
              },
            ),
            _divider(),
            _tile(
              icon: Icons.sd_storage_outlined,
              title: 'Storage limit warning',
              subtitle: _storageLimitMb == 0
                  ? 'Off — no warning'
                  : 'Warn when downloads pass $_storageLimitMb MB',
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final mb in const [0, 500, 1000, 2000, 5000])
                    NeonPill(
                      label: mb == 0 ? 'Off' : '$mb MB',
                      selected: _storageLimitMb == mb,
                      onTap: () async {
                        await DownloadSettings.setStorageLimitMb(mb);
                        if (mounted) {
                          setState(() => _storageLimitMb = mb);
                        }
                      },
                    ),
                ],
              ),
            ),
            _divider(),
            _tile(
              icon: Icons.storage_outlined,
              title: 'Storage used',
              subtitle: 'Cached images and downloaded chapters',
              trailing: _storageLoading
                  ? const ShimmerBox(width: 48, height: 14, radius: 7)
                  : Text(
                      _formatBytes(_storageBytes),
                      style: TextStyle(
                        color: XcomixTheme.modePrimary(store.adult),
                        fontWeight: FontWeight.w700,
                        fontSize: 14,
                      ),
                    ),
            ),
            _divider(),
            _tile(
              icon: Icons.delete_outline,
              title: 'Clear downloads',
              subtitle: 'Removes downloaded chapters from this device',
              trailing:
                  const Icon(Icons.chevron_right, color: XcomixTheme.dimText),
              onTap: _clearing ? null : _clearDownloads,
            ),
            _divider(),
            _tile(
              icon: Icons.cached_outlined,
              title: 'Clear image cache',
              subtitle: 'Removes cached covers and pages',
              trailing:
                  const Icon(Icons.chevron_right, color: XcomixTheme.dimText),
              onTap: _clearing ? null : _clearImageCache,
            ),
          ]),
          const SizedBox(height: 20),
          // ---- Notifications ----
          _sectionTitle('Notifications'),
          _groupCard([
            _tile(
              icon: Icons.notifications_active_outlined,
              title: 'Notify me of new releases',
              subtitle: _notifyBlocked
                  ? 'Notifications are blocked in system settings — enable them for Omvera, then turn this on again'
                  : _notifyNewChapters
                      ? 'Checks bookmarked anime, movies, drama, manga & novels every hour in the background'
                      : 'New chapter & episode checks are off',
              trailing: Switch(
                value: _notifyNewChapters,
                activeColor: XcomixTheme.modePrimary(store.adult),
                activeTrackColor:
                    XcomixTheme.modeSecondary(store.adult).withOpacity(0.45),
                inactiveThumbColor: XcomixTheme.dimText,
                inactiveTrackColor: Colors.white.withOpacity(0.12),
                onChanged: _setNotifyNewChapters,
              ),
            ),
            _divider(),
            _tile(
              icon: Icons.refresh_outlined,
              title: 'Check for new releases now',
              subtitle: 'Scans bookmarked anime, movies, drama, manga & novels',
              trailing: _checkingNow
                  ? const ShimmerBox(width: 20, height: 20, radius: 10)
                  : const Icon(Icons.chevron_right,
                      size: 20, color: XcomixTheme.dimText),
              onTap: _checkingNow ? null : _checkNow,
            ),
          ]),
          if (store.media == MediaMode.manga) ...[
            const SizedBox(height: 20),
            // ---- Content (Manga only) ----
            _sectionTitle('Content'),
            _groupCard([
              _tile(
                icon: Icons.shield_outlined,
                title: '18+ content',
                subtitle: store.adult
                    ? '18+ — adult titles visible'
                    : 'Safe — adult titles hidden',
                trailing: Switch(
                  value: store.adult,
                  activeColor: XcomixTheme.modePrimary(store.adult),
                  activeTrackColor:
                      XcomixTheme.modeSecondary(store.adult).withOpacity(0.45),
                  inactiveThumbColor: XcomixTheme.dimText,
                  inactiveTrackColor: Colors.white.withOpacity(0.12),
                  onChanged: _onContentModeChanged,
                ),
              ),
            ]),
          ],
          const SizedBox(height: 20),
          // ---- Account ----
          _sectionTitle('Account'),
          _groupCard([
            if (store.loggedIn) ...[
              _tile(
                icon: Icons.person_outline,
                title:
                    '${store.user?['username'] ?? store.user?['email'] ?? 'Account'}',
                subtitle: store.user?['email'] != null &&
                        store.user?['email'] != store.user?['username']
                    ? '${store.user?['email']}'
                    : 'Signed in — library syncs across devices',
              ),
            ] else
              _tile(
                icon: Icons.person_outline,
                title: 'Not signed in',
                subtitle: 'Sign in to sync bookmarks and history',
              ),
          ]),
          const SizedBox(height: 12),
          if (store.loggedIn)
            NeonButton(
              label: 'Sign out',
              icon: Icons.logout,
              onPressed: _confirmSignOut,
            )
          else
            NeonButton(
              label: 'Sign in / Register',
              icon: Icons.login,
              onPressed: _showAuthSheet,
            ),
          const SizedBox(height: 20),
          // ---- Feedback ----
          _sectionTitle('Feedback'),
          _groupCard([
            _tile(
              icon: Icons.feedback_outlined,
              title: 'Report a bug / Request a feature',
              subtitle: 'Tell us what broke or what you would like to see',
              trailing: const Icon(Icons.chevron_right,
                  size: 20, color: XcomixTheme.dimText),
              onTap: () {
                Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const FeedbackScreen()),
                );
              },
            ),
          ]),
          const SizedBox(height: 20),
          // ---- About ----
          _sectionTitle('About'),
          _groupCard([
            _tile(
              icon: Icons.info_outline,
              title: 'Omvera',
              // Unknown when the version cannot be read (see _version):
              // never a stale hardcoded fallback.
              subtitle: _version.isNotEmpty
                  ? 'Every story One app · Version $_version'
                  : 'Every story One app · Version unknown',
            ),
            _divider(),
            _tile(
              icon: Icons.public,
              title: 'Website',
              subtitle: 'xcomix.top',
              trailing: const Icon(Icons.chevron_right,
                  size: 20, color: XcomixTheme.dimText),
              onTap: _openWebsite,
            ),
            _divider(),
            // Manual update check (v1.5.2): the launch-time check is
            // silent when there is no update, and Settings had no
            // way to check at all.
            _tile(
              icon: Icons.system_update_outlined,
              title: 'Check for updates',
              subtitle: _checkingUpdate
                  ? 'Checking…'
                  : 'See if a newer version is available',
              trailing: _checkingUpdate
                  ? const ShimmerBox(width: 20, height: 20, radius: 10)
                  : const Icon(Icons.chevron_right,
                      size: 20, color: XcomixTheme.dimText),
              onTap: _checkingUpdate ? null : _checkForUpdates,
            ),
            _divider(),
            // Re-view the first-run welcome guide (v1.3.2).
            _tile(
              icon: Icons.help_outline,
              title: 'View welcome guide',
              subtitle: 'Anime, Movies, Drama, Manga & Novels tour',
              trailing: const Icon(Icons.chevron_right,
                  size: 20, color: XcomixTheme.dimText),
              onTap: () {
                Navigator.of(context).push(
                  MaterialPageRoute(
                      builder: (_) => const OnboardingScreen(firstRun: false)),
                );
              },
            ),
          ]),
        ],
      ),
    );
  }

  Widget _sectionTitle(String title) {
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 8),
      child: Text(title.toUpperCase(), style: XcomixTheme.microLabel),
    );
  }

  Widget _groupCard(List<Widget> children) {
    return GlassPanel(
      radius: 16,
      padding: EdgeInsets.zero,
      child: Column(children: children),
    );
  }

  Widget _divider() {
    return Container(
      height: 1,
      margin: const EdgeInsets.only(left: 56),
      color: Colors.white.withOpacity(0.08),
    );
  }

  Widget _tile({
    required IconData icon,
    required String title,
    String? subtitle,
    Widget? trailing,
    VoidCallback? onTap,
  }) {
    // Mode-aware tile accent (v1.7.5 audit): cyan in safe mode,
    // ember in adult mode. The enclosing build watches the store,
    // so a mode switch rebuilds the tiles.
    final accent = XcomixTheme.modePrimary(context.read<AppStore>().adult);
    return ListTile(
      leading: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: accent.withOpacity(0.12),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: accent.withOpacity(0.25)),
        ),
        child: Icon(icon, size: 20, color: accent),
      ),
      title: Text(title,
          style: const TextStyle(
              fontWeight: FontWeight.w600, color: XcomixTheme.text)),
      subtitle: subtitle != null
          ? Text(subtitle, style: const TextStyle(color: XcomixTheme.dimText))
          : null,
      trailing: trailing,
      onTap: onTap,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    );
  }
}
