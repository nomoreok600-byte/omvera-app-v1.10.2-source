// Local new-chapter notifications (v1.4.9, item 13): NO server, NO
// Firebase/FCM — a periodic background task checks the user's own
// bookmarked titles and shows a local notification when a new chapter
// appears, even when the app is closed.
//
// How it works:
// - [NewChapterNotifications.initialize] (called from main) sets up
//   flutter_local_notifications, registers the WorkManager background
//   task, and — when the toggle is on — schedules the periodic check
//   (every 2 hours, only with network, kept across reboots by
//   WorkManager; RECEIVE_BOOT_COMPLETED is declared in the manifest).
// - The worker ([newChapterCallbackDispatcher], a top-level
//   entry-point) loads the watched titles from SharedPreferences —
//   guest bookmarks + the cached server library, filtered to the
//   CURRENT content mode (a safe-mode user must never get a
//   notification naming an adult title) — fetches each title's
//   chapter list through CatalogService.detail, and notifies via
//   [NewChapterChecker] (first run baselines silently, a re-run never
//   re-notifies for the same chapter).
// - Tapping a notification opens the app to that title's detail
//   screen (payload carries the manga snapshot; DetailScreen takes
//   only a Manga, so the tap opens the detail, not the chapter
//   directly — the new chapter is the last row of its chapter list).
//
// Safety: the worker is capped (20 titles/run, 60s per title, 8 min
// total budget) and never throws — a failed check just retries next
// run, with nothing shown to the user. Checks are periodic, so a new
// chapter is found at the next check, not instantly; Android battery
// optimisation can delay background work further.
//
// Testability: the scheduler, the notifier and the permission request
// are injectable, so widget/unit tests can drive [setEnabled] and the
// tap routing without a device.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:workmanager/workmanager.dart';

import 'anime/anime_api.dart';
import 'anime/anime_detail.dart';
import 'anime/anime_library.dart';
import 'anime/anime_models.dart';
import 'catalog.dart';
import 'movies/movie_api.dart';
import 'movies/movie_detail.dart';
import 'movies/movie_library.dart';
import 'movies/movie_models.dart';
import 'novels/novel_downloads.dart';
import 'sources/registry.dart';
import 'download_notifications.dart';
import 'download_settings.dart';
import 'downloads.dart';
import 'models.dart';
import 'new_chapter_checker.dart';
import 'screens/detail.dart';

/// Background-work scheduler behind [NewChapterNotifications]. The
/// real implementation is WorkManager; tests inject a recording fake.
abstract class BackgroundWorkScheduler {
  Future<void> registerPeriodic({
    required String uniqueName,
    required String taskName,
    required Duration frequency,
  });

  Future<void> cancel(String uniqueName);
}

class WorkmanagerScheduler implements BackgroundWorkScheduler {
  @override
  Future<void> registerPeriodic({
    required String uniqueName,
    required String taskName,
    required Duration frequency,
  }) =>
      Workmanager().registerPeriodicTask(
        uniqueName,
        taskName,
        frequency: frequency,
        constraints: Constraints(networkType: NetworkType.connected),
        // update (v1.8.5): keep() froze the FIRST registration
        // forever — an old/broken schedule never refreshed.
        existingWorkPolicy: ExistingWorkPolicy.update,
      );

  @override
  Future<void> cancel(String uniqueName) =>
      Workmanager().cancelByUniqueName(uniqueName);
}

/// Shows a "new chapter" notification. The real implementation is
/// flutter_local_notifications; tests inject a recording fake.
abstract class ChapterNotifier {
  Future<void> showNewChapter(Manga manga, Chapter chapter);
}

class LocalChapterNotifier implements ChapterNotifier {
  LocalChapterNotifier(this._plugin);

  final FlutterLocalNotificationsPlugin _plugin;

  @override
  Future<void> showNewChapter(Manga manga, Chapter chapter) async {
    final label = chapter.number.isNotEmpty
        ? 'Chapter ${chapter.number}'
        : 'A new chapter';
    // Cover art (v1.8.5): best-effort big-picture + large icon from
    // the series cover; any failure falls back to the plain alert.
    String? coverPath;
    if (manga.coverUrl.isNotEmpty) {
      try {
        coverPath = await _downloadCover(manga);
      } catch (_) {
        coverPath = null;
      }
    }
    await _plugin.show(
      NewChapterNotifications.notificationIdFor(manga.id),
      'New chapter: ${manga.title}',
      '$label is out now — tap to read it.',
      NotificationDetails(
        android: AndroidNotificationDetails(
          NewChapterNotifications.channelId,
          NewChapterNotifications.channelName,
          channelDescription: NewChapterNotifications.channelDescription,
          importance: Importance.high,
          priority: Priority.high,
          autoCancel: true,
          largeIcon:
              coverPath == null ? null : FilePathAndroidBitmap(coverPath),
          styleInformation: coverPath == null
              ? null
              : BigPictureStyleInformation(
                  FilePathAndroidBitmap(coverPath),
                  hideExpandedLargeIcon: true,
                ),
        ),
      ),
      payload: NewChapterNotifications.payloadFor(manga, chapter),
    );
  }

