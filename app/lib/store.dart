import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'anime/anime_library.dart';
import 'api.dart';
import 'catalog.dart';
import 'cloud_media_sync.dart';
import 'models.dart';
import 'movies/movie_library.dart';
import 'sources/registry.dart';
import 'read_state.dart';
import 'sources/common.dart';
import 'view_events.dart';

/// Content mode: safe only, or 18+ opt-in.
enum ContentMode { safe, adult }

/// Media mode (v1.9.0, user): Manga or Novels — switched from the
/// Profile screen's two side-by-side boxes; switching swaps the
/// whole app. Novels have NO 18+ mode: while novels are active the
/// effective adult flag is always false and the SAFE/18+ toggle is
/// hidden; the stored manga mode is restored on switching back.
/// Canonical order (v1.10.2, user): Anime, Movies, Drama, Manga,
/// Novels — everywhere (switcher, guide, search, settings, library).
/// Persisted by NAME, never by index, so this reorder cannot land
/// an existing user in the wrong mode: stored 'anime'/'movies'/
/// 'drama'/'novels' still map to themselves, and the legacy absent
/// key (old Manga) still maps to Manga.
enum MediaMode { anime, movies, drama, manga, novels }

/// Global app state: content mode, auth token, guest bookmarks, history.
class AppStore extends ChangeNotifier {
  /// Bumped whenever notifications change (mark read / clear all /
  /// delete) so the header bell badge re-syncs immediately, from
  /// whichever screen made the change (v1.8.5).
  final ValueNotifier<int> notificationsChanged = ValueNotifier<int>(0);

  void bumpNotificationsChanged() {
    notificationsChanged.value++;
  }

  static const _kToken = 'xcomix_token';
  static const _kUser = 'xcomix_user';
  static const _kAdult = 'xcomix_adult';
  static const _kMedia = 'xcomix_media_mode';
  static const _kBrowseContent = 'xcomix_browse_content';
  static const _kGuestBookmarks = 'xcomix_guest_bookmarks';

  /// Local reading-status overrides, mangaId -> canonical status
  /// ('reading' / 'plan' / 'complete' / 'dropped'). v1.4.8: the
  /// reading status is persisted locally FIRST (the backend library
  /// table already accepts a status on add, and setLibraryStatus
  /// also sends it there best-effort, but no backend migration was
  /// made in this build — the local map is the source of truth, so a
  /// status survives even if the server ignores it). Applies to
  /// guest bookmarks AND to logged-in titles (on top of the server
  /// status), so the picker works identically in both cases.
  static const _kLibraryStatuses = 'xcomix_library_statuses';
  static const _kContinue = 'xcomix_continue_reading';
  static const _kOnboarding = 'xcomix_onboarding_seen';
  static const _kInstallId = 'xcomix_install_id';

  /// Persisted server library/history cache (v1.4.9): the last
  /// successful /api/library + /api/library/history payloads, so the
  /// Library and You screens can render the real counts from local
  /// data on open instead of flashing 0 while the network loads.
  static const _kCachedServerLibrary = 'xcomix_cached_server_library';
  static const _kCachedServerHistory = 'xcomix_cached_server_history';

  /// Saved chapter lists (v1.7.1): mangaId -> [{id, number, title,
  /// created_at?}] from the last successful live detail load, so the
  /// detail screen can show a title's chapters when a later live load
  /// fails (the user's ~1 KB/s connection times out a 67 KB detail
  /// page, and the saved copy previously carried no chapter list at
  /// all). One JSON map; the 50 most recently saved titles are kept.
  static const _kSavedChapterLists = 'xcomix_saved_chapter_lists';
  static const _kSavedPageLists = 'xcomix_saved_page_lists';

  /// Explicit per-chapter read marks (v1.7.7): mangaId -> ReadMarks
  /// JSON. Local overlay on top of server history / continue-reading;
  /// see read_state.dart for the exact semantics.
  static const _kReadMarks = 'xcomix_read_chapter_marks_v1';
  static const _kAccountMigratedOnce = 'xcomix_account_local_migrated_v1';

  final _secure = const FlutterSecureStorage();
  late SharedPreferences _prefs;
  late XcomixApi api;

  /// Direct-source catalog (manga data comes straight from source sites;
  /// the old backend is dead). One shared instance; CatalogService methods
  /// take `adult` as a parameter, so callers pass `store.adult` per call.
  /// STRICT TWO-MODE (user design 2026-11-08): safe mode queries only the
  /// safe sources, adult mode only the adult sources — never mixed.
  /// Created in [init] so the health reporter can carry the install id.
  late final CatalogService _catalog;

  /// Novel catalog (v1.9.0): second CatalogService over the novel
  /// sources — pagination/merge/genre/health machinery reused.
  late final CatalogService _novelCatalog;

  /// The ACTIVE catalog for the current media. Screens keep calling
  /// store.catalog; switching media swaps what it returns.
  CatalogService get catalog => isNovel ? _novelCatalog : _catalog;
  CatalogService get mangaCatalog => _catalog;
  CatalogService get novelCatalog => _novelCatalog;

  /// Stable anonymous install id (v1.4.0): generated once from
  /// crypto-random bytes, hex-encoded, stored in SharedPreferences and
  /// NEVER regenerated. Sent with feedback / view-events / source-health
  /// calls so guests can use those features without an account. It is
  /// not a login credential and is never shown to the user.
  String get installId => _installId ?? '';
  String? _installId;

  /// Fire-and-forget view-events reporter (v1.4.0). Created in [init]
  /// once the install id exists; posts to /api/views, never blocks
  /// reading and never shows errors.
  late final ViewEventReporter viewEvents;

  bool _ready = false;
  bool get ready => _ready;

  ContentMode _mode = ContentMode.safe;
  ContentMode get mode => _mode;

  MediaMode _media = MediaMode.manga;
  MediaMode get media => _media;
  bool get isAnime => _media == MediaMode.anime;
  bool get isMovies => _media == MediaMode.movies;
  bool get isDrama => _media == MediaMode.drama;
  bool get isNovel => _media == MediaMode.novels;

  /// Stored manga mode (restored when switching back from novels).
  bool get mangaAdult => _mode == ContentMode.adult;

  /// EFFECTIVE adult flag: only Manga has 18+ mode. Anime, Movies & TV,
  /// and Novels are always Safe-only regardless of the stored manga mode.
  bool get adult => _media == MediaMode.manga && _mode == ContentMode.adult;

  /// Device connectivity (v1.3.2 offline banner): true while a check has
  /// confirmed the device is offline. Checked at startup and on Retry;
  /// screens that fail to load also mark it via [noteOffline].
  bool _offline = false;
  bool get offline => _offline;

  /// Guide version: bump when the welcome guide is rebuilt so
  /// existing users see it once as a what's-new (v1.10.0).
  static const onboardingGuideVersion = '1100';

  /// True once the CURRENT welcome guide has been shown.
  bool get onboardingSeen =>
      _prefs.getString(_kOnboarding) == onboardingGuideVersion;

  /// True when an existing user (saw an older guide / had prior
  /// state) should get the what's-new version of the guide.
  bool get onboardingWhatsNew {
    final v = _prefs.getString(_kOnboarding);
    return v != null && v != onboardingGuideVersion;
  }

  String? _token;
  Map<String, dynamic>? _user;
  bool get loggedIn => _token != null && _token!.isNotEmpty;
  Map<String, dynamic>? get user => _user;
  String get accountKey {
    if (!loggedIn) return 'guest';
    final id =
        '${_user?['id'] ?? _user?['username'] ?? _user?['email'] ?? ''}'.trim();
    return id.isEmpty ? 'signed_in' : id;
  }

  String _acctKey(String base) =>
      loggedIn ? '${base}_$accountKey' : base;

  /// Browse content chooser (safe/adult cards) — persisted, mirrors the web.
  /// Null = not chosen yet (chooser will show on first 18+ browse visit).
  String? get browseContent => _prefs.getString(_kBrowseContent);

  AppStore() {
    api = XcomixApi(tokenProvider: () async => _token);
  }

  /// Set in [dispose]: async work (e.g. the DNS probe in
  /// [checkConnectivity]) must not call [notifyListeners] after the
  /// store is disposed — ChangeNotifier throws on that, and a probe
  /// started before disposal can land after it (v1.5.2: the
  /// reader-load-timeout test disposed the store while the probe
  /// was still in flight through the egress relay).
  bool _disposed = false;