  /// New official anime episode alert (v1.9.3). Payload carries
  /// the anime snapshot so a tap opens its detail screen.
  Future<void> showNewAnimeEpisode(
      AnimeTitle anime, AnimeEpisode episode) async {
    final label = episode.number != null
        ? 'Episode ${episode.number}'
        : 'A new episode';
    await _plugin.show(
      NewChapterNotifications.notificationIdFor('anime:${anime.id}'),
      'New episode: ${anime.title}',
      '$label is out now — tap to watch it.',
      const NotificationDetails(
        android: AndroidNotificationDetails(
          NewChapterNotifications.channelId,
          NewChapterNotifications.channelName,
          channelDescription: NewChapterNotifications.channelDescription,
          importance: Importance.high,
          priority: Priority.high,
          autoCancel: true,
        ),
      ),
      payload: jsonEncode({
        'anime': anime.toJson(),
        'episode_number': episode.number,
      }),
    );
  }

  /// New TV series episode alert. Payload carries the show snapshot
  /// so tapping opens its detail screen.
  Future<void> showNewMovieEpisode(
      MovieItem item, MovieEpisode episode) async {
    final epCode = episode.label;
    await _plugin.show(
      NewChapterNotifications.notificationIdFor('movie:${item.id}'),
      'New episode: ${item.title}',
      '$epCode is out now — tap to watch it.',
      const NotificationDetails(
        android: AndroidNotificationDetails(
          NewChapterNotifications.channelId,
          NewChapterNotifications.channelName,
          channelDescription: NewChapterNotifications.channelDescription,
          importance: Importance.high,
          priority: Priority.high,
          autoCancel: true,
        ),
      ),
      payload: jsonEncode({
        'movie': item.toJson(),
        'season': episode.season,
        'episode': episode.episode,
      }),
    );
  }

  Future<String?> _downloadCover(Manga manga) async {
    final uri = Uri.tryParse(manga.coverUrl);
    if (uri == null || !uri.hasScheme) return null;
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);
    try {
      final request = await client.getUrl(uri);
      request.headers.set(HttpHeaders.userAgentHeader, 'Mozilla/5.0');
      final response =
          await request.close().timeout(const Duration(seconds: 15));
      if (response.statusCode != 200) return null;
      final bytes = await response
          .fold<List<int>>(<int>[], (acc, chunk) => acc..addAll(chunk)).timeout(
              const Duration(seconds: 15));
      if (bytes.isEmpty || bytes.length > 2 * 1024 * 1024) return null;
      final file = File(
          '${Directory.systemTemp.path}/xcomix-cover-${NewChapterNotifications.notificationIdFor(manga.id)}.jpg');
      await file.writeAsBytes(bytes, flush: true);
      return file.path;
    } finally {
      client.close(force: true);
    }
  }
}

/// Last-known chapters persisted in SharedPreferences.
class PrefsLastKnownStore implements LastKnownChapterStore {
  PrefsLastKnownStore(this._prefs);

  final SharedPreferences _prefs;

  Map<String, dynamic> _map() {
    try {
      final raw = _prefs.getString(NewChapterNotifications.kLastKnown);
      if (raw == null || raw.isEmpty) return {};
      final decoded = jsonDecode(raw);
      return decoded is Map<String, dynamic> ? decoded : {};
    } catch (_) {
      return {};
    }
  }

  @override
  String? lastKnownNumber(String mangaId) {
    final entry = _map()[mangaId];
    return entry is Map ? '${entry['number'] ?? ''}'.ifEmptyNull : null;
  }

  @override
  String? lastKnownId(String mangaId) {
    final entry = _map()[mangaId];
    return entry is Map ? '${entry['id'] ?? ''}'.ifEmptyNull : null;
  }

  @override
  Future<void> saveLastKnown(Manga manga, Chapter chapter) async {
    final map = _map();
    map[manga.id] = {'number': chapter.number, 'id': chapter.id};
    await _prefs.setString(NewChapterNotifications.kLastKnown, jsonEncode(map));
  }
}

extension on String {
  String? get ifEmptyNull => isEmpty ? null : this;
}

/// Background entry-point: WorkManager runs this in a background
/// isolate when the periodic task fires (app closed, or after a
/// reboot). Must be top-level and kept alive by the entry-point
/// pragma. It never throws: a failed run returns true so WorkManager
/// simply tries again at the next interval.
@pragma('vm:entry-point')
void newChapterCallbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    try {
      return await NewChapterNotifications().runBackgroundCheck();
    } catch (_) {
      return true;
    }
  });
}

class NewChapterNotifications {
  NewChapterNotifications({
    FlutterLocalNotificationsPlugin? plugin,
    BackgroundWorkScheduler? scheduler,
    ChapterNotifier? notifier,
    Future<bool> Function()? permissionRequester,
  })  : _plugin = plugin ?? FlutterLocalNotificationsPlugin(),
        _scheduler = scheduler ?? WorkmanagerScheduler(),
        _notifier = notifier,
        _permissionRequester = permissionRequester;

  // ---- Identifiers ----
  static const String taskName = 'xcomix-new-chapter-check';
  static const String uniqueName = taskName;
  static const String channelId = 'xcomix_new_chapters';
  static const String channelName = 'New chapters & episodes';
  static const String channelDescription =
      'Alerts when bookmarked anime, TV series, manga, or novels release a new chapter or episode';

  // ---- Prefs keys ----
  /// "Notify me of new chapters & episodes" toggle. Default ON.
  static const String kEnabled = 'xcomix_notify_new_chapters';
  static const String kPermissionAsked = 'xcomix_notify_permission_asked';
  static const String kLastKnown = 'xcomix_last_known_chapters';
  static const String kLastKnownAnimeEps = 'xcomix_last_known_anime_eps';
  static const String kLastKnownMovieEps = 'xcomix_last_known_movie_eps';
  static const String kCheckCursor = 'xcomix_new_chapter_check_cursor';
  static const String kMovieCheckCursor = 'xcomix_movie_check_cursor';
  static const String kLastCheckAt = 'xcomix_new_chapter_last_check_at';

  /// Keys below MUST match AppStore's private keys (store.dart):
  /// guest bookmarks + the persisted server-library cache.
  static const String _kGuestBookmarks = 'xcomix_guest_bookmarks';
  static const String _kCachedServerLibrary = 'xcomix_cached_server_library';
  static const String _kAdult = 'xcomix_adult';

  // ---- Budgets (keep the worker cheap and safe) ----
  /// Periodic check interval (WorkManager minimum is 15 minutes).
  static const Duration checkInterval = Duration(hours: 1);

  /// Max titles checked in one run.
  static const int maxTitlesPerRun = 20;
  static const int maxSeriesPerRun = 15;

  /// Hard ceiling on one title's chapter-list fetch (the catalog's
  /// own fetches are activity-bounded, but fallback chains can stack).
  static const Duration perTitleTimeout = Duration(seconds: 60);

  /// Hard ceiling on the whole run (WorkManager kills long tasks).
  static const Duration runBudget = Duration(minutes: 8);

  final FlutterLocalNotificationsPlugin _plugin;
  final BackgroundWorkScheduler _scheduler;
  final ChapterNotifier? _notifier;
  final Future<bool> Function()? _permissionRequester;
  GlobalKey<NavigatorState>? _navigatorKey;
  bool _pluginInitialized = false;

  /// One-time setup from main(): notification plugin, WorkManager
  /// registration, and — when the toggle is on — the periodic check.
  /// Never throws: a failure here must never stop the app starting.
  static Future<NewChapterNotifications> initialize({
    required GlobalKey<NavigatorState> navigatorKey,
  }) async {
    final service = NewChapterNotifications();
    service._navigatorKey = navigatorKey;
    try {
      await service._ensurePluginInitialized();
      if (Platform.isAndroid || Platform.isIOS) {
        await Workmanager().initialize(newChapterCallbackDispatcher);
      }
      if (await service.isEnabled()) {
        await service._schedule();
      }
      // App launched from a notification tap: route once the first
      // frame (and the navigator) exists.
      final launch = await service._plugin.getNotificationAppLaunchDetails();
      final payload = launch?.notificationResponse?.payload;
      if (launch?.didNotificationLaunchApp == true && payload != null) {
        WidgetsBinding.instance
            .addPostFrameCallback((_) => service._routeToPayload(payload));
      }
    } catch (_) {
      // Notifications are best-effort; the app works without them.
    }
    return service;
  }