  /// Cancel the view-event flush timer. The app never disposes the
  /// store (it lives for the app lifetime); widget tests do, and a
  /// pending periodic timer fails the test at teardown.
  @override
  void dispose() {
    _disposed = true;
    try {
      viewEvents.dispose();
    } catch (_) {
      // init() never ran — no timer to cancel.
    }
    super.dispose();
  }

  Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
    try {
      _token = await _secure.read(key: _kToken);
    } catch (_) {
      // Keystore failure must not hang the splash forever (v1.8.2):
      // start as guest; the user can sign in again.
      _token = null;
      _user = null;
    }
    final userJson = _prefs.getString(_kUser);
    if (userJson != null) {
      try {
        _user = jsonDecode(userJson) as Map<String, dynamic>;
      } catch (e) { debugPrint('ignored error: $e'); }
    }
    _mode =
        _prefs.getString(_kAdult) == '1' ? ContentMode.adult : ContentMode.safe;
    // By name, never index (see MediaMode): enum reorders are safe.
    // Absent/unknown = Manga (the legacy encoding of Manga).
    _media = switch (_prefs.getString(_kMedia)) {
      'anime' => MediaMode.anime,
      'movies' => MediaMode.movies,
      'drama' => MediaMode.drama,
      'manga' => MediaMode.manga,
      'novels' => MediaMode.novels,
      _ => MediaMode.manga,
    };
    // Stable anonymous install id (v1.4.0): generate once, keep forever.
    _installId = _prefs.getString(_kInstallId);
    if (_installId == null || _installId!.isEmpty) {
      final bytes = List<int>.generate(16, (_) => Random.secure().nextInt(256));
      _installId = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
      await _prefs.setString(_kInstallId, _installId!);
    }
    viewEvents = ViewEventReporter(
      post: (events) => api.postViewEvents(events, installId: _installId),
    );
    _catalog = CatalogService(
      installId: _installId,
      healthReporter: (source, status, {installId}) =>
          api.reportSourceHealth(source, status, installId: installId),
    );
    _novelCatalog = CatalogService(
      safeSources: SourceRegistry.novelSourcesList,
      adultSources: const [],
      installId: _installId,
      healthReporter: (source, status, {installId}) =>
          api.reportSourceHealth(source, status, installId: installId),
    );
    // First-run welcome (v1.3.2): show the guide ONLY on a genuinely
    // fresh install. Anyone who already has app state (a login, a
    // bookmark, continue-reading, or an 18+ choice) has used the app
    // before — mark the guide seen silently so it never pops up for
    // them after an update.
    if (_prefs.getString(_kOnboarding) == null) {
      final hasPriorState = _token != null ||
          (_prefs.getStringList(_kGuestBookmarks)?.isNotEmpty ?? false) ||
          (_prefs.getString(_kContinue)?.isNotEmpty ?? false) ||
          _prefs.getString(_kAdult) != null;
      if (hasPriorState) {
        // Existing user: mark as an older guide so the rebuilt
        // guide shows once as a what's-new (skippable), then
        // never again.
        await _prefs.setString(_kOnboarding, '1');
      }
    }
    _ready = true;
    await _migrateLegacyAccountLocalOnce();
    _attachMediaCloudSync();
    await _rebindMediaLibraries();
    _restoreServerCache();
    notifyListeners();
    if (loggedIn) {
      unawaited(refreshServerLibrary());
    }
    // Connectivity is checked after the splash so the offline banner can
    // appear immediately on a cold start with no network.
    unawaited(checkConnectivity());
  }

  Future<void> _migrateLegacyAccountLocalOnce() async {
    if (!loggedIn) return;
    try {
      if (_prefs.getBool(_kAccountMigratedOnce) ?? false) return;
      for (final base in [
        _kLibraryStatuses,
        _kContinue,
        '$_kContinue/positions',
        _kReadMarks,
      ]) {
        final legacy = _prefs.getString(base);
        final scoped = _acctKey(base);
        if (legacy != null && _prefs.getString(scoped) == null) {
          await _prefs.setString(scoped, legacy);
        }
      }
      await _prefs.setBool(_kAccountMigratedOnce, true);
    } catch (e) { debugPrint('ignored error: $e'); }
  }

  Future<void> _rebindMediaLibraries() async {
    final key = accountKey;
    try {
      await Future.wait([
        AnimeLibrary.instance.bindAccount(key),
        MovieLibrary.instance.bindAccount(key),
      ]);
    } catch (e) { debugPrint('ignored error: $e'); }
  }

  void _attachMediaCloudSync() {
    AnimeLibrary.instance.attachCloudSync(
      isActive: () => loggedIn,
      upsertBookmark: (title, status) => api.addToLibrary(
        encodeAnimeCloudId(title.id),
        status: watchStatusToCloud(status),
        title: title.title,
        slug: encodeAnimeSlug(title),
        coverUrl: title.coverUrl,
        type: 'anime',
        mangaStatus: title.status,
        isAdult: false,
        sourceUrl: title.sourceUrl,
      ),
      removeBookmark: (animeId) =>
          api.removeFromLibrary(encodeAnimeCloudId(animeId)),
      pushHistory: (entry) => api.pushHistory(
        encodeAnimeCloudId(entry.title.id),
        encodeAnimeHistoryMeta(
          episodeNumber: entry.episodeNumber,
          positionSec: entry.positionSec,
          audio: entry.audio,
          youtubeId: entry.youtubeId,
        ),
        title: entry.title.title,
        slug: encodeAnimeSlug(entry.title),
        coverUrl: entry.title.coverUrl,
        isAdult: false,
        sourceUrl: entry.title.sourceUrl,
      ),
      removeHistory: (animeId) =>
          api.removeHistory(encodeAnimeCloudId(animeId)),
    );
    MovieLibrary.instance.attachCloudSync(
      isActive: () => loggedIn,
      upsertBookmark: (item, status) => api.addToLibrary(
        encodeMovieCloudId(item.id),
        status: watchStatusToCloud(status),
        title: item.title,
        slug: encodeMovieSlug(item),
        coverUrl: item.posterUrl,
        type: item.isSeries ? 'tv' : 'movie',
        mangaStatus: item.status,
        isAdult: false,
      ),
      removeBookmark: (movieId) =>
          api.removeFromLibrary(encodeMovieCloudId(movieId)),
      pushHistory: (entry) => api.pushHistory(
        encodeMovieCloudId(entry.item.id),
        encodeMovieHistoryMeta(
          season: entry.season,
          episode: entry.episode,
          positionSec: entry.positionSec,
          durationSec: entry.durationSec,
          serverName: entry.serverName,
        ),
        title: entry.item.title,
        slug: encodeMovieSlug(entry.item),
        coverUrl: entry.item.posterUrl,
        isAdult: false,
      ),
      removeHistory: (movieId) =>
          api.removeHistory(encodeMovieCloudId(movieId)),
    );
  }

  /// Restore the persisted server library/history cache into memory.
  /// Corrupt entries are dropped, never crash init: a bad cache just
  /// means the next open fetches fresh (the pre-cache loading state).
  void _restoreServerCache() {
    try {
      final libRaw = _prefs.getString(_kCachedServerLibrary);
      if (libRaw != null && libRaw.isNotEmpty) {
        final decoded = jsonDecode(libRaw);
        if (decoded is List) {
          _cachedLibrary = decoded
              .whereType<Map>()
              .map((e) {
                try {
                  return LibraryEntry.fromJson(e.cast<String, dynamic>());
                } catch (_) {
                  return null;
                }
              })
              .whereType<LibraryEntry>()
              .toList();
        }
      }
      final histRaw = _prefs.getString(_kCachedServerHistory);
      if (histRaw != null && histRaw.isNotEmpty) {
        final decoded = jsonDecode(histRaw);
        if (decoded is List) {
          _cachedHistory = decoded
              .whereType<Map>()
              .map((e) {
                try {
                  return HistoryEntry.fromJson(e.cast<String, dynamic>());
                } catch (_) {
                  return null;
                }
              })
              .whereType<HistoryEntry>()
              .toList();
        }
      }
      if (_cachedLibrary != null || _cachedHistory != null) {
        _serverLibraryLoaded = true;
      }
    } catch (_) {
      _cachedLibrary = null;
      _cachedHistory = null;
    }
  }

  /// DNS-based connectivity probe (no extra dependency): true when the
  /// device can resolve a public host. Updates [offline] and notifies.
  Future<bool> checkConnectivity() async {
    var online = false;
    for (final host in const ['one.one.one.one', 'dns.google']) {
      try {
        final res = await InternetAddress.lookup(host)
            .timeout(const Duration(seconds: 5));
        if (res.isNotEmpty) {
          online = true;
          break;
        }
      } catch (_) {
        // Try the next host.
      }
    }
    // The probe is async: the store may have been disposed while it
    // was in flight. Never notify a disposed notifier (v1.5.2).
    if (_disposed) return online;
    if (_offline != !online) {
      _offline = !online;
      notifyListeners();
    }
    return online;
  }

  /// A network call just failed: assume offline until a check says
  /// otherwise (the banner appears without waiting for the next probe).
  void noteOffline() {
    if (!_offline) {
      _offline = true;
      notifyListeners();
    }
  }

  /// A load just failed somewhere in the app (catalog list, detail,
  /// search, backend call): re-probe connectivity so the offline
  /// banner appears promptly when the device is really offline.
  /// Never marks the device offline itself — a failed catalog or
  /// backend is not proof the device is offline, only a reason to
  /// check. Debounced to one probe per 5s so a screen full of failing
  /// calls cannot spam DNS lookups (v1.4.1 offline fix).
  DateTime? _lastLoadFailedProbe;

  void noteLoadFailed() {
    final now = DateTime.now();
    final last = _lastLoadFailedProbe;
    if (last != null && now.difference(last) < const Duration(seconds: 5)) {
      return;
    }
    _lastLoadFailedProbe = now;
    unawaited(checkConnectivity());
  }

  /// Persist that the welcome guide has been shown.
  Future<void> markOnboardingSeen() async {
    await _prefs.setString(_kOnboarding, onboardingGuideVersion);
    notifyListeners();
  }

  Future<void> setMode(ContentMode mode) async {
    _mode = mode;
    if (mode == ContentMode.adult) {
      await _prefs.setString(_kAdult, '1');
    } else {
      await _prefs.remove(_kAdult);
    }
    notifyListeners();
  }

  /// Switch Manga <-> Novels (Profile boxes). Persists; the shell
  /// remounts tabs on media change (tab keys carry media), and the
  /// stored manga Safe/18+ mode is untouched.
  Future<void> setMediaMode(MediaMode media) async {
    if (_media == media) return;
    _media = media;
    // Always persist the name explicitly (v1.10.2) — including
    // 'manga', which older builds encoded as an absent key. Both
    // encodings read back as Manga above.
    await _prefs.setString(_kMedia, media.name);
    notifyListeners();
  }

  Future<void> setBrowseContent(String? mode) async {
    if (mode == null) {
      await _prefs.remove(_kBrowseContent);
    } else {
      await _prefs.setString(_kBrowseContent, mode);
    }
    notifyListeners();
  }

  // ---- Auth ----

  /// Drop the cached server library/history (account change): the
  /// next signed-in screen must fetch the new account's data, never
  /// flash the previous account's counts.
  Future<void> _clearServerCache() async {
    _authGeneration++;
    _refreshFuture = null;
    _lastRefreshFailure = null;
    _cachedLibrary = null;
    _cachedHistory = null;
    _serverLibraryLoaded = false;
    _serverHistoryFailed = false;
    try {
      await _prefs.remove(_kCachedServerLibrary);
      await _prefs.remove(_kCachedServerHistory);
    } catch (e) { debugPrint('ignored error: $e'); }
  }

  Future<void> login(String identifier, String password) async {
    final r = await api.login(identifier, password);
    if (r.token.isEmpty) throw ApiException('Login failed: no token returned');
    _token = r.token;
    _user = r.user;
    await _clearServerCache();
    await _secure.write(key: _kToken, value: r.token);
    await _prefs.setString(_kUser, jsonEncode(r.user));
    await _migrateLegacyAccountLocalOnce();
    await _rebindMediaLibraries();
    notifyListeners();
    unawaited(refreshServerLibrary(force: true));
  }

  Future<void> register(String username, String email, String password) async {
    final r = await api.register(username, email, password);
    if (r.token.isEmpty) {
      throw ApiException('Register failed: no token returned');
    }
    _token = r.token;
    _user = r.user;
    await _clearServerCache();
    await _secure.write(key: _kToken, value: r.token);
    await _prefs.setString(_kUser, jsonEncode(r.user));
    await _migrateLegacyAccountLocalOnce();
    await _rebindMediaLibraries();
    notifyListeners();
    unawaited(refreshServerLibrary(force: true));
  }

  Future<void> logout() async {
    _token = null;
    _user = null;
    await _clearServerCache();
    await _secure.delete(key: _kToken);
    await _prefs.remove(_kUser);
    await _rebindMediaLibraries();
    notifyListeners();
  }

  // ---- Guest bookmarks (local only) ----

  List<String> get guestBookmarks =>
      _prefs.getStringList(_kGuestBookmarks) ?? <String>[];

  Future<void> toggleGuestBookmark(Manga m) async {
    final list = guestBookmarks;
    // Identity is the manga id (v1.8.2), not exact JSON equality:
    // the same title from listing vs detail differs in views/cover/
    // genres, and payload matching added a duplicate instead of
    // removing, making the title impossible to un-bookmark.
    bool sameTitle(String entry) {
      try {
        return (jsonDecode(entry) as Map)['id'] == m.id;
      } catch (_) {
        return false;
      }
    }

    if (list.any(sameTitle)) {
      list.removeWhere(sameTitle);
      // Dropping the bookmark drops its status too — a later re-add
      // starts fresh at the 'reading' default.
      final statuses = _libraryStatuses();
      if (statuses.remove(m.id) != null) {
        await _prefs.setString(_acctKey(_kLibraryStatuses), jsonEncode(statuses));
      }
    } else {
      list.add(jsonEncode(m.toJson()));
    }
    await _prefs.setStringList(_kGuestBookmarks, list);
    notifyListeners();
  }

  bool isGuestBookmarked(String mangaId) {
    return guestBookmarks.any((s) {
      try {
        return (jsonDecode(s) as Map)['id'] == mangaId;
      } catch (_) {
        return false;
      }
    });
  }

  List<Manga> guestBookmarkMangas() {
    // STRICT TWO-MODE: bookmarks are per-mode — only the current mode's
    // titles are returned. Snapshots carry is_18_plus (Manga.toJson),
    // so the flag is authoritative for locally stored entries.
    return guestBookmarks
        .map((s) {
          try {
            return Manga.fromJson(jsonDecode(s) as Map<String, dynamic>);
          } catch (_) {
            return null;
          }
        })
        .whereType<Manga>()
        .where((m) =>
            !isAnime &&
            !isMovies &&
            !isDrama &&
            !isMediaCloudId(m.id) &&
            m.isAdult == adult &&
            isNovelManga(m) == isNovel)
        .toList();
  }

  // ---- Reading statuses (v1.4.8) ----

  Map<String, String> _libraryStatuses() {
    try {
      final raw =
          jsonDecode(_prefs.getString(_acctKey(_kLibraryStatuses)) ?? '{}');
      if (raw is Map) {
        return raw.map((k, v) => MapEntry('$k', normalizeReadingStatus('$v')));
      }
    } catch (e) { debugPrint('ignored error: $e'); }
    return {};
  }

  /// Effective reading status for a title: the local override when
  /// the user has set one, else the server status when one was sent,
  /// else 'reading'. New bookmarks default to 'reading'.
  String libraryStatusFor(String mangaId, {String? serverStatus}) {
    final local = _libraryStatuses()[mangaId];
    if (local != null) return local;
    return normalizeReadingStatus(serverStatus);
  }

  /// Guest bookmarks with their effective reading status, mode-filtered
  /// like [guestBookmarkMangas].
  List<({Manga manga, String status})> guestBookmarkEntries() {
    return guestBookmarkMangas()
        .map((m) => (manga: m, status: libraryStatusFor(m.id)))
        .toList();
  }

  /// Set the reading status for a library title. Always persisted
  /// locally first (the source of truth); when logged in, the status
  /// is ALSO sent to the server via addToLibrary, which already
  /// accepts a status field — best-effort only, a server failure
  /// never loses the local choice.
  Future<void> setLibraryStatus(Manga m, String status) async {
    final value = normalizeReadingStatus(status);
    final map = _libraryStatuses();
    map[m.id] = value;
    await _prefs.setString(_acctKey(_kLibraryStatuses), jsonEncode(map));
    if (loggedIn && _cachedLibrary != null) {
      final existingIdx =
          _cachedLibrary!.indexWhere((e) => e.manga.id == m.id);
      if (existingIdx >= 0) {
        final prev = _cachedLibrary![existingIdx];
        _cachedLibrary = List.of(_cachedLibrary!)
          ..[existingIdx] =
              LibraryEntry(id: prev.id, status: value, manga: prev.manga);
      } else {
        _cachedLibrary = [
          LibraryEntry(id: m.id, status: value, manga: m),
          ..._cachedLibrary!,
        ];
      }
      await _persistServerCache();
    }
    notifyListeners();
    if (loggedIn) {
      try {
        await api.addToLibrary(m.id,
            status: value,
            title: m.title,
            slug: m.slug,
            coverUrl: m.coverUrl,
            type: m.type,
            mangaStatus: m.status,
            isAdult: m.isAdult,
            sourceUrl: m.sourceUrl);
      } catch (_) {
        // Local status already saved; the server sync is best-effort.
      }
    }
  }

  // ---- Reading position (per chapter, local) ----

  /// Save the reading position (v1.8.2: mode-tagged). Paged mode
  /// stores a page index, webtoon a scroll-pixel offset — one shared
  /// untagged slot meant a 120px webtoon offset restored as "page
  /// 120" in paged mode. [mode] is 'paged' | 'webtoon'; a null mode
  /// (legacy callers/tests) stores a plain number as before.
  Future<void> savePosition(String chapterId, double pageIndex,
      {String? mode}) async {
    final map = _positions();
    map.remove(chapterId); // re-insert: keeps most-recent last
    map[chapterId] = mode == null ? pageIndex : {'m': mode, 'v': pageIndex};
    // Bound growth (v1.8.2): the map was re-encoded whole on every
    // save and grew forever. 500 chapters of resume points is plenty.
    while (map.length > 500) {
      map.remove(map.keys.first);
    }
    await _prefs.setString(_acctKey('$_kContinue/positions'), jsonEncode(map));
  }

  /// The saved position for [mode], or null when the saved value was
  /// recorded in the other mode (its units would be wrong). Legacy
  /// untagged numbers are returned as before — the reader's existing
  /// plausibility guards handle them.
  double? getPosition(String chapterId, {String? mode}) {
    final v = _positions()[chapterId];
    if (v is num) return v.toDouble();
    if (v is Map) {
      if (mode != null && v['m'] != mode) return null;
      final value = v['v'];
      return value is num ? value.toDouble() : null;
    }
    return null;
  }

  Map<String, dynamic> _positions() {
    try {
      return jsonDecode(
              _prefs.getString(_acctKey('$_kContinue/positions')) ?? '{}')
          as Map<String, dynamic>;
    } catch (_) {
      return {};
    }
  }

  // ---- Per-chapter read marks (v1.7.7) ----
  //
  // Read recognition previously came only from the last-read chapter
  // (continue-reading) and, when signed in, server-history rows — so
  // earlier read chapters looked identical to unread ones, and there
  // was no mark read/unread at all. Marks persist locally per series
  // and layer over history: explicit unread wins over a history row
  // (marking unread never deletes server history — there is no
  // history-delete API — it only overrides the read flag on this
  // device), explicit read wins over "never opened". Marking read
  // also pushes the same history row the reader pushes when signed
  // in (best-effort), so the mark syncs like reader progress does.

  Map<String, ReadMarks> _readMarksMap() {
    try {
      final raw = _prefs.getString(_acctKey(_kReadMarks));
      if (raw == null || raw.isEmpty) return {};
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return {};
      final out = <String, ReadMarks>{};
      for (final e in decoded.entries) {
        if (e.value is Map) {
          out['${e.key}'] =
              ReadMarks.fromJson((e.value as Map).cast<String, dynamic>());
        }
      }
      return out;
    } catch (_) {
      return {};
    }
  }

  ReadMarks readMarksFor(String mangaId) =>
      _readMarksMap()[mangaId] ?? const ReadMarks();

  Future<void> _saveReadMarks(String mangaId, ReadMarks marks) async {
    final map = _readMarksMap();
    if (marks.isEmpty) {
      map.remove(mangaId);
    } else {
      map[mangaId] = marks;
    }
    try {
      await _prefs.setString(
        _acctKey(_kReadMarks),
        jsonEncode(map.map((k, v) => MapEntry(k, v.toJson()))),
      );
    } catch (_) {
      // init() never ran (test fake): marks live for this session only
      // via notifyListeners rebuilds reading the same prefs miss.
    }
    notifyListeners();
  }

  /// Chapter ids of [manga] that count as read among [chapters]:
  /// explicit marks + server-history rows for the series + the
  /// last-read chapter. This is what dims chapter rows.
  Set<String> readChapterIdsFor(Manga manga, List<Chapter> chapters) {
    final historyIds = <String>{
      for (final h in serverHistoryEntries())
        if ((h.mangaId == manga.id ||
                (h.slug.isNotEmpty && h.slug == manga.slug)) &&
            h.chapterId != null &&
            h.chapterId!.isNotEmpty)
          h.chapterId!,
    };
    return resolveReadChapterIds(
      chapters: chapters,
      marks: readMarksFor(manga.id),
      historyChapterIds: historyIds,
      lastReadChapterId: lastReadChapterIdFor(manga.id),
    );
  }

  bool isChapterRead(Manga manga, Chapter chapter) =>
      readChapterIdsFor(manga, [chapter]).contains(chapter.id);

  /// Mark one chapter read/unread. Read also records the same server
  /// history row the reader records on open (signed-in, best-effort)
  /// and mirrors it into the cached history so the mark is visible
  /// everywhere at once. Unread only sets the local override: server
  /// history, continue-reading and the saved page position are left
  /// untouched, so nothing is destructively deleted.
  Future<void> setChapterRead(Manga manga, Chapter chapter, bool read,
      {bool syncHistory = true}) async {
    await _saveReadMarks(manga.id, readMarksFor(manga.id).mark(chapter, read));
    if (read) {
      await _syncReadMarkToHistory(manga, chapter, push: syncHistory);
    }
  }

  /// Bulk mark (all chapters, or a range the caller sliced). One
  /// persistence write; history sync pushes each newly-read chapter
  /// the same way the reader would, best-effort and sequential so a
  /// 1,000-chapter mark-all cannot stampede the backend — in practice
  /// only chapters without a history row are pushed.
  Future<void> setChaptersRead(
      Manga manga, List<Chapter> chapters, bool read) async {
    if (chapters.isEmpty) return;
    await _saveReadMarks(
        manga.id, readMarksFor(manga.id).markAll(chapters, read));
    if (!read || !loggedIn) return;
    final known = <String>{
      for (final h in _cachedHistory ?? const <HistoryEntry>[])
        if (h.chapterId != null) h.chapterId!,
    };
    for (final c in chapters) {
      if (known.contains(c.id)) continue;
      await _syncReadMarkToHistory(manga, c);
    }
  }

  Future<void> _syncReadMarkToHistory(Manga manga, Chapter chapter,
      {bool push = true}) async {
    if (!loggedIn) return;
    // Mirror into the cached history first (visible immediately,
    // survives restart via the persisted cache), then push.
    final cache = _cachedHistory;
    if (cache != null &&
        !cache.any((h) => h.mangaId == manga.id && h.chapterId == chapter.id)) {
      _cachedHistory = [
        HistoryEntry(
          mangaId: manga.id,
          chapterId: chapter.id,
          updatedAt: DateTime.now().toIso8601String(),
          title: manga.title,
          slug: manga.slug,
          coverUrl: manga.coverUrl,
          sourceUrl: manga.sourceUrl,
          isAdult: manga.isAdult,
        ),
        ...cache,
      ];
      await _persistServerCache();
      notifyListeners();
    }
    if (!push) return;
    try {
      await api.pushHistory(manga.id, chapter.id,
          title: manga.title,
          slug: manga.slug,
          coverUrl: manga.coverUrl,
          isAdult: manga.isAdult,
          sourceUrl: manga.sourceUrl);
    } catch (_) {
      // Local mark already saved; sync is best-effort like the reader.
    }
  }

  /// Continue-reading list (local): mangaId -> {manga json, chapterId, at}
  Future<void> recordContinue(Manga m, String chapterId) async {
    Map<String, dynamic> map;
    try {
      map = jsonDecode(_prefs.getString(_acctKey(_kContinue)) ?? '{}')
          as Map<String, dynamic>;
    } catch (_) {
      map = {};
    }
    map[m.id] = {
      'manga': m.toJson(),
      'chapter_id': chapterId,
      'at': DateTime.now().toIso8601String(),
    };
    // Keep the 30 most recent.
    final entries = map.entries.toList()
      ..sort((a, b) =>
          '${(b.value as Map)['at']}'.compareTo('${(a.value as Map)['at']}'));
    final trimmed = Map.fromEntries(entries.take(30));
    await _prefs.setString(_acctKey(_kContinue), jsonEncode(trimmed));
    // Mirror into cached server history when signed in so Library/Profile
    // immediately show the newly opened chapter before the next refresh.
    if (loggedIn && _cachedHistory != null) {
      _cachedHistory = [
        HistoryEntry(
          mangaId: m.id,
          chapterId: chapterId,
          updatedAt: DateTime.now().toIso8601String(),
          title: m.title,
          slug: m.slug,
          coverUrl: m.coverUrl,
          sourceUrl: m.sourceUrl,
          isAdult: m.isAdult,
        ),
        ..._cachedHistory!
            .where((h) => !(h.mangaId == m.id && h.chapterId == chapterId)),
      ];
      unawaited(_persistServerCache());
    }
    notifyListeners();
  }

  /// Remove one title from the local continue-reading list
  /// (v1.8.6 History tab). Returns true always — local removal
  /// cannot fail; the Future<bool> shape matches removeHistory so
  /// the row's swipe handler is shared.
  Future<bool> removeContinue(String mangaId) async {
    Map<String, dynamic> map;
    try {
      map = jsonDecode(_prefs.getString(_acctKey(_kContinue)) ?? '{}')
          as Map<String, dynamic>;
    } catch (_) {
      map = {};
    }
    if (map.remove(mangaId) != null) {
      try {
        await _prefs.setString(_acctKey(_kContinue), jsonEncode(map));
      } catch (_) {
        // init() never ran (test fake): in-memory only.
      }
    }
    notifyListeners();
    return true;
  }

  List<({Manga manga, String chapterId})> continueReading() {
    Map<String, dynamic> map;
    try {
      map = jsonDecode(_prefs.getString(_acctKey(_kContinue)) ?? '{}')
          as Map<String, dynamic>;
    } catch (_) {
      return [];
    }
    final entries = map.entries.toList()
      ..sort((a, b) =>
          '${(b.value as Map)['at']}'.compareTo('${(a.value as Map)['at']}'));
    // STRICT TWO-MODE: continue-reading is per-mode — only the current
    // mode's titles are returned (snapshots carry is_18_plus).
    return entries
        .map((e) {
          final v = e.value as Map<String, dynamic>;
          try {
            return (
              manga: Manga.fromJson(v['manga'] as Map<String, dynamic>),
              chapterId: '${v['chapter_id'] ?? ''}',
            );
          } catch (_) {
            return null;
          }
        })
        .whereType<({Manga manga, String chapterId})>()
        .where((e) =>
            !isAnime &&
            !isMovies &&
            !isDrama &&
            !isMediaCloudId(e.manga.id) &&
            e.manga.isAdult == adult &&
            isNovelManga(e.manga) == isNovel)
        .toList();
  }

  /// The continue-reading record for one title, if any: the last-read
  /// chapter id plus the saved page/scroll position inside it (null
  /// when the chapter was only just opened). Powers the detail screen's
  /// "Resume Ch. N" button. Returns null when the title was never
  /// started.
  ({String chapterId, double? page})? continueEntryFor(String mangaId) {
    Map<String, dynamic> map;
    try {
      map = jsonDecode(_prefs.getString(_acctKey(_kContinue)) ?? '{}')
          as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
    final v = map[mangaId];
    if (v is! Map) return null;
    final chapterId = '${v['chapter_id'] ?? ''}';
    if (chapterId.isEmpty) return null;
    return (chapterId: chapterId, page: getPosition(chapterId));
  }

  // ---- Local detail snapshots (v1.5.0, item 5) ----
  //
  // ROOT CAUSE (2026-11-11): a title read a minute earlier failed to
  // open with "Bad state: Title not found: <title>". The tap came from
  // a server history row, which carries NO sourceUrl (HistoryEntry has
  // no source_url field; the server never receives one), so the catalog
  // had to resolve the title by exact title search — which cannot work
  // for this title: the source's own page calls it "Harem King" while
  // the stored history title is the long descriptive title, and the
  // source's search for the full long title returns HTTP 500. The app
  // DID have the live detail URL locally — the continue-reading
  // snapshot stores the full Manga JSON (including source_url) — but
  // nothing consulted it. These helpers close that gap: the detail
  // screen enriches a source-less Manga from the local snapshot before
  // fetching (so the lookup never needs the title search), and falls
  // back to the snapshot itself when the live fetch still fails.
  //
  // recordContinue() already persists the full Manga JSON (sourceUrl
  // included) and toggleGuestBookmark() stores the same snapshot, so
  // no persistence change was needed — only the lookup below.

  /// Whether [candidate] is the same title as [wanted]: same id, or
  /// the same non-empty slug with the same title (case-insensitive).
  /// The id is the primary key (`source--slug`); the slug+title form
  /// covers rows whose id was built without a source prefix.
  bool _snapshotMatches(Manga candidate, Manga wanted) {
    if (candidate.id.isNotEmpty && candidate.id == wanted.id) return true;
    if (candidate.slug.isEmpty || wanted.slug.isEmpty) return false;
    return candidate.slug == wanted.slug &&
        candidate.title.trim().toLowerCase() ==
            wanted.title.trim().toLowerCase();
  }

  /// The best locally stored Manga for [wanted], or null when no local
  /// copy exists. Prefers a copy that carries a sourceUrl (continue-
  /// reading first, then guest bookmarks, then the cached server
  /// library); falls back to any matching copy. Mode-aware: every
  /// source list here is already filtered to the current mode.
  Manga? snapshotMangaFor(Manga wanted) {
    final candidates = <Manga>[
      ...continueReading().map((e) => e.manga),
      ...guestBookmarkMangas(),
      ...serverLibraryEntries().map((e) => e.manga),
    ];
    Manga? anyMatch;
    for (final c in candidates) {
      if (!_snapshotMatches(c, wanted)) continue;
      anyMatch ??= c;
      if (c.sourceUrl.isNotEmpty) return c;
    }
    return anyMatch;
  }

  /// [wanted] with its missing source link filled in from the local
  /// snapshot (sourceUrl, source, slug) or, failing that, derived
  /// from the last-read chapter id (see below). Returns [wanted]
  /// unchanged when it already has a sourceUrl or nothing is known.
  /// This is what keeps a history/library tap off the catalog's
  /// title-search fallback: with a sourceUrl the detail fetch goes
  /// direct.
  Manga mangaWithLocalSource(Manga wanted) {
    if (wanted.sourceUrl.isNotEmpty) return wanted;
    final snap = snapshotMangaFor(wanted);
    if (snap != null && snap.sourceUrl.isNotEmpty) {
      return Manga(
        id: wanted.id,
        slug: wanted.slug.isNotEmpty ? wanted.slug : snap.slug,
        title: wanted.title,
        coverUrl: wanted.coverUrl.isNotEmpty ? wanted.coverUrl : snap.coverUrl,
        status: wanted.status,
        type: wanted.type,
        isAdult: wanted.isAdult,
        views: wanted.views,
        chapterCount: wanted.chapterCount,
        avgRating: wanted.avgRating,
        latestChapter: wanted.latestChapter,
        lastChapterAt: wanted.lastChapterAt,
        updatedAt: wanted.updatedAt,
        followsCount: wanted.followsCount,
        source: wanted.source.isNotEmpty ? wanted.source : snap.source,
        sourceUrl: snap.sourceUrl,
        genres: wanted.genres.isNotEmpty ? wanted.genres : snap.genres,
      );
    }
    // v1.7.4: no snapshot carries the detail URL. Derive it from the
    // last-read chapter id — chapter ids are chapter-page URLs, and
    // dropping the chapter segment leaves the detail URL (see
    // [CatalogService.detailUrlFromChapterId]). This is the only
    // durable record of where a history title came from: the server
    // never stores source_url, and continue-reading caps at 30 titles.
    final chapterId = lastReadChapterIdForTitle(wanted);
    if (chapterId.isNotEmpty) {
      final derived = CatalogService.detailUrlFromChapterId(chapterId);
      if (derived != null) {
        final sourceKey = detectSourceKey(derived);
        if (sourceKey.isNotEmpty) {
          return Manga(
            id: wanted.id,
            slug: wanted.slug,
            title: wanted.title,
            coverUrl: wanted.coverUrl,
            status: wanted.status,
            type: wanted.type,
            isAdult: wanted.isAdult,
            views: wanted.views,
            chapterCount: wanted.chapterCount,
            avgRating: wanted.avgRating,
            latestChapter: wanted.latestChapter,
            lastChapterAt: wanted.lastChapterAt,
            updatedAt: wanted.updatedAt,
            followsCount: wanted.followsCount,
            source: sourceKey,
            sourceUrl: derived,
            genres: wanted.genres,
          );
        }
      }
    }
    return wanted;
  }

  /// Last-read chapter id for [wanted], matching the way
  /// [localDetailSnapshot] matches rows: by manga id first
  /// (continue-reading, then server history), then by slug + title
  /// (covers rows whose id was built without a source prefix). ''
  /// when the title was never started.
  String lastReadChapterIdForTitle(Manga wanted) {
    final byId = lastReadChapterIdFor(wanted.id);
    if (byId != null && byId.isNotEmpty) return byId;
    for (final h in serverHistoryEntries()) {
      if (h.slug.isEmpty || wanted.slug.isEmpty) continue;
      if (h.slug != wanted.slug) continue;
      if (h.title.trim().toLowerCase() != wanted.title.trim().toLowerCase()) {
        continue;
      }
      if (h.chapterId != null && h.chapterId!.isNotEmpty) {
        return h.chapterId!;
      }
    }
    return '';
  }

  /// Last-read chapter id for [mangaId] from any local record:
  /// continue-reading first, then the cached server history row.
  /// Null when the title was never started (or its chapter is unknown).
  String? lastReadChapterIdFor(String mangaId) {
    final cont = continueEntryFor(mangaId);
    if (cont != null) return cont.chapterId;
    for (final h in serverHistoryEntries()) {
      if (h.mangaId == mangaId &&
          h.chapterId != null &&
          h.chapterId!.isNotEmpty) {
        return h.chapterId;
      }
    }
    return null;
  }

  /// The local snapshot the detail screen falls back to when the live
  /// fetch fails: the best stored Manga for [wanted] plus the last-read
  /// chapter id ('' when unknown). Sources, in priority order:
  /// continue-reading (full Manga + chapter), guest bookmarks (full
  /// Manga), cached server library (Manga), cached server history
  /// (title/cover/slug rebuilt into a Manga — no sourceUrl, but still
  /// a saved copy worth showing instead of a bare error). Returns null
  /// when the device holds nothing at all for this title.
  ({Manga manga, String chapterId})? localDetailSnapshot(Manga wanted) {
    final manga = snapshotMangaFor(wanted);
    final chapterId = lastReadChapterIdFor(wanted.id) ?? '';
    if (manga != null) return (manga: manga, chapterId: chapterId);
    for (final h in serverHistoryEntries()) {
      if (h.mangaId != wanted.id &&
          !(h.slug.isNotEmpty &&
              wanted.slug.isNotEmpty &&
              h.slug == wanted.slug &&
              h.title.trim().toLowerCase() ==
                  wanted.title.trim().toLowerCase())) {
        continue;
      }
      final rebuilt = Manga(
        id: h.mangaId,
        slug: h.slug,
        title: h.title,
        coverUrl: h.coverUrl,
        status: '',
        type: '',
        isAdult: historyEntryIsAdult(h) ?? wanted.isAdult,
        source: sourceKeyFromMangaId(h.mangaId),
      );
      return (
        manga: rebuilt,
        chapterId: h.chapterId ?? chapterId,
      );
    }
    return null;
  }

  // ---- Saved chapter lists (v1.7.1) ----
  //
  // The detail screen's saved copy used to carry title/cover only, so
  // a failed live load showed "0 chapters" even for a title the user
  // had just read. A successful live detail load now persists its
  // chapter list (id/number/title/date — everything a chapter row
  // needs); a later failed load shows that list instead, honestly
  // marked as the saved copy. Fresh always wins: every successful
  // load replaces the saved list. An empty live list never wipes a
  // good saved one (a source returning 0 chapters is a parse failure,
  // not proof the chapters are gone).

  /// The persisted saved-chapter-lists map (manga id -> entry), or {}
  /// when nothing is stored / the JSON is corrupt. Entries are either
  /// a bare chapter list (v1.7.1 shape) or {'title': ..., 'chapters':
  /// [...]} (v1.7.4 — the title powers the normalized-title fallback
  /// in [savedChapterListFor]).
  Map<String, dynamic> _savedChapterListsMap() {
    try {
      final raw = _prefs.getString(_kSavedChapterLists);
      if (raw == null || raw.isEmpty) return {};
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return {};
      return Map<String, dynamic>.from(decoded);
    } catch (_) {
      return {};
    }
  }

  /// Parse one saved entry (either shape) into chapters stamped with
  /// [mangaId], or null when the entry is corrupt/empty.
  List<Chapter>? _parseSavedChapters(String mangaId, dynamic stored) {
    final list =
        stored is List ? stored : (stored is Map ? stored['chapters'] : null);
    if (list is! List) return null;
    final chapters = list
        .map((e) {
          try {
            final j = e as Map<String, dynamic>;
            return Chapter(
              id: '${j['id'] ?? ''}',
              mangaId: mangaId,
              number: '${j['number'] ?? ''}',
              title: '${j['title'] ?? ''}',
              createdAt: j['created_at'] != null ? '${j['created_at']}' : null,
            );
          } catch (_) {
            return null;
          }
        })
        .whereType<Chapter>()
        .where((c) => c.id.isNotEmpty)
        .toList();
    return chapters.isEmpty ? null : chapters;
  }

  /// Persist [chapters] for [mangaId] after a successful live detail
  /// load. No-op for an empty id or an empty list. The map keeps the
  /// 50 most recently saved titles (re-saving a title moves it to the
  /// end); one title's list is kept WHOLE — even 2,000 chapters is
  /// ~300 KB of small records, and truncating it would silently drop
  /// chapters the user can read. Best-effort persistence: never throws.
  /// [title] (v1.7.4) is stored with the list so a later lookup can
  /// find it by normalized title when the manga key differs.
  Future<void> saveChapterList(String mangaId, List<Chapter> chapters,
      {String title = ''}) async {
    if (mangaId.isEmpty || chapters.isEmpty) return;
    final map = _savedChapterListsMap();
    // Re-adding moves the title to the end (most recently saved).
    map.remove(mangaId);
    final chapterJson = chapters
        .map((c) => {
              'id': c.id,
              'number': c.number,
              'title': c.title,
              if (c.createdAt != null && c.createdAt!.isNotEmpty)
                'created_at': c.createdAt,
            })
        .toList();
    map[mangaId] = title.isNotEmpty
        ? {'title': title, 'chapters': chapterJson}
        : chapterJson;
    while (map.length > 50) {
      map.remove(map.keys.first);
    }
    try {
      await _prefs.setString(_kSavedChapterLists, jsonEncode(map));
    } catch (_) {
      // init() never ran (test fake) or prefs unavailable: a later
      // live load re-saves the list. Never throw.
    }
  }

  /// The saved chapter list for [mangaId] from the last successful
  /// live detail load, oldest→newest like a live MangaDetail, or null
  /// when this title was never loaded live (or the saved entry is
  /// corrupt/empty). Corrupt entries are dropped, never crash.
  List<Chapter>? savedChapterList(String mangaId) {
    if (mangaId.isEmpty) return null;
    return _parseSavedChapters(mangaId, _savedChapterListsMap()[mangaId]);
  }

  /// The saved chapter list for [manga]: the exact manga key first,
  /// then a normalized-title fallback — the same series saved under
  /// another source's key (its detail was opened from a different
  /// source's copy). The title match is exact after normalization
  /// (never a fuzzy guess), and the slug must agree too when both
  /// sides carry one, so an adult namesake of a safe title can never
  /// match. Legacy entries saved without a title fall back to the
  /// normalized slug alone. Null when nothing is saved for this title
  /// under any key.
  List<Chapter>? savedChapterListFor(Manga manga) {
    final exact = savedChapterList(manga.id);
    if (exact != null) return exact;
    final wantTitle = CatalogService.normalizeTitle(manga.title);
    final wantSlug = _normalizedSlug(
        manga.slug.isNotEmpty ? manga.slug : _slugFromId(manga.id));
    if (wantTitle.isEmpty && wantSlug.isEmpty) return null;
    for (final entry in _savedChapterListsMap().entries) {
      final chapters = _parseSavedChapters(manga.id, entry.value);
      if (chapters == null) continue;
      final storedTitle =
          entry.value is Map ? '${(entry.value as Map)['title'] ?? ''}' : '';
      final keySlug = _normalizedSlug(_slugFromId(entry.key));
      if (storedTitle.isNotEmpty &&
          wantTitle.isNotEmpty &&
          CatalogService.normalizeTitle(storedTitle) == wantTitle) {
        if (wantSlug.isEmpty || keySlug.isEmpty || keySlug == wantSlug) {
          return chapters;
        }
        continue;
      }
      if (storedTitle.isEmpty &&
          wantSlug.isNotEmpty &&
          keySlug.isNotEmpty &&
          keySlug == wantSlug) {
        return chapters;
      }
    }
    return null;
  }

  /// Slug part of a manga id (`source--slug` -> `slug`, or the whole
  /// id when it carries no source prefix).
  String _slugFromId(String id) => id.contains('--') ? id.split('--').last : id;

  /// Slug for cross-source comparison: lowercase, no punctuation, and
  /// Katana's numeric suffix (`.27420`) stripped, so the same series
  /// from two sources compares equal.
  String _normalizedSlug(String slug) => slug
      .toLowerCase()
      .replaceAll(RegExp(r'\.\d+$'), '')
      .replaceAll(RegExp(r'[^a-z0-9]+'), '');

  // ---- Saved page lists (v1.7.1, streaming reader) ----
  //
  // The reader used to block on the FULL page list before showing
  // anything, and a timeout discarded all progress — a gallery
  // chapter on a ~1 KB/s pipe never finished inside the 10-min
  // deadline, so the user saw "stuck loading forever". The reader
  // now streams pages in as they resolve AND persists the resolved
  // list per chapter (dense, index = page - 1, '' = not yet
  // resolved). A timeout or Retry resumes from the persisted partial
  // list instead of restarting the crawl from zero: the crawl skips
  // already-known pages and only fetches the gaps + the pages past
  // the known frontier.
  //
  // MERGE, never replace: a save only ever ADDS resolved URLs — a
  // partial crawl that has only resolved 3 pages must never wipe a
  // saved 10-page list. For each index the new non-empty URL wins,
  // otherwise the stored one stands; a longer list extends the
  // stored one. An all-empty save is a no-op (nothing to resume
  // from). Same 50-chapter cap as the chapter lists; one chapter's
  // list is kept whole (a 400-page gallery is ~50 KB of URLs, and
  // truncating it would silently drop readable pages).

  /// Merge [urls] into the saved page list for [chapterId].
  /// Best-effort persistence: never throws.
  /// Persist a chapter page list. Merge mode (default, partial
  /// crawls) keeps stored URLs the new list has not resolved yet.
  /// Replace mode (v1.8.2, completed/refresh lists) stores exactly
  /// [urls] — merge-only kept stale, extra, and mixed-source pages
  /// alive forever with no invalidation path.
  Future<void> savePageList(String chapterId, List<String> urls,
      {bool replace = false}) async {
    if (chapterId.isEmpty || urls.isEmpty) return;
    if (urls.every((u) => u.isEmpty)) return;
    Map<String, dynamic> map;
    try {
      final raw = _prefs.getString(_kSavedPageLists);
      map = raw == null ? {} : jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      map = {};
    }
    final stored = map[chapterId];
    final storedList =
        stored is List ? stored.map((e) => '$e').toList() : <String>[];
    final merged = List<String>.filled(
      replace
          ? urls.length
          : (storedList.length > urls.length ? storedList.length : urls.length),
      '',
    );
    if (!replace) {
      for (var i = 0; i < storedList.length; i++) {
        merged[i] = storedList[i];
      }
    }
    for (var i = 0; i < urls.length; i++) {
      if (urls[i].isNotEmpty) merged[i] = urls[i];
    }
    // Re-adding moves the chapter to the end (most recently saved).
    map.remove(chapterId);
    map[chapterId] = merged;
    while (map.length > 50) {
      map.remove(map.keys.first);
    }
    try {
      await _prefs.setString(_kSavedPageLists, jsonEncode(map));
    } catch (_) {
      // init() never ran (test fake) or prefs unavailable: a later
      // crawl re-saves the list. Never throw.
    }
  }

  /// The saved page list for [chapterId] from the last crawl, dense
  /// (index = page - 1, '' = not yet resolved), or null when this
  /// chapter was never crawled (or the saved entry is corrupt/empty).
  /// Corrupt entries are dropped, never crash. Trailing holes are
  /// trimmed (they carry no information); interior holes are kept —
  /// the crawl fills them, and the reader renders them as loading
  /// slots in their true positions.
  List<String>? savedPageList(String chapterId) {
    if (chapterId.isEmpty) return null;
    try {
      final raw = _prefs.getString(_kSavedPageLists);
      if (raw == null || raw.isEmpty) return null;
      final map = jsonDecode(raw);
      if (map is! Map) return null;
      final stored = map[chapterId];
      if (stored is! List) return null;
      final urls = stored.map((e) => '$e').toList();
      while (urls.isNotEmpty && urls.last.isEmpty) {
        urls.removeLast();
      }
      return urls.isEmpty ? null : urls;
    } catch (_) {
      return null;
    }
  }

  // ---- Server library / history (logged in) ----
  //
  // SINGLE SOURCE OF TRUTH (v1.4.9, Issue 1): the You screen used to
  // count the LOCAL guest lists (guestBookmarkMangas /
  // continueReading) while the Library screen counted the SERVER
  // lists it fetched into its own per-screen state — so a signed-in
  // user saw "0 Library / 10 History" on You and "7 / 17" in the
  // Library. Both screens now read the counts below, which come from
  // the SAME cached server lists (guests: the same local lists the
  // Library screen already used). The cache is persisted, so the
  // counts are correct on open, before any network call (Issue 2).

  /// Last fetched server library, or null before the first fetch /
  /// restore. Never cleared on a failed refresh — stale real data
  /// beats a 0-count flash.
  List<LibraryEntry>? _cachedLibrary;
  List<LibraryEntry>? get cachedServerLibrary => _cachedLibrary;

  /// Last fetched server history, or null before the first fetch /
  /// restore.
  List<HistoryEntry>? _cachedHistory;
  List<HistoryEntry>? get cachedServerHistory => _cachedHistory;

  /// True once a server library/history fetch has completed, or a
  /// persisted cache was restored in [init]. False only while the
  /// app genuinely has no server data yet.
  bool _serverLibraryLoaded = false;
  bool get serverLibraryLoaded => _serverLibraryLoaded;

  bool _serverLibraryLoading = false;
  bool get serverLibraryLoading => _serverLibraryLoading;

  /// True when the most recent refresh's history fetch failed (the
  /// library fetch itself succeeded, or the cache was kept). The
  /// Library screen uses this for its history error state.
  bool _serverHistoryFailed = false;
  bool get serverHistoryFailed => _serverHistoryFailed;

  Future<bool>? _refreshFuture;

  /// Bumped on every login/register/logout (v1.8.2): an in-flight
  /// server-library refresh started under account A must never land
  /// in account B's session after a switch.
  int _authGeneration = 0;

  /// Last failed refresh time: automatic retries back off instead
  /// of hammering the backend from the You screen's build (v1.8.2).
  DateTime? _lastRefreshFailure;

  /// Mode-filtered server bookmarks (current mode only). Guests fall
  /// back to the local guest list — the same list the Library screen
  /// uses for guests.
  List<LibraryEntry> serverLibraryEntries() {
    if (!loggedIn) return const [];
    return (_cachedLibrary ?? const <LibraryEntry>[])
        .where((e) =>
            !isAnime &&
            !isMovies &&
            !isDrama &&
            !isMediaCloudId(e.manga.id) &&
            e.manga.isAdult == adult &&
            isNovelManga(e.manga) == isNovel)
        .toList();
  }

  /// Mode-filtered server history rows (current mode only). Raw
  /// rows can be per-chapter (legacy data + mark-read mirror);
  /// read-state resolution uses these, display/counts use
  /// [groupedServerHistoryEntries].
  List<HistoryEntry> serverHistoryEntries() {
    if (!loggedIn) return const [];
    return (_cachedHistory ?? const <HistoryEntry>[])
        .where((h) =>
            !isAnime &&
            !isMovies &&
            !isDrama &&
            !isMediaCloudId(h.mangaId) &&
            historyEntryVisibleInMode(h, adult) &&
            isNovelId(h.mangaId) == isNovel)
        .toList();
  }

  /// History as the user sees it (v1.8.9): ONE entry per series,
  /// latest chapter + most recent time, recency order.
  List<HistoryEntry> groupedServerHistoryEntries() =>
      dedupeHistoryBySeries(serverHistoryEntries());

  /// Bookmark count both screens show: server cache when logged in,
  /// local guest bookmarks when logged out. Mode-aware.
  int get libraryBookmarkCount =>
      loggedIn ? serverLibraryEntries().length : guestBookmarkMangas().length;

  /// History count both screens show: SERIES count (v1.8.9 — was
  /// per-chapter rows, inflating the tile), local continue-reading
  /// titles when logged out. Mode-aware.
  int get libraryHistoryCount => loggedIn
      ? groupedServerHistoryEntries().length
      : continueReading().length;

  /// Whether the counts above are real data, not a "no data yet"
  /// placeholder. Guests always have their local lists; signed-in
  /// users are ready once the cache is restored or a fetch completes.
  bool get libraryCountsReady => !loggedIn || _serverLibraryLoaded;

  /// Seed/replace the cached server data (used by tests, and by any
  /// caller that already fetched the lists). Persists + notifies, so
  /// both screens update together. Best-effort persistence: a store
  /// that never ran [init] (widget-test fakes) simply keeps the
  /// in-memory cache.
  Future<void> setCachedServerData({
    List<LibraryEntry>? library,
    List<HistoryEntry>? history,
  }) async {
    if (library != null) _cachedLibrary = List.of(library);
    if (history != null) _cachedHistory = List.of(history);
    _serverLibraryLoaded = true;
    _serverHistoryFailed = false;
    await _persistServerCache();
    notifyListeners();
  }

  Future<void> _persistServerCache() async {
    try {
      if (_cachedLibrary != null) {
        await _prefs.setString(_kCachedServerLibrary,
            jsonEncode(_cachedLibrary!.map((e) => e.toJson()).toList()));
      }
      if (_cachedHistory != null) {
        await _prefs.setString(_kCachedServerHistory,
            jsonEncode(_cachedHistory!.map((e) => e.toJson()).toList()));
      }
    } catch (_) {
      // init() never ran (test fake) or prefs unavailable: the
      // in-memory cache still serves this session.
    }
  }

  /// Fetch library + history from the server into the shared cache.
  /// Concurrent callers share one in-flight fetch. A failed library
  /// fetch keeps the old cache (never a 0 flash) and returns false;
  /// a failed history fetch keeps the old history, sets
  /// [serverHistoryFailed], and still returns true when the library
  /// fetch succeeded. Returns false without touching the network
  /// when logged out.
  Future<bool> refreshServerLibrary({bool force = false}) {
    final inFlight = _refreshFuture;
    if (inFlight != null) return inFlight;
    // Backoff (v1.8.2): a failed automatic refresh must not retry
    // on every rebuild. Manual pull-to-refresh passes force.
    final failedAt = _lastRefreshFailure;
    if (!force &&
        failedAt != null &&
        DateTime.now().difference(failedAt) < const Duration(seconds: 30)) {
      return Future.value(false);
    }
    final future = _refreshServerLibrary();
    _refreshFuture = future;
    // Clear the in-flight marker when done, whichever way it ends.
    unawaited(future.whenComplete(() => _refreshFuture = null));
    return future;
  }

  Future<bool> _refreshServerLibrary() async {
    if (!loggedIn) return false;
    final generation = _authGeneration;
    _serverLibraryLoading = true;
    _serverHistoryFailed = false;
    notifyListeners();
    try {
      final lib = await serverLibrary();
      // Account switched while fetching: drop the old account's
      // data instead of persisting it under the new session.
      if (generation != _authGeneration) return false;
      _cachedLibrary = lib;
      _serverLibraryLoaded = true;
      var hist = _cachedHistory ?? const <HistoryEntry>[];
      try {
        final history = await serverHistory();
        if (generation != _authGeneration) return false;
        _cachedHistory = history;
        hist = history;
      } catch (_) {
        if (generation != _authGeneration) return false;
        _serverHistoryFailed = true;
      }
      await _persistServerCache();
      // Fan out the same single snapshot to Anime & Movies & TV libraries so
      // zero extra GET requests are needed.
      if (generation == _authGeneration) {
        unawaited(AnimeLibrary.instance.applyCloudSnapshot(lib, hist));
        unawaited(MovieLibrary.instance.applyCloudSnapshot(lib, hist));
      }
      _lastRefreshFailure = null;
      return true;
    } catch (_) {
      if (generation == _authGeneration) {
        _lastRefreshFailure = DateTime.now();
      }
      return false;
    } finally {
      if (generation == _authGeneration) {
        _serverLibraryLoading = false;
        notifyListeners();
      }
    }
  }

  Future<List<LibraryEntry>> serverLibrary() => api.fetchLibrary();

  Future<List<HistoryEntry>> serverHistory() => api.fetchHistory();

  /// Remove one title from reading history (v1.8.6): optimistic
  /// cache removal + local continue entry, then the server DELETE.
  /// On failure the cached list is restored and false returned —
  /// the row slides back instead of fake-disappearing. Until the
  /// backend route is deployed this honestly fails the same way.
  Future<bool> removeHistory(String mangaId) async {
    final backup = _cachedHistory;
    if (backup != null) {
      _cachedHistory = backup.where((h) => h.mangaId != mangaId).toList();
      await _persistServerCache();
      notifyListeners();
    }
    try {
      await api.removeHistory(mangaId);
    } catch (_) {
      _cachedHistory = backup;
      await _persistServerCache();
      notifyListeners();
      return false;
    }
    await removeContinue(mangaId);
    return true;
  }

  Future<bool> inLibrary(String mangaId) async {
    if (!loggedIn) return isGuestBookmarked(mangaId);
    try {
      return (await api.libraryStatus(mangaId)).inLibrary;
    } catch (_) {
      return isGuestBookmarked(mangaId);
    }
  }

  /// Remove one Manga/Novel title from the server library, keeping the
  /// cached library and local reading status map in sync.
  Future<void> removeFromLibrary(String mangaId) async {
    await api.removeFromLibrary(mangaId);
    if (_cachedLibrary != null) {
      _cachedLibrary =
          _cachedLibrary!.where((e) => e.manga.id != mangaId).toList();
      await _persistServerCache();
    }
    final statuses = _libraryStatuses();
    if (statuses.remove(mangaId) != null) {
      await _prefs.setString(_acctKey(_kLibraryStatuses), jsonEncode(statuses));
    }
    notifyListeners();
  }

  /// Toggle bookmark: server-side when logged in, local otherwise.
  Future<bool> toggleBookmark(Manga m) async {
    if (loggedIn) {
      try {
        final st = await api.libraryStatus(m.id);
        if (st.inLibrary) {
          await removeFromLibrary(m.id);
          return false;
        } else {
          await api.addToLibrary(m.id,
              status: 'reading',
              title: m.title,
              slug: m.slug,
              coverUrl: m.coverUrl,
              type: m.type,
              mangaStatus: m.status,
              isAdult: m.isAdult,
              sourceUrl: m.sourceUrl);
          if (_cachedLibrary != null &&
              !_cachedLibrary!.any((e) => e.manga.id == m.id)) {
            _cachedLibrary = [
              LibraryEntry(id: m.id, status: 'reading', manga: m),
              ..._cachedLibrary!,
            ];
            await _persistServerCache();
          }
          notifyListeners();
          return true;
        }
      } catch (_) {
        // Never write guest storage while logged in (v1.8.2): the
        // guest copy is invisible in Library, resurrects after
        // logout, and a failed server REMOVE added a bookmark.
        rethrow;
      }
    }
    await toggleGuestBookmark(m);
    return isGuestBookmarked(m.id);
  }
}