  Future<void> _ensurePluginInitialized() async {
    if (_pluginInitialized) return;
    await _plugin.initialize(
      const InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      ),
      onDidReceiveNotificationResponse: (response) {
        // Download progress actions (v1.7.7) share this plugin.
        final action = response.actionId;
        if (action == 'pause' || action == 'cancel') {
          DownloadNotifications.onAction?.call(action!);
          return;
        }
        _routeToPayload(response.payload);
      },
    );
    try {
      final android = _plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      await android?.createNotificationChannel(
        const AndroidNotificationChannel(
          channelId,
          channelName,
          description: channelDescription,
          importance: Importance.high,
        ),
      );
    } catch (e) { debugPrint('ignored error: $e'); }
    _pluginInitialized = true;
  }

  /// Whether the user wants new-chapter notifications. Defaults to
  /// true (on) — the toggle is only meaningful once the system
  /// notification permission is granted.
  Future<bool> isEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(kEnabled) ?? true;
  }

  /// Whether the OS currently allows this app to post notifications
  /// (v1.5.2, sequenced item 2 — the D19 gap). The Settings toggle
  /// used to read only the prefs bool (default ON), but on a fresh
  /// install the Android 13+ permission is never requested until the
  /// user toggles it in Settings — so notifications could silently
  /// never appear while the toggle showed ON.
  ///
  /// API verified against the installed flutter_local_notifications
  /// v19.5.0 (pubspec.lock): [AndroidFlutterLocalNotificationsPlugin]
  /// has `Future<bool?> areNotificationsEnabled()` — on Android 13+
  /// it reports the POST_NOTIFICATIONS permission, on older Android
  /// whether notifications are enabled (on by default). There is
  /// deliberately NO Platform.isAndroid guard here:
  /// [FlutterLocalNotificationsPlugin.resolvePlatformSpecificImplementation]
  /// already returns null off Android (plugin docs), so the resolve
  /// IS the platform check — and a Platform guard would make the
  /// method unreachable from host tests, where the Android impl is
  /// registered and the channel is mocked instead. A null answer or
  /// any failure reads as allowed ("unknown", not "denied"): the
  /// toggle must never flip off over an unreadable system state,
  /// only over a definite denial.
  Future<bool> areNotificationsEnabled() async {
    try {
      final android = _plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      final enabled = await android?.areNotificationsEnabled();
      return enabled ?? true;
    } catch (_) {
      return true;
    }
  }

  /// One-time first-launch permission request (v1.7.5).
  ///
  /// ROOT CAUSE (user report 2026-12-03 ~04:33): the toggle defaults
  /// ON and [initialize] schedules the background work at startup,
  /// but on Android 13+ the OS silently drops every notification
  /// until the POST_NOTIFICATIONS runtime permission is granted —
  /// and nothing ever asked for it. The only ask was flipping the
  /// toggle in Settings, which a user who never opens Settings never
  /// sees. So the worker could run, find new chapters and "notify"
  /// into the void forever. This asks once, after the first frame
  /// (called from MainShell, never from initialize, so it can never
  /// block startup behind the 15 s cold-start guard). A denial is
  /// recorded like a grant — the prompt is once-only, and Settings
  /// keeps showing the blocked hint with the way back.
  Future<void> requestPermissionIfNeeded() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!(prefs.getBool(kEnabled) ?? true)) return;
      if (prefs.getBool(kPermissionAsked) == true) return;
      final request = _permissionRequester ?? requestPermission;
      await request();
      // Record the ask on every path (the real requestPermission
      // records it itself; a test fake would not) so the prompt is
      // once-only even if the request itself failed.
      await prefs.setBool(kPermissionAsked, true);
    } catch (e) { debugPrint('ignored error: $e'); }
  }

  /// Request the Android 13+ runtime notification permission.
  /// Returns true when notifications can be shown.
  Future<bool> requestPermission() async {
    if (!Platform.isAndroid) return true;
    try {
      final android = _plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      final granted = await android?.requestNotificationsPermission() ?? false;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(kPermissionAsked, true);
      return granted;
    } catch (_) {
      return false;
    }
  }

  /// Turn new-chapter notifications on or off. Returns the resulting
  /// enabled state. Turning on requests the system permission first:
  /// if it is denied, the toggle stays off and no work is scheduled.
  /// Turning off cancels the periodic work immediately.
  Future<bool> setEnabled(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    if (value) {
      final request = _permissionRequester ?? requestPermission;
      if (!await request()) {
        await prefs.setBool(kEnabled, false);
        await _scheduler.cancel(uniqueName);
        return false;
      }
      await prefs.setBool(kEnabled, true);
      await _schedule();
      return true;
    }
    await prefs.setBool(kEnabled, false);
    await _scheduler.cancel(uniqueName);
    return false;
  }

  Future<void> _schedule() async {
    try {
      await _scheduler.registerPeriodic(
        uniqueName: uniqueName,
        taskName: taskName,
        frequency: checkInterval,
      );
    } catch (_) {
      // Scheduling is best-effort; the toggle still records the wish.
    }
  }

  /// Foreground check used by Settings ("Check for new chapters
  /// now"). Returns the full check result (v1.7.5: was just the
  /// notified count, so Settings could not tell "checked, nothing
  /// new" from "couldn't check anything" — and told the user "No
  /// new chapters" when every title had failed to fetch).
  /// Notify + auto-download (v1.7.7): when the user opted in
  /// (globally or per series), the new chapter is queued for
  /// download with its series info persisted. Mode partition and
  /// Wi-Fi-only are respected inside the decision + queue gate.
  Future<void> _onNewChapter(
      ChapterNotifier notifier, Manga manga, Chapter chapter) async {
    await notifier.showNewChapter(manga, chapter);
    try {
      final prefs = await SharedPreferences.getInstance();
      final adultMode = prefs.getString(_kAdult) == '1';
      final should = DownloadSettings.shouldAutoDownload(
        global: await DownloadSettings.autoGlobal(),
        perSeries: await DownloadSettings.autoForSeries(manga.id),
        seriesIsAdult: manga.isAdult,
        adultMode: adultMode,
        wifiOnly: await DownloadSettings.wifiOnly(),
        onWifi: await DownloadSettings.isOnWifi(),
      );
      if (!should) return;
      if (isNovelManga(manga)) {
        final novelCatalog = CatalogService(
            safeSources: SourceRegistry.novelSourcesList,
            adultSources: const []);
        await NovelDownloads.instance.downloadChapters(manga, [chapter],
            fetch: (c) => novelCatalog.chapterText(manga, c));
        return;
      }
      final detail = await CatalogService().detail(manga);
      final fresh =
          detail.chapters.where((c) => c.id == chapter.id).firstOrNull ??
              chapter;
      await DownloadManager.instance
          .downloadChapters(detail.manga, [fresh], detail: detail);
    } catch (_) {
      // Auto-download is best-effort; the notification already went
      // out and the chapter can be downloaded manually.
    }
  }

  Future<NewChapterCheckResult> runCheckNow(List<Manga> titles) async {
    final prefs = await SharedPreferences.getInstance();
    await _ensurePluginInitialized();
    final notifier = _notifier ?? LocalChapterNotifier(_plugin);
    return NewChapterChecker().check(
      titles: await rotateForRun(prefs, titles),
      fetchChapters: (m) async => (await (isNovelManga(m)
                ? CatalogService(
                    safeSources: SourceRegistry.novelSourcesList,
                    adultSources: const [])
                : CatalogService())
            .detail(m))
        .chapters,
      lastKnown: PrefsLastKnownStore(prefs),
      onNewChapter: (m, c) => _onNewChapter(notifier, m, c),
      maxTitles: maxTitlesPerRun,
      perTitleTimeout: perTitleTimeout,
      deadline: DateTime.now().add(runBudget),
    );
  }

  String _storedAccountKey(SharedPreferences prefs) {
    final userRaw = prefs.getString('xcomix_user');
    if (userRaw == null || userRaw.isEmpty) return 'guest';
    try {
      final user = jsonDecode(userRaw);
      if (user is Map && user['id'] != null) {
        final id = '${user['id']}'.trim();
        if (id.isNotEmpty) return id;
      }
    } catch (e) { debugPrint('ignored error: $e'); }
    return 'guest';
  }

  Map<String, int> _readIntMap(SharedPreferences prefs, String key) {
    try {
      final raw = prefs.getString(key);
      if (raw == null || raw.isEmpty) return {};
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return {};
      final out = <String, int>{};
      decoded.forEach((k, v) {
        final n = (v as num?)?.toInt();
        if (n != null) out['$k'] = n;
      });
      return out;
    } catch (_) {
      return {};
    }
  }

  /// Anime new-episode check: scans ALL bookmarked anime (`watching`/`plan`)
  /// via AniList aired-episode counts AND the Muse Asia RSS feed as a fast
  /// bonus signal. First sighting of a series baselines silently so users
  /// never get flooded; subsequent increases fire one notification per title.
  Future<int> runAnimeEpisodeCheck() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!(prefs.getBool(kEnabled) ?? true)) return 0;
      await _ensurePluginInitialized();
      final lib = AnimeLibrary.instance;
      final account = _storedAccountKey(prefs);
      await lib.bindAccount(account);
      final watchlist = lib.entries
          .where((e) => e.status == 'watching' || e.status == 'plan')
          .map((e) => e.title)
          .toList();
      if (watchlist.isEmpty) return 0;

      final notifier = LocalChapterNotifier(_plugin);
      final notifiedIds = <String>{};
      var count = 0;

      // 1. Primary: AniList GraphQL check for ALL bookmarked anime.
      final byAnilistId = <int, AnimeTitle>{};
      for (final t in watchlist) {
        final rawId = t.rawAnilistId;
        final parsed = rawId != null ? int.tryParse(rawId) : null;
        if (parsed != null && parsed > 0) {
          byAnilistId[parsed] = t;
        }
      }
      if (byAnilistId.isNotEmpty) {
        final known = _readIntMap(prefs, kLastKnownAnimeEps);
        var changed = false;
        try {
          final airedMap = await AnimeApi.instance
              .latestAiredEpisodesForIds(byAnilistId.keys.toList())
              .timeout(const Duration(seconds: 25));
          for (final entry in airedMap.entries) {
            final anime = byAnilistId[entry.key];
            if (anime == null) continue;
            final aired = entry.value;
            final prev = known[anime.id];
            if (prev == null) {
              // Baseline silently on first sight.
              known[anime.id] = aired;
              changed = true;
            } else if (aired > prev) {
              known[anime.id] = aired;
              changed = true;
              notifiedIds.add(anime.id);
              count++;
              try {
                await notifier.showNewAnimeEpisode(
                  anime,
                  AnimeEpisode(
                    number: aired,
                    title: 'Episode $aired',
                    kind: kVideoEpisode,
                    thumbnail: anime.bannerUrl.isNotEmpty
                        ? anime.bannerUrl
                        : anime.coverUrl,
                    anilistId: '${entry.key}',
                  ),
                );
              } catch (e) { debugPrint('ignored error: $e'); }
            }
          }
          if (changed) {
            await prefs.setString(kLastKnownAnimeEps, jsonEncode(known));
          }
        } catch (e) { debugPrint('ignored error: $e'); }
      }

      // 2. Bonus: Muse Asia RSS check for instant official uploads.
      try {
        final videos = await AnimeApi.instance.museLatest();
        if (videos.isNotEmpty) {
          if (lib.seenLedgerEmpty) {
            await lib.markEpisodesSeen(videos.map((v) => v.videoId));
          } else {
            final seen = <String>{
              for (final v in videos)
                if (lib.hasSeenEpisode(v.videoId)) v.videoId,
            };
            final fresh = detectNewAnimeEpisodes(
              watchlist: watchlist,
              latestVideos: videos,
              seenYoutubeIds: seen.isEmpty ? const {'__baseline__'} : seen,
              historyEpisodeByTitle: {
                for (final t in watchlist)
                  t.id: lib.historyFor(t.id)?.episodeNumber,
              },
            );
            for (final f in fresh) {
              if (!notifiedIds.add(f.title.id)) continue;
              count++;
              try {
                await notifier.showNewAnimeEpisode(f.title, f.episode);
              } catch (e) { debugPrint('ignored error: $e'); }
            }
            await lib.markEpisodesSeen(videos.map((v) => v.videoId));
          }
        }
      } catch (e) { debugPrint('ignored error: $e'); }

      return count;
    } catch (_) {
      return 0;
    }
  }

  /// TV series new-episode check: scans watchlisted TV series
  /// (`watching` / `plan`) via Cinemeta metadata and notifies when a newer
  /// already-aired episode appears. Baselines silently on first sight.
  Future<int> runMovieEpisodeCheck() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!(prefs.getBool(kEnabled) ?? true)) return 0;
      await _ensurePluginInitialized();
      final lib = MovieLibrary.instance;
      final account = _storedAccountKey(prefs);
      await lib.bindAccount(account);
      final series = lib.watchlist
          .where((item) => item.isSeries)
          .where((item) {
            final st = lib.statusFor(item.id);
            return st == 'watching' || st == 'plan';
          })
          .toList();
      if (series.isEmpty) return 0;

      // Rotate so lists larger than maxSeriesPerRun still get covered.
      List<MovieItem> batch;
      if (series.length <= maxSeriesPerRun) {
        batch = series;
      } else {
        final cursor = prefs.getInt(kMovieCheckCursor) ?? 0;
        final start = cursor % series.length;
        await prefs.setInt(kMovieCheckCursor, start + maxSeriesPerRun);
        batch = [
          ...series.sublist(start),
          ...series.sublist(0, start),
        ].take(maxSeriesPerRun).toList();
      }

      final known = _readIntMap(prefs, kLastKnownMovieEps);
      final notifier = LocalChapterNotifier(_plugin);
      final now = DateTime.now();
      var changed = false;
      var count = 0;

      for (final item in batch) {
        try {
          final detailed = await MovieApi.instance
              .detail(item)
              .timeout(const Duration(seconds: 25));
          if (detailed.episodes.isEmpty) continue;
          MovieEpisode? latestEp;
          var latestKey = -1;
          for (final ep in detailed.episodes) {
            if (ep.season <= 0 || ep.episode <= 0) continue;
            if (ep.released.isNotEmpty) {
              final dt = DateTime.tryParse(ep.released);
              if (dt != null && dt.isAfter(now)) continue;
            }
            final k = ep.season * 10000 + ep.episode;
            if (k > latestKey) {
              latestKey = k;
              latestEp = ep;
            }
          }
          if (latestEp == null || latestKey <= 0) continue;
          final prev = known[item.id];
          if (prev == null) {
            known[item.id] = latestKey;
            changed = true;
          } else if (latestKey > prev) {
            known[item.id] = latestKey;
            changed = true;
            count++;
            try {
              await notifier.showNewMovieEpisode(detailed, latestEp);
            } catch (e) { debugPrint('ignored error: $e'); }
          }
        } catch (e) { debugPrint('ignored error: $e'); }
      }

      if (changed) {
        await prefs.setString(kLastKnownMovieEps, jsonEncode(known));
      }
      return count;
    } catch (_) {
      return 0;
    }
  }

  /// The background worker's run: loads all watched Manga, Novels, Anime, and
  /// TV Series from SharedPreferences, checks each independently so one
  /// failure never blocks the others, and notifies on new releases.
  Future<bool> runBackgroundCheck() async {
    try {
      WidgetsFlutterBinding.ensureInitialized();
      final prefs = await SharedPreferences.getInstance();
      // Background isolate prefs can be a stale cache snapshot:
      // reload so new bookmarks / mode flips are seen (v1.8.5).
      await prefs.reload();
      if (!(prefs.getBool(kEnabled) ?? true)) return true;
      await _ensurePluginInitialized();

      // 1. Manga & Novels
      try {
        final titles = watchedTitles(prefs);
        if (titles.isNotEmpty) {
          final notifier = _notifier ?? LocalChapterNotifier(_plugin);
          await NewChapterChecker().check(
            titles: await rotateForRun(prefs, titles),
            fetchChapters: (m) async => (await (isNovelManga(m)
                    ? CatalogService(
                        safeSources: SourceRegistry.novelSourcesList,
                        adultSources: const [])
                    : CatalogService())
                .detail(m))
            .chapters,
            lastKnown: PrefsLastKnownStore(prefs),
            onNewChapter: (m, c) => _onNewChapter(notifier, m, c),
            maxTitles: maxTitlesPerRun,
            perTitleTimeout: perTitleTimeout,
            deadline: DateTime.now().add(runBudget),
          );
        }
      } catch (e) { debugPrint('ignored error: $e'); }

      // 2. Bookmarked Anime (AniList + Muse Asia)
      try {
        await runAnimeEpisodeCheck();
      } catch (e) { debugPrint('ignored error: $e'); }

      // 3. Bookmarked TV Series (Movies & TV)
      try {
        await runMovieEpisodeCheck();
      } catch (e) { debugPrint('ignored error: $e'); }

      await prefs.setInt(kLastCheckAt, DateTime.now().millisecondsSinceEpoch);
      return true;
    } catch (_) {
      return true;
    }
  }

  /// Foreground catch-up check: aggressive OEM battery savers can delay/kill
  /// the periodic worker indefinitely, so opening/resuming the app runs the
  /// same check when the last one is over an hour old.
  Future<void> runForegroundCheckIfDue() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!(prefs.getBool(kEnabled) ?? true)) return;
      final last = prefs.getInt(kLastCheckAt) ?? 0;
      final due = DateTime.now().millisecondsSinceEpoch - last >
          checkInterval.inMilliseconds;
      if (!due) return;
      await prefs.setInt(kLastCheckAt, DateTime.now().millisecondsSinceEpoch);
      final titles = watchedTitles(prefs);
      if (titles.isNotEmpty) {
        try {
          await runCheckNow(titles);
        } catch (e) { debugPrint('ignored error: $e'); }
      }
      try {
        await runAnimeEpisodeCheck();
      } catch (e) { debugPrint('ignored error: $e'); }
      try {
        await runMovieEpisodeCheck();
      } catch (e) { debugPrint('ignored error: $e'); }
    } catch (e) { debugPrint('ignored error: $e'); }
  }

  /// Titles the worker watches: guest bookmarks + cached server
  /// library, de-duplicated by manga id, filtered to the CURRENT
  /// content mode (a safe-mode user must never be notified about an
  /// adult title). Public + static so tests can drive it with mock
  /// prefs and so Settings can reuse the same list for "Check now".
  /// Rotate the watched list per run (v1.8.2): the checker takes
  /// the first [maxTitlesPerRun], so without rotation titles past
  /// 20 were never checked, ever.
  static Future<List<Manga>> rotateForRun(
      SharedPreferences prefs, List<Manga> titles) async {
    if (titles.length <= maxTitlesPerRun) return titles;
    final cursor = prefs.getInt(kCheckCursor) ?? 0;
    final start = cursor % titles.length;
    await prefs.setInt(kCheckCursor, start + maxTitlesPerRun);
    return [...titles.sublist(start), ...titles.sublist(0, start)];
  }

  static List<Manga> watchedTitles(SharedPreferences prefs) {
    final adult = prefs.getString(_kAdult) == '1';
    final byId = <String, Manga>{};
    try {
      final guest = prefs.getStringList(_kGuestBookmarks) ?? const [];
      for (final raw in guest) {
        try {
          final m = Manga.fromJson(jsonDecode(raw) as Map<String, dynamic>);
          byId[m.id] = m;
        } catch (e) { debugPrint('ignored error: $e'); }
      }
    } catch (e) { debugPrint('ignored error: $e'); }
    try {
      final raw = prefs.getString(_kCachedServerLibrary);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          for (final entry in decoded.whereType<Map>()) {
            try {
              final lib = LibraryEntry.fromJson(entry.cast<String, dynamic>());
              byId[lib.manga.id] = lib.manga;
            } catch (e) { debugPrint('ignored error: $e'); }
          }
        }
      }
    } catch (e) { debugPrint('ignored error: $e'); }
    // Novels are Safe-only and always watched; manga titles follow
    // the stored Safe/18+ mode.
    return byId.values
        .where((m) => isNovelManga(m) || m.isAdult == adult)
        .toList();
  }

  /// Stable notification id per title (Dart String.hashCode is not
  /// stable across runs, so a small FNV hash is used): re-notifying
  /// for the same title replaces its previous notification.
  static int notificationIdFor(String mangaId) {
    var hash = 2166136261;
    for (final unit in mangaId.codeUnits) {
      hash ^= unit;
      hash = (hash * 16777619) & 0x7fffffff;
    }
    return hash;
  }

  /// Notification tap payload: the manga snapshot + the new chapter.
  static String payloadFor(Manga manga, Chapter chapter) => jsonEncode({
        'manga_id': manga.id,
        'slug': manga.slug,
        'title': manga.title,
        'cover_url': manga.coverUrl,
        'source': manga.source,
        'source_url': manga.sourceUrl,
        'is_adult': manga.isAdult,
        'chapter_id': chapter.id,
        'chapter_number': chapter.number,
      });

  /// Rebuild a Manga from a tap payload, or null when the payload is
  /// missing or corrupt (a tap then simply opens the app).
  static Manga? mangaFromPayload(String? payload) {
    if (payload == null || payload.isEmpty) return null;
    try {
      final j = jsonDecode(payload) as Map<String, dynamic>;
      return Manga(
        id: '${j['manga_id'] ?? ''}',
        slug: '${j['slug'] ?? ''}',
        title: '${j['title'] ?? 'Untitled'}',
        coverUrl: '${j['cover_url'] ?? ''}',
        status: '',
        type: '',
        isAdult: j['is_adult'] == true,
        source: '${j['source'] ?? ''}',
        sourceUrl: '${j['source_url'] ?? ''}',
      );
    } catch (_) {
      return null;
    }
  }

  /// Route a notification tap to the title's detail screen. A tap
  /// with no usable payload (or no navigator yet) just opens the app.
  void _routeToPayload(String? payload) {
    // Anime episode alert (v1.9.3): payload carries the snapshot.
    if (payload != null && payload.contains('"anime"')) {
      try {
        final j = jsonDecode(payload) as Map<String, dynamic>;
        final animeJson = j['anime'];
        final nav = _navigatorKey?.currentState;
        if (animeJson is Map && nav != null) {
          final anime =
              AnimeTitle.fromJson(animeJson.cast<String, dynamic>());
          if (anime.id.isNotEmpty) {
            nav.push(MaterialPageRoute(
                builder: (_) => AnimeDetailScreen(anime: anime)));
            return;
          }
        }
      } catch (e) { debugPrint('ignored error: $e'); }
    }
    // TV series episode alert: payload carries the MovieItem snapshot.
    if (payload != null && payload.contains('"movie"')) {
      try {
        final j = jsonDecode(payload) as Map<String, dynamic>;
        final movieJson = j['movie'];
        final nav = _navigatorKey?.currentState;
        if (movieJson is Map && nav != null) {
          final item =
              MovieItem.fromJson(movieJson.cast<String, dynamic>());
          if (item.id.isNotEmpty) {
            nav.push(MaterialPageRoute(
                builder: (_) => MovieDetailScreen(item: item)));
            return;
          }
        }
      } catch (e) { debugPrint('ignored error: $e'); }
    }
    final manga = mangaFromPayload(payload);
    final nav = _navigatorKey?.currentState;
    if (manga == null || manga.id.isEmpty || nav == null) return;
    nav.push(
      MaterialPageRoute(builder: (_) => DetailScreen(manga: manga)),
    );
  }
}
