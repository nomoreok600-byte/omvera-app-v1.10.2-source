// In-App Movies & TV Player — Native Embed Mode with Strong Ad & Popup Blocking.
// Plays each movie/TV server directly inside its own native embed player (so
// built-in controls, audio tracks, subtitles, and quality selectors work 100%
// natively with zero stream hijacking or proxy stalls), while blocking ads,
// popups, redirects, trackers, betting promos, and invisible click-trap overlays.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

import '../fx.dart';
import '../player_controls.dart';
import '../theme.dart';
import 'movie_api.dart';
import 'movie_availability.dart';
import 'movie_library.dart';
import 'movie_models.dart';
import 'movie_sources.dart';

/// Standard mobile Chrome User-Agent without the Android WebView "; wv" marker
/// so embed players load smoothly inside the app.
const String kMoviePlayerUserAgent =
    'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36';

/// Lightweight ad/popup/redirect/overlay cleaner injected into Movie & TV
/// embed players. Leaves <video>, player controls, audio/subtitle selectors,
/// and fullscreen buttons untouched.
const String kMovieAdBlockJs = r'''
(function() {
  var BAD_RE = /(doubleclick|googlesyndication|googletagmanager|google-analytics|popads|popcash|popmyads|popunder|exoclick|juicyads|trafficjunky|trafficstars|adsterra|propellerads|monetag|highperformanceformat|highrevenuegate|effectivegate|outbrain|taboola|adserv|adsystem|adnxs|adskeeper|adform|clickadu|clickaine|galaksion|hilltopads|magsrv|tsyndicate|realsrv|onclkds|onclickmax|onclickalgo|alwingulla|adspyglass|admaven|bidvertiser|mgid|revcontent|evadav|richads|pushub|notix|propush|izooto|bet365|1xbet|4rabet|melbet|1win|mostbet|pinup|parimatch|megapari|linebet|betwinner|22bet|bc\.game|stake\.com|roobet|dafabet|betway|fairplay|shorte\.st|ouo\.io|linkvertise|adf\.ly|bc\.vc|pemsrv|plugrush|exosrv|deloplen|wpadmngr|jads\.co)/i;

  function isBadUrl(u) {
    if (!u || typeof u !== 'string') return false;
    return BAD_RE.test(u);
  }

  function isTransparentColor(c) {
    if (!c) return true;
    var s = String(c).toLowerCase().replace(/\s+/g, '');
    return s === 'transparent' || s === 'rgba(0,0,0,0)' || s === 'hsla(0,0%,0%,0)';
  }

  function isClickTrapOverlay(el) {
    if (!el || el.nodeType !== 1) return false;
    var tag = el.tagName;
    if (!tag || tag === 'HTML' || tag === 'BODY' || tag === 'VIDEO' || tag === 'IFRAME' ||
        tag === 'BUTTON' || tag === 'INPUT' || tag === 'SELECT' || tag === 'TEXTAREA') {
      return false;
    }
    try {
      if (el.querySelector && el.querySelector('video, iframe, button, input, select, [role="button"], [role="slider"]')) {
        return false;
      }
      var cs = window.getComputedStyle(el);
      if (!cs) return false;
      if (cs.display === 'none' || cs.visibility === 'hidden' || cs.pointerEvents === 'none') {
        return false;
      }
      var pos = cs.position;
      if (pos !== 'fixed' && pos !== 'absolute') return false;
      var z = parseInt(cs.zIndex, 10);
      if (isNaN(z) || z < 500) return false;
      var rect = el.getBoundingClientRect();
      var vw = window.innerWidth || document.documentElement.clientWidth || 360;
      var vh = window.innerHeight || document.documentElement.clientHeight || 200;
      if (rect.width < vw * 0.6 || rect.height < vh * 0.6) return false;
      var op = parseFloat(cs.opacity);
      var invisible = (!isNaN(op) && op <= 0.05) || isTransparentColor(cs.backgroundColor);
      if (!invisible) return false;
      var txt = (el.textContent || '').trim();
      if (txt.length > 24) return false;
      // Preserve explicit player control containers.
      var cls = (String(el.className || '') + ' ' + String(el.id || '')).toLowerCase();
      if (/(vjs-|jw-|plyr|shaka|clappr|art-|dplayer|videojs|player-ctrl|controls|subtitle|caption|menu|modal|dialog|settings|audio|quality)/.test(cls)) {
        return false;
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  function cleanAds() {
    try {
      if (!document.getElementById('__xcomix_adblock_css') && document.head) {
        var st = document.createElement('style');
        st.id = '__xcomix_adblock_css';
        st.textContent = [
          'a[href*="1xbet"],a[href*="4rabet"],a[href*="melbet"],a[href*="bet365"],a[href*="mostbet"],a[href*="parimatch"],a[href*="betwinner"],a[href*="1win"],a[href*="pinup"],a[href*="megapari"],a[href*="linebet"],a[href*="bc.game"],a[href*="stake.com"],a[href*="fairplay"],',
          'iframe[src*="doubleclick"],iframe[src*="googlesyndication"],iframe[src*="exoclick"],iframe[src*="popads"],iframe[src*="adsterra"],iframe[src*="propellerads"],iframe[src*="monetag"],iframe[src*="trafficjunky"],iframe[src*="juicyads"],iframe[src*="highperformanceformat"],iframe[src*="highrevenuegate"],iframe[src*="tsyndicate"],iframe[src*="magsrv"],iframe[src*="clickadu"],iframe[src*="hilltopads"],iframe[src*="realsrv"],',
          '[id*="popunder"],[class*="popunder"],[id*="ad-banner"],[class*="ad-banner"],[class*="ad-overlay"],[id*="ad-overlay"],[class*="ad-container"]:not(.player):not([class*="player"]),[id*="ad-container"],.adsbygoogle,.adunit,.adslot,.sponsor-banner,.bet-banner,.casino-banner',
          '{display:none!important;visibility:hidden!important;pointer-events:none!important;opacity:0!important;width:0!important;height:0!important;}'
        ].join('');
        document.head.appendChild(st);
      }

      var iframes = document.getElementsByTagName('iframe');
      for (var i = iframes.length - 1; i >= 0; i--) {
        var f = iframes[i];
        var src = f.getAttribute('src') || '';
        if (isBadUrl(src)) {
          f.remove();
        }
      }

      var links = document.getElementsByTagName('a');
      for (var j = links.length - 1; j >= 0; j--) {
        var a = links[j];
        var href = a.getAttribute('href') || '';
        if (isBadUrl(href)) {
          a.removeAttribute('href');
          a.style.setProperty('display', 'none', 'important');
          a.style.setProperty('pointer-events', 'none', 'important');
        }
      }

      var candidates = document.querySelectorAll('div, span, section, aside, a');
      for (var k = 0; k < candidates.length; k++) {
        var el = candidates[k];
        if (isClickTrapOverlay(el)) {
          el.style.setProperty('pointer-events', 'none', 'important');
          el.style.setProperty('display', 'none', 'important');
        }
      }
    } catch (e) { debugPrint('ignored error: $e'); }
  }

  window.__xcomixCleanAds = cleanAds;

  if (window.__xcomixAdBlockInstalled) {
    cleanAds();
    return;
  }
  window.__xcomixAdBlockInstalled = true;

  try {
    Object.defineProperty(window, 'open', {
      value: function() { return null; },
      writable: true,
      configurable: true
    });
  } catch (_) {
    try { window.open = function() { return null; }; } catch (__) {}
  }

  try { window.alert = function() {}; } catch (e) { debugPrint('ignored error: $e'); }
  try { window.confirm = function() { return false; }; } catch (e) { debugPrint('ignored error: $e'); }
  try { window.prompt = function() { return null; }; } catch (e) { debugPrint('ignored error: $e'); }

  try {
    if (window.Notification) {
      Notification.requestPermission = function() {
        return Promise.resolve('denied');
      };
    }
  } catch (e) { debugPrint('ignored error: $e'); }

  try {
    var origAnchorClick = HTMLAnchorElement.prototype.click;
    HTMLAnchorElement.prototype.click = function() {
      var href = this.getAttribute('href') || this.href || '';
      var tgt = (this.getAttribute('target') || '').toLowerCase();
      if (isBadUrl(href)) return;
      if (tgt === '_blank') {
        try {
          var u = new URL(href, window.location.href);
          if (u.origin !== window.location.origin) return;
        } catch (_) {
          return;
        }
      }
      return origAnchorClick.apply(this, arguments);
    };
  } catch (e) { debugPrint('ignored error: $e'); }

  try {
    document.addEventListener('click', function(e) {
      var t = e.target;
      if (!t || t.nodeType !== 1) return;
      if (isClickTrapOverlay(t)) {
        e.preventDefault();
        e.stopPropagation();
        e.stopImmediatePropagation();
        t.style.setProperty('pointer-events', 'none', 'important');
        t.style.setProperty('display', 'none', 'important');
        return false;
      }
      var anchor = t.closest ? t.closest('a') : null;
      if (anchor) {
        var href = anchor.getAttribute('href') || anchor.href || '';
        if (isBadUrl(href)) {
          e.preventDefault();
          e.stopPropagation();
          e.stopImmediatePropagation();
          anchor.style.setProperty('display', 'none', 'important');
          return false;
        }
        var tgt = (anchor.getAttribute('target') || '').toLowerCase();
        if (tgt === '_blank') {
          try {
            var u = new URL(href, window.location.href);
            if (u.origin !== window.location.origin) {
              e.preventDefault();
              e.stopPropagation();
              return false;
            }
          } catch (_) {
            e.preventDefault();
            return false;
          }
        }
      }
    }, true);
  } catch (e) { debugPrint('ignored error: $e'); }

  cleanAds();
  var ticks = 0;
  var timer = setInterval(function() {
    ticks++;
    cleanAds();
    if (ticks >= 25) clearInterval(timer);
  }, 1000);
})();
''';

class MoviePlayerScreen extends StatefulWidget {
  final MovieItem item;
  final int season;
  final int episode;
  final String? initialServerName;
  final String? initialLangCode;

  const MoviePlayerScreen({
    super.key,
    required this.item,
    this.season = 1,
    this.episode = 1,
    this.initialServerName,
    this.initialLangCode,
  });

  @override
  State<MoviePlayerScreen> createState() => _MoviePlayerScreenState();
}

class _MoviePlayerScreenState extends State<MoviePlayerScreen> {
  static const _trustedEmbedKeywords = <String>[
    'hdplay4u',
    'vidzee',
    'vidnest',
    'mapple',
    'vidlink',
    'vidfast',
    'vidsrc',
    'stellarconductornexus',
    'littlecometlab',
    'vidapi.cloud',
    'autoembed',
    'viduki',
    'nontongo',
    'usa.nontongo.win',
    'cinesrc',
    '2embed',
    'flixmet',
    'flixplayer',
    'flixplayer.top',
    'multiembed',
    'streamingnow',
    'megacloud',
    'rabbitstream',
    'cloudnestra',
    'filemoon',
    'streamwish',
    'vidplay',
    'mycloud',
    'vidprime',
    'primesrc',
    'vidcore',
    'vidrock',
    'vidapi.site',
    'anyembed',
    'cinemaos',
    'vidsrc.cc',
    'vidplus',
    'challenges.cloudflare.com',
    'gstatic.com',
  ];

  static final RegExp _badNavHostRe = RegExp(
    r'(doubleclick|googlesyndication|googletagmanager|google-analytics|facebook\.net|'
    r'popads|popcash|popmyads|popunder|exoclick|juicyads|trafficjunky|trafficstars|'
    r'adsterra|propellerads|monetag|highperformanceformat|highrevenuegate|effectivegate|'
    r'outbrain|taboola|adserv|adsystem|adnxs|adskeeper|adform|clickadu|clickaine|'
    r'galaksion|hilltopads|magsrv|tsyndicate|realsrv|onclkds|onclickmax|onclickalgo|'
    r'alwingulla|adspyglass|admaven|bidvertiser|mgid|revcontent|evadav|richads|'
    r'bet365|1xbet|4rabet|melbet|1win|mostbet|pinup|parimatch|megapari|linebet|'
    r'betwinner|22bet|bc\.game|stake\.com|roobet|dafabet|betway|fairplay|'
    r'shorte\.st|ouo\.io|linkvertise|adf\.ly|bc\.vc)',
    caseSensitive: false,
  );

  late MovieItem _item;
  late int _season;
  late int _episode;
  int _serverIndex = 0;
  int _autoFailCount = 0;
  String _audioMode = 'original';
  String? _selectedLangCode; // e.g. 'hi', 'en', 'ta', 'te'
  String? _selectedQuality; // e.g. '1080p', '720p', '480p'
  String? _selectedSubCode; // e.g. 'en', 'hi', 'off'
  bool _fullscreen = false;
  bool _loading = true;
  bool _error = false;
  String _errorMsg = '';
  bool _autoSkippedMissing = false;
  Timer? _loadingTimeout;
  final List<Timer> _adBlockTimers = [];
  int _loadGen = 0;

  List<FlixmetMirror> _flixmetMirrors = const [];
  int _flixmetMirrorIdx = 0;
  String _flixmetKey = '';
  bool _nontongoUsedFallback = false;
  String _statusNote = '';
  final Set<String> _audioHoppedSourceIds = {};

  WebViewController? _controller;
  SmartBrowserController? _browser;
  String _nativeInitialUrl = '';
  Map<String, String> _nativeInitialHeaders = const {};
  List<String> _nativeAllowedSubs = const [];
  int _nativeViewGen = 0;
  List<MovieStreamSource> _streams = const [];

  MovieAvailabilityChecker get _checker => MovieAvailabilityChecker.instance;

  @override
  void initState() {
    super.initState();
    _item = widget.item;
    _season = widget.season;
    _episode = widget.episode;
    _selectedLangCode = widget.initialLangCode;
    _checker.addListener(_onAvailabilityChanged);
    unawaited(WakelockPlus.enable().catchError((_) {}));
    unawaited(MovieLibrary.instance.ensureLoaded());
    unawaited(_initStreams());
  }

  @override
  void dispose() {
    _loadGen++;
    _checker.removeListener(_onAvailabilityChanged);
    _loadingTimeout?.cancel();
    _cancelAdBlockTimers();
    _browser?.dispose();
    _browser = null;
    unawaited(WakelockPlus.disable().catchError((_) {}));
    if (_fullscreen) {
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
      unawaited(SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.portraitUp,
      ]));
    }
    super.dispose();
  }

  void _cancelAdBlockTimers() {
    for (final t in _adBlockTimers) {
      t.cancel();
    }
    _adBlockTimers.clear();
  }

  void _scheduleAdBlock(int gen) {
    _cancelAdBlockTimers();
    _injectAdBlock(gen);
    for (final ms in const [500, 1500, 3200, 6000, 10000]) {
      _adBlockTimers.add(Timer(Duration(milliseconds: ms), () {
        if (!mounted || gen != _loadGen) return;
        _injectAdBlock(gen);
      }));
    }
  }

  void _injectAdBlock(int gen) {
    if (!mounted || gen != _loadGen) return;
    final browser = _browser;
    if (browser != null) {
      unawaited(browser.runJavaScript(kMovieAdBlockJs));
      return;
    }
    final ctrl = _controller;
    if (ctrl == null) return;
    unawaited(ctrl.runJavaScript(kMovieAdBlockJs).catchError((_) {}));
  }

  void _onAvailabilityChanged() {
    if (!mounted) return;
    setState(() {});
    _maybeAutoSkipMissing();
  }

  void _maybeAutoSkipMissing() {
    if (_autoSkippedMissing || _streams.isEmpty) return;
    final active = _streams[_serverIndex.clamp(0, _streams.length - 1)];
    final res = _checker.resultFor(_item.id, _season, _episode, active.sourceId);
    if (res == null || !res.isConfirmedMissing) return;

    final betterIdx = _bestPlayableServerIndex(preferLang: _selectedLangCode);
    if (betterIdx != null && betterIdx != _serverIndex) {
      _autoSkippedMissing = true;
      final oldName = _serverDisplayLabel(_serverIndex);
      final newName = _serverDisplayLabel(betterIdx);
      setState(() {
        _serverIndex = betterIdx;
        _autoFailCount = 0;
      });
      _mountCurrentServer();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('$oldName is unavailable — switched to $newName'),
            duration: const Duration(seconds: 3),
          ),
        );
      }
    }
  }

  String _serverDisplayLabel(int index) => 'Option ${index + 1}';

  String _serverDisplayLabelForId(String sourceId) {
    final idx = _streams.indexWhere((s) => s.sourceId == sourceId);
    if (idx >= 0) return _serverDisplayLabel(idx);
    return 'Option';
  }

  Future<void> _initStreams() async {
    await MovieExtensionManager.instance.ensureLoaded();
    if (!mounted) return;
    _audioMode = MovieExtensionManager.instance.audioMode;
    final savedLang = MovieExtensionManager.instance.preferredAudioLang;
    if (_selectedLangCode == null && savedLang.isNotEmpty) {
      _selectedLangCode = savedLang;
    }

    final needsDetail =
        _item.tmdbId.isEmpty || (_item.isSeries && _item.episodes.isEmpty);
    if (_selectedLangCode == null && _audioMode == 'hindi') {
      _selectedLangCode = 'hi';
    }

    // Start immediately on IMDb-capable servers so playback doesn't stall
    // waiting for Cinemeta metadata when an IMDb ID is already available.
    if (!needsDetail || _item.imdbId.isNotEmpty) {
      _rebuildStreams(keepServerName: widget.initialServerName);
      _autoSkippedMissing = false;
      _mountCurrentServer();
      unawaited(_probeCurrentTitle(force: false));
      if (needsDetail) {
        unawaited(_refreshDetailInBackground());
      }
      return;
    }

    try {
      final full = await MovieApi.instance.detail(_item);
      if (!mounted) return;
      _item = full;
    } catch (e) { debugPrint('ignored error: $e'); }

    _rebuildStreams(keepServerName: widget.initialServerName);
    _autoSkippedMissing = false;
    _mountCurrentServer();
    unawaited(_probeCurrentTitle(force: false));
  }

  Future<void> _refreshDetailInBackground() async {
    try {
      final full = await MovieApi.instance.detail(_item);
      if (!mounted) return;
      final hadTmdb = _item.tmdbId.isNotEmpty;
      final activeSourceId = _streams.isNotEmpty
          ? _streams[_serverIndex.clamp(0, _streams.length - 1)].sourceId
          : null;
      setState(() {
        _item = full;
        _rebuildStreams(
          keepSourceId: activeSourceId,
          keepServerName: widget.initialServerName,
        );
      });
      if (!hadTmdb && _item.tmdbId.isNotEmpty) {
        unawaited(_probeCurrentTitle(force: false));
      }
    } catch (e) { debugPrint('ignored error: $e'); }
  }

  String _effectivePreferredLangCode() {
    final explicit = normalizeLanguageCode(_selectedLangCode ?? '');
    if (explicit.isNotEmpty) return explicit;
    final saved =
        normalizeLanguageCode(MovieExtensionManager.instance.preferredAudioLang);
    if (saved.isNotEmpty) return saved;
    if (_audioMode == 'hindi') return 'hi';
    final fromItem = normalizeLanguageCode(_item.language);
    if (fromItem.isNotEmpty) return fromItem;
    return 'en';
  }

  void _rebuildStreams({String? keepServerName, String? keepSourceId}) {
    _streams = MovieExtensionManager.instance.streamsFor(
      _item,
      season: _season,
      episode: _episode,
      audioMode: _audioMode,
      langCode: _selectedLangCode,
      quality: _selectedQuality,
      subCode: _selectedSubCode,
    );
    var nextIdx = 0;
    if (keepSourceId != null && keepSourceId.isNotEmpty) {
      final found = _streams.indexWhere((s) => s.sourceId == keepSourceId);
      if (found >= 0) nextIdx = found;
    } else if (keepServerName != null && keepServerName.trim().isNotEmpty) {
      final target = keepServerName.trim().toLowerCase();
      final found =
          _streams.indexWhere((s) => s.serverName.toLowerCase() == target);
      if (found >= 0) nextIdx = found;
    }
    _serverIndex = nextIdx.clamp(0, (_streams.length - 1).clamp(0, 999));
  }

  Future<void> _probeCurrentTitle({required bool force}) async {
    if (_streams.isEmpty) return;
    await _checker.probeAll(
      _item,
      _streams,
      season: _season,
      episode: _episode,
      force: force,
    );
    if (!mounted) return;
    _maybeAutoSkipMissing();
  }

  int _serverRank(MovieStreamSource s, {String? preferLang}) {
    final r = _checker.resultFor(_item.id, _season, _episode, s.sourceId);
    if (r == null) return 3;
    if (r.isConfirmedMissing) return 6;
    if (preferLang != null &&
        preferLang.isNotEmpty &&
        r.status == MovieServerStatus.verified &&
        r.hasLanguage(preferLang)) {
      return 0;
    }
    if (r.status == MovieServerStatus.verified) return 1;
    if (r.status == MovieServerStatus.available) return 2;
    if (r.status == MovieServerStatus.blocked) return 4;
    return 5;
  }

  int? _bestPlayableServerIndex({String? preferLang}) {
    if (_streams.isEmpty) return null;
    final indices = List<int>.generate(_streams.length, (i) => i);
    indices.sort((a, b) {
      final sa = _streams[a];
      final sb = _streams[b];
      final ra = _serverRank(sa, preferLang: preferLang);
      final rb = _serverRank(sb, preferLang: preferLang);
      if (ra != rb) return ra.compareTo(rb);
      final pa = _checker.resultFor(_item.id, _season, _episode, sa.sourceId);
      final pb = _checker.resultFor(_item.id, _season, _episode, sb.sourceId);
      return (pa?.latencyMs ?? 999999).compareTo(pb?.latencyMs ?? 999999);
    });
    final best = indices.first;
    final res =
        _checker.resultFor(_item.id, _season, _episode, _streams[best].sourceId);
    if (res != null && res.isConfirmedMissing) return null;
    return best;
  }

  void _selectVerifiedLanguage(MovieLanguageTrack track) {
    final active = _streams.isNotEmpty
        ? _streams[_serverIndex.clamp(0, _streams.length - 1)]
        : null;
    final activeCheck = active != null
        ? _checker.resultFor(_item.id, _season, _episode, active.sourceId)
        : null;

    if (active != null &&
        active.sourceId == 'hdplay4u' &&
        activeCheck != null &&
        activeCheck.status == MovieServerStatus.verified &&
        activeCheck.hasLanguage(track.code)) {
      setState(() {
        _selectedLangCode = track.code;
        _audioMode = track.code == 'hi' ? 'hindi' : 'original';
        _rebuildStreams(keepSourceId: active.sourceId);
      });
      _mountCurrentServer();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Switched audio to ${track.name}'),
          duration: const Duration(seconds: 2),
        ),
      );
      return;
    }

    int? matchIdx;
    for (var i = 0; i < _streams.length; i++) {
      final r = _checker.resultFor(
          _item.id, _season, _episode, _streams[i].sourceId);
      if (r != null &&
          r.status == MovieServerStatus.verified &&
          r.hasLanguage(track.code)) {
        matchIdx = i;
        break;
      }
    }
    if (matchIdx != null) {
      final targetId = _streams[matchIdx].sourceId;
      setState(() {
        _selectedLangCode = track.code;
        _audioMode = track.code == 'hi' ? 'hindi' : 'original';
        _rebuildStreams(keepSourceId: targetId);
        _autoFailCount = 0;
      });
      final targetName = _serverDisplayLabelForId(targetId);
      _mountCurrentServer();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Switched to $targetName (${track.name} audio)'),
          duration: const Duration(seconds: 2),
        ),
      );
      return;
    }

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Switch audio inside the player menu, or try another server for ${track.name}.',
        ),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  void _applyPreferredAudioLang(String rawCode) {
    final code = normalizeLanguageCode(rawCode);
    final label =
        code.isNotEmpty ? languageDisplayName(code) : 'Original Audio';
    unawaited(MovieExtensionManager.instance.setPreferredAudioLang(code));
    final prevStream = _streams.isNotEmpty
        ? _streams[_serverIndex.clamp(0, _streams.length - 1)]
        : null;
    setState(() {
      _selectedLangCode = code.isNotEmpty ? code : null;
      _audioMode = code == 'hi' ? 'hindi' : 'original';
      _rebuildStreams(keepSourceId: prevStream?.sourceId);
    });

    // If a verified server hosts this exact language, switch directly to it.
    if (code.isNotEmpty) {
      final verified =
          _checker.verifiedLanguagesFor(_item.id, _season, _episode);
      final match = verified.where((l) => l.code.toLowerCase() == code).toList();
      if (match.isNotEmpty) {
        _selectVerifiedLanguage(match.first);
        return;
      }
    }

    // If the active server accepts a URL lang parameter (e.g. hdplay4u), reload it
    // directly with the new language.
    if (prevStream != null && prevStream.sourceId == 'hdplay4u') {
      _mountCurrentServer();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Reloaded with $label audio'),
          duration: const Duration(seconds: 2),
        ),
      );
      return;
    }

    // Otherwise hop to the next untried multi-audio server when user picks a
    // specific language.
    if (code.isNotEmpty && _streams.length > 1) {
      const multiIds = {'hdplay4u', 'vidzee', 'vidfast', 'primesrc', 'viduki_1'};
      final activeId =
          _streams[_serverIndex.clamp(0, _streams.length - 1)].sourceId;
      _audioHoppedSourceIds.add(activeId);
      for (var i = 0; i < _streams.length; i++) {
        final cand = _streams[i];
        if (!multiIds.contains(cand.sourceId)) continue;
        if (_audioHoppedSourceIds.contains(cand.sourceId)) continue;
        final chk = _checker.resultFor(_item.id, _season, _episode, cand.sourceId);
        if (chk != null && chk.isConfirmedMissing) continue;
        _audioHoppedSourceIds.add(cand.sourceId);
        setState(() {
          _serverIndex = i;
          _autoFailCount = 0;
        });
        _mountCurrentServer();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Switched to ${_serverDisplayLabel(i)} for $label'),
            duration: const Duration(seconds: 2),
          ),
        );
        return;
      }
    }

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Audio preference set to $label. You can also switch audio inside the player.',
          ),
          duration: const Duration(seconds: 2),
        ),
      );
    }
  }

  void _openAudioLanguageSheet() {
    final activeCode = _selectedLangCode?.toLowerCase() ?? '';
    final effectiveCode = _effectivePreferredLangCode();
    final origLabel = _item.language.isNotEmpty
        ? 'Original (${languageDisplayName(_item.language)})'
        : 'Original Audio (Auto)';
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: XcomixTheme.background2,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.78,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 14, 18, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Center(
                      child: Container(
                        width: 40,
                        height: 4,
                        margin: const EdgeInsets.only(bottom: 12),
                        decoration: BoxDecoration(
                          color: Colors.white.withOpacity(0.2),
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                    const Row(
                      children: [
                        Icon(Icons.translate_rounded,
                            color: XcomixTheme.violet, size: 20),
                        SizedBox(width: 8),
                        Text('Audio Language', style: XcomixTheme.titleMedium),
                      ],
                    ),
                    const SizedBox(height: 2),
                    const Text(
                      'Prioritizes servers with this language. Multi-audio tracks can also be switched inside the player menu.',
                      style: TextStyle(
                        color: XcomixTheme.dimText,
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 18),
                  children: [
                    ListTile(
                      dense: true,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                        side: BorderSide(
                          color: activeCode.isEmpty
                              ? XcomixTheme.violet.withOpacity(0.65)
                              : XcomixTheme.glassBorder,
                        ),
                      ),
                      tileColor: activeCode.isEmpty
                          ? XcomixTheme.violet.withOpacity(0.14)
                          : Colors.white.withOpacity(0.03),
                      leading: Icon(
                        activeCode.isEmpty
                            ? Icons.check_circle_rounded
                            : Icons.auto_awesome_rounded,
                        color: activeCode.isEmpty
                            ? XcomixTheme.violet
                            : XcomixTheme.dimText,
                        size: 20,
                      ),
                      title: Text(
                        origLabel,
                        style: TextStyle(
                          color: activeCode.isEmpty
                              ? XcomixTheme.violet
                              : XcomixTheme.text,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      subtitle: Text(
                        'Currently targeting ${languageDisplayName(effectiveCode)}',
                        style: const TextStyle(
                          color: XcomixTheme.dimText,
                          fontSize: 11,
                        ),
                      ),
                      onTap: () {
                        Navigator.pop(ctx);
                        _applyPreferredAudioLang('');
                      },
                    ),
                    const SizedBox(height: 8),
                    for (final lang in kKnownAudioLanguages)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: ListTile(
                          dense: true,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                            side: BorderSide(
                              color: activeCode == lang.code
                                  ? XcomixTheme.violet.withOpacity(0.65)
                                  : XcomixTheme.glassBorder,
                            ),
                          ),
                          tileColor: activeCode == lang.code
                              ? XcomixTheme.violet.withOpacity(0.14)
                              : Colors.white.withOpacity(0.03),
                          leading: Icon(
                            activeCode == lang.code
                                ? Icons.check_circle_rounded
                                : Icons.language_rounded,
                            color: activeCode == lang.code
                                ? XcomixTheme.violet
                                : XcomixTheme.dimText,
                            size: 19,
                          ),
                          title: Text(
                            lang.name,
                            style: TextStyle(
                              color: activeCode == lang.code
                                  ? XcomixTheme.violet
                                  : XcomixTheme.text,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          trailing: Text(
                            lang.code.toUpperCase(),
                            style: const TextStyle(
                              color: XcomixTheme.dimText,
                              fontSize: 10.5,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          onTap: () {
                            Navigator.pop(ctx);
                            _applyPreferredAudioLang(lang.code);
                          },
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _selectQuality(String? quality) {
    final active = _streams.isNotEmpty
        ? _streams[_serverIndex.clamp(0, _streams.length - 1)]
        : null;
    if (active == null) return;
    setState(() {
      _selectedQuality = quality;
      _rebuildStreams(keepSourceId: active.sourceId);
    });
    _mountCurrentServer();
  }

  void _selectSub(String? subCode) {
    final active = _streams.isNotEmpty
        ? _streams[_serverIndex.clamp(0, _streams.length - 1)]
        : null;
    if (active == null) return;
    setState(() {
      _selectedSubCode = subCode;
      _rebuildStreams(keepSourceId: active.sourceId);
    });
    _mountCurrentServer();
  }

  void _switchAudioModePreference(String mode) {
    _applyPreferredAudioLang(mode == 'hindi' ? 'hi' : '');
  }

  bool _isTrustedEmbedHost(String host) {
    final h = host.toLowerCase();
    return _trustedEmbedKeywords.any(h.contains);
  }

  void _mountCurrentServer() {
    _loadGen++;
    final gen = _loadGen;
    _loadingTimeout?.cancel();
    _cancelAdBlockTimers();

    if (_streams.isEmpty) {
      setState(() {
        _loading = false;
        _error = true;
        _errorMsg = 'No servers are available right now.';
      });
      return;
    }

    final idx = _serverIndex.clamp(0, _streams.length - 1);
    final stream = _streams[idx];

    // CineSrc requires a numeric TMDB ID; never send a raw IMDb tt... ID.
    if (stream.sourceId == 'cinesrc' && _item.tmdbId.trim().isEmpty) {
      final nextIdx = _findNextPlayableServer(from: _serverIndex);
      if (nextIdx != null && _autoFailCount < _streams.length) {
        _autoFailCount++;
        setState(() => _serverIndex = nextIdx);
        _mountCurrentServer();
        return;
      }
      setState(() {
        _loading = false;
        _error = true;
        _errorMsg = 'This title is unavailable on this server. Try another server.';
      });
      return;
    }

    unawaited(MovieLibrary.instance.recordWatch(
      _item,
      season: _season,
      episode: _episode,
      serverName: stream.serverName,
    ));

    if (stream.sourceId == 'flixmet') {
      final fk = '${_item.id}|s$_season|e$_episode';
      if (_flixmetKey == fk && _flixmetMirrors.isNotEmpty) {
        final safeIdx = _flixmetMirrorIdx.clamp(0, _flixmetMirrors.length - 1);
        final mirror = _flixmetMirrors[safeIdx];
        _mountWebViewUrl(
          gen: gen,
          stream: stream,
          targetUrl: mirror.embedUrl,
          referer: mirror.referer,
        );
      } else {
        setState(() {
          _loading = true;
          _error = false;
          _errorMsg = '';
          _statusNote = 'Searching server…';
        });
        unawaited(_resolveAndMountFlixmet(gen, stream, fk));
      }
      return;
    }

    _nontongoUsedFallback = false;
    _mountWebViewUrl(
      gen: gen,
      stream: stream,
      targetUrl: stream.embedUrl,
      referer: stream.sourceId == 'cinesrc' ? '' : stream.referer,
    );
  }

  Future<void> _resolveAndMountFlixmet(
    int gen,
    MovieStreamSource stream,
    String flixmetKey,
  ) async {
    final res = await FlixmetResolver.resolve(
      _item,
      season: _season,
      episode: _episode,
    );
    if (!mounted || gen != _loadGen) return;
    if (!res.found || res.mirrors.isEmpty) {
      setState(() {
        _flixmetKey = flixmetKey;
        _flixmetMirrors = const [];
        _flixmetMirrorIdx = 0;
        _loading = false;
        _error = true;
        _statusNote = '';
        _errorMsg = res.note.isNotEmpty
            ? res.note
            : 'Title not found on this server.';
      });
      return;
    }
    setState(() {
      _flixmetKey = flixmetKey;
      _flixmetMirrors = res.mirrors;
      _flixmetMirrorIdx = 0;
      _statusNote = '';
    });
    final mirror = res.mirrors.first;
    _mountWebViewUrl(
      gen: gen,
      stream: stream,
      targetUrl: mirror.embedUrl,
      referer: mirror.referer,
    );
  }

  void _handleMainFrameError(
    int gen,
    MovieStreamSource stream,
    String description,
  ) {
    if (!mounted || gen != _loadGen) return;
    _loadingTimeout?.cancel();

    if (stream.sourceId == 'flixmet' &&
        _flixmetMirrorIdx + 1 < _flixmetMirrors.length) {
      _flixmetMirrorIdx++;
      final nextMirror = _flixmetMirrors[_flixmetMirrorIdx];
      _mountWebViewUrl(
        gen: gen,
        stream: stream,
        targetUrl: nextMirror.embedUrl,
        referer: nextMirror.referer,
      );
      return;
    }

    if (stream.sourceId == 'nontongo' && !_nontongoUsedFallback) {
      _nontongoUsedFallback = true;
      final fallback = nontongoFallbackUrl(
        _item,
        season: _season,
        episode: _episode,
      );
      _mountWebViewUrl(
        gen: gen,
        stream: stream,
        targetUrl: fallback,
        referer: stream.referer,
      );
      return;
    }

    _autoFailCount++;
    final nextIdx = _findNextPlayableServer(from: _serverIndex);
    if (nextIdx != null && _autoFailCount < _streams.length) {
      setState(() => _serverIndex = nextIdx);
      _mountCurrentServer();
      return;
    }
    setState(() {
      _loading = false;
      _error = true;
      _statusNote = '';
      _errorMsg = description.isNotEmpty
          ? description
          : 'This option failed to respond.';
    });
  }

  void _mountWebViewUrl({
    required int gen,
    required MovieStreamSource stream,
    required String targetUrl,
    required String referer,
  }) {
    final embedHost = Uri.tryParse(targetUrl)?.host.toLowerCase() ?? '';
    final reqHeaders = <String, String>{
      if (referer.isNotEmpty) 'Referer': referer,
    };
    final allowedSubs = <String>[
      if (_item.imdbId.isNotEmpty) _item.imdbId,
      if (_item.tmdbId.isNotEmpty) _item.tmdbId,
    ];

    _loadingTimeout?.cancel();
    _loadingTimeout = Timer(const Duration(seconds: 7), () {
      if (!mounted || gen != _loadGen) return;
      if (_loading) setState(() => _loading = false);
    });

    // On Android, mount directly inside SmartBrowserView with sniffing OFF
    // and strong ad/popup/redirect/overlay blocking ON. Every movie plays
    // cleanly inside the server's own native embed player.
    if (SmartBrowserView.isSupported) {
      final reusing = _browser != null;
      final browser = _browser ?? SmartBrowserController();
      browser.onMedia = null;
      browser.onSubtitle = null;
      browser.onJsMessage = null;
      browser.onProgress = (progress) {
        if (!mounted || gen != _loadGen) return;
        if (progress >= 35) _injectAdBlock(gen);
        if (progress >= 70 && _loading) {
          setState(() => _loading = false);
        }
      };
      browser.onPageStarted = (_) {
        if (!mounted || gen != _loadGen) return;
        setState(() {
          _loading = true;
          _error = false;
          _errorMsg = '';
        });
        _scheduleAdBlock(gen);
      };
      browser.onPageFinished = (_) {
        if (!mounted || gen != _loadGen) return;
        _loadingTimeout?.cancel();
        setState(() {
          _loading = false;
          _statusNote = '';
        });
        _scheduleAdBlock(gen);
      };
      browser.onError = (desc, _, isMainFrame) {
        if (!isMainFrame || !mounted || gen != _loadGen) return;
        if (desc.toLowerCase().contains('err_aborted')) return;
        _handleMainFrameError(gen, stream, desc);
      };

      _browser = browser;
      _controller = null;
      if (reusing) {
        unawaited(browser.setSniffingEnabled(false));
        unawaited(browser.setAdBlockEnabled(true));
        unawaited(browser.loadUrl(
          targetUrl,
          headers: reqHeaders,
          allowedHosts: _trustedEmbedKeywords,
          allowedUrlSubstrings: allowedSubs,
        ));
      } else {
        _nativeViewGen++;
        _nativeInitialUrl = targetUrl;
        _nativeInitialHeaders = reqHeaders;
        _nativeAllowedSubs = allowedSubs;
      }

      setState(() {
        _loading = true;
        _error = false;
        _errorMsg = '';
        _statusNote = '';
      });
      return;
    }

    final controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(Colors.black)
      ..setUserAgent(kMoviePlayerUserAgent)
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: (_) {
            if (!mounted || gen != _loadGen) return;
            setState(() {
              _loading = true;
              _error = false;
              _errorMsg = '';
            });
            _scheduleAdBlock(gen);
          },
          onPageFinished: (_) {
            if (!mounted || gen != _loadGen) return;
            _loadingTimeout?.cancel();
            setState(() {
              _loading = false;
              _statusNote = '';
            });
            _scheduleAdBlock(gen);
          },
          onWebResourceError: (err) {
            if (!mounted || gen != _loadGen) return;
            if (err.isForMainFrame != true) return;
            if (err.errorType == WebResourceErrorType.io ||
                err.description.toLowerCase().contains('err_aborted')) {
              return;
            }
            _handleMainFrameError(gen, stream, err.description);
          },
          onNavigationRequest: (req) {
            final url = req.url;
            if (url == 'about:blank') {
              return NavigationDecision.navigate;
            }
            if (!url.startsWith('http://') && !url.startsWith('https://')) {
              return NavigationDecision.prevent;
            }
            final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
            if (_badNavHostRe.hasMatch(host)) {
              return NavigationDecision.prevent;
            }
            if (req.isMainFrame) {
              final sameOrigin = embedHost.isEmpty ||
                  host == embedHost ||
                  host.endsWith('.$embedHost') ||
                  embedHost.endsWith('.$host');
              final allowed = sameOrigin ||
                  _isTrustedEmbedHost(host) ||
                  url.contains(_item.imdbId) ||
                  (_item.tmdbId.isNotEmpty && url.contains(_item.tmdbId));
              if (!allowed) {
                return NavigationDecision.prevent;
              }
            }
            return NavigationDecision.navigate;
          },
        ),
      );

    final platform = controller.platform;
    if (platform is AndroidWebViewController) {
      unawaited(platform
          .setMediaPlaybackRequiresUserGesture(false)
          .catchError((_) {}));
    }

    unawaited(controller.loadRequest(
      Uri.parse(targetUrl),
      headers: reqHeaders,
    ));

    setState(() {
      _controller = controller;
      _loading = true;
      _error = false;
      _errorMsg = '';
      _statusNote = '';
    });
  }

  int? _findNextPlayableServer({required int from, int step = 1}) {
    if (_streams.length <= 1) return null;
    for (var offset = 1; offset < _streams.length; offset++) {
      final candidate =
          (from + offset * step + _streams.length) % _streams.length;
      final r = _checker.resultFor(
          _item.id, _season, _episode, _streams[candidate].sourceId);
      if (r == null || !r.isConfirmedMissing) {
        return candidate;
      }
    }
    return null;
  }

  void _stepServer(int delta) {
    if (_streams.length <= 1) return;
    final next = _findNextPlayableServer(from: _serverIndex, step: delta) ??
        (_serverIndex + delta + _streams.length) % _streams.length;
    setState(() {
      _autoFailCount = 0;
      _serverIndex = next;
    });
    _mountCurrentServer();
  }

  MovieEpisode? _adjacentEpisode(int delta) {
    if (!_item.isSeries || _item.episodes.isEmpty) return null;
    final eps = _item.episodes;
    final idx =
        eps.indexWhere((e) => e.season == _season && e.episode == _episode);
    if (idx < 0) return null;
    final next = idx + delta;
    if (next < 0 || next >= eps.length) return null;
    return eps[next];
  }

  void _switchEpisode(int season, int episode) {
    final prevServer = _streams.isNotEmpty
        ? _streams[_serverIndex.clamp(0, _streams.length - 1)].serverName
        : '';
    setState(() {
      _season = season;
      _episode = episode;
      _autoFailCount = 0;
      _autoSkippedMissing = false;
      _audioHoppedSourceIds.clear();
      _rebuildStreams(keepServerName: prevServer);
    });
    _mountCurrentServer();
    unawaited(_probeCurrentTitle(force: false));
  }

  void _copyShareInfo() {
    final ep = _item.isSeries
        ? ' S${_season.toString().padLeft(2, '0')}E${_episode.toString().padLeft(2, '0')}'
        : '';
    final link = _item.imdbId.startsWith('tt')
        ? '\nhttps://www.imdb.com/title/${_item.imdbId}/'
        : '';
    unawaited(Clipboard.setData(
      ClipboardData(text: '${_item.title}$ep$link'),
    ));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Title & IMDb link copied to clipboard'),
        duration: Duration(seconds: 2),
      ),
    );
  }

  void _toggleFullscreen() {
    final next = !_fullscreen;
    setState(() => _fullscreen = next);
    if (next) {
      unawaited(
          SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky));
      unawaited(SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]));
    } else {
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
      unawaited(SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.portraitUp,
      ]));
    }
  }


  void _pickServerSheet() {
    final mgr = MovieExtensionManager.instance;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: XcomixTheme.background2,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) => ListenableBuilder(
        listenable: Listenable.merge([mgr, _checker]),
        builder: (ctx, _) {
          final checking = _checker.isChecking(_item.id, _season, _episode);
          final sortedIndices =
              List<int>.generate(_streams.length, (i) => i)
                ..sort((a, b) {
                  final sa = _streams[a];
                  final sb = _streams[b];
                  final ra = _serverRank(sa, preferLang: _selectedLangCode);
                  final rb = _serverRank(sb, preferLang: _selectedLangCode);
                  if (ra != rb) return ra.compareTo(rb);
                  final pa = _checker.resultFor(
                      _item.id, _season, _episode, sa.sourceId);
                  final pb = _checker.resultFor(
                      _item.id, _season, _episode, sb.sourceId);
                  return (pa?.latencyMs ?? 999999)
                      .compareTo(pb?.latencyMs ?? 999999);
                });

          final results = _checker.resultsFor(_item.id, _season, _episode);
          final missingCount =
              results.values.where((r) => r.isConfirmedMissing).length;
          final playableCount =
              results.values.where((r) => !r.isConfirmedMissing).length;

          return SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(ctx).height * 0.78,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 16, 12, 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Center(
                          child: Container(
                            width: 40,
                            height: 4,
                            margin: const EdgeInsets.only(bottom: 12),
                            decoration: BoxDecoration(
                              color: Colors.white.withOpacity(0.2),
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                        ),
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                'Watch options (${_streams.length})',
                                style: XcomixTheme.titleMedium,
                              ),
                            ),
                            TextButton.icon(
                              onPressed: checking
                                  ? null
                                  : () => _probeCurrentTitle(force: true),
                              icon: checking
                                  ? const SizedBox(
                                      width: 13,
                                      height: 13,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: XcomixTheme.violet,
                                      ),
                                    )
                                  : const Icon(Icons.fact_check_outlined,
                                      size: 16),
                              label: Text(checking ? 'Checking…' : 'Verify'),
                            ),
                          ],
                        ),
                        Text(
                          results.isEmpty
                              ? 'Checking which servers have this title…'
                              : '$playableCount reachable${missingCount > 0 ? ' · $missingCount missing this title' : ''}',
                          style: const TextStyle(
                              color: XcomixTheme.dimText, fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                  Flexible(
                    child: ListView.builder(
                      shrinkWrap: true,
                      padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
                      itemCount: sortedIndices.length,
                      itemBuilder: (_, pos) {
                        final i = sortedIndices[pos];
                        final s = _streams[i];
                        final selected = i == _serverIndex;
                        final isPrimary = mgr.primaryId == s.sourceId;
                        final chk = _checker.resultFor(
                            _item.id, _season, _episode, s.sourceId);

                        String badgeText;
                        Color badgeColor;
                        if (chk == null) {
                          badgeText = checking ? 'CHECK…' : 'READY';
                          badgeColor = XcomixTheme.dimText;
                        } else if (chk.status == MovieServerStatus.verified) {
                          final langs = chk.shortLangSummary;
                          badgeText = langs.isNotEmpty
                              ? 'VERIFIED · $langs'
                              : 'VERIFIED';
                          badgeColor = const Color(0xFF3FBF7F);
                        } else if (chk.status == MovieServerStatus.available) {
                          badgeText = 'AVAILABLE';
                          badgeColor = XcomixTheme.violet;
                        } else if (chk.status == MovieServerStatus.blocked) {
                          badgeText = 'TRYING';
                          badgeColor = Color(0xFFD96C33);
                        } else if (chk.status == MovieServerStatus.missing) {
                          badgeText = 'NO VIDEO';
                          badgeColor = Color(0xFFE93A5E);
                        } else {
                          badgeText = 'TIMEOUT';
                          badgeColor = Color(0xFFE3B341);
                        }

                        final isMissing = chk?.isConfirmedMissing == true;
                        return Opacity(
                          opacity: isMissing ? 0.55 : 1.0,
                          child: Container(
                            margin: const EdgeInsets.only(bottom: 6),
                            decoration: BoxDecoration(
                              color: selected
                                  ? XcomixTheme.violet.withOpacity(0.14)
                                  : Colors.white.withOpacity(0.03),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: selected
                                    ? XcomixTheme.violet.withOpacity(0.65)
                                    : (isMissing
                                        ? Color(0xFFE93A5E).withOpacity(0.3)
                                        : XcomixTheme.glassBorder),
                              ),
                            ),
                            child: ListTile(
                              dense: true,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                              leading: Icon(
                                isMissing
                                    ? Icons.block_rounded
                                    : selected
                                        ? Icons.play_circle_fill
                                        : Icons.play_circle_outline,
                                color: isMissing
                                    ? Color(0xFFE93A5E)
                                    : selected
                                        ? XcomixTheme.violet
                                        : XcomixTheme.dimText,
                              ),
                              title: Row(
                                children: [
                                  Flexible(
                                    child: Text(
                                      _serverDisplayLabel(i),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: selected
                                            ? XcomixTheme.violet
                                            : XcomixTheme.text,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 5, vertical: 1),
                                    decoration: BoxDecoration(
                                      color: badgeColor.withOpacity(0.16),
                                      borderRadius: BorderRadius.circular(5),
                                    ),
                                    child: Text(
                                      badgeText,
                                      style: TextStyle(
                                        color: badgeColor,
                                        fontSize: 9,
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              subtitle: Text(
                                isMissing && chk!.note.isNotEmpty
                                    ? chk.note
                                    : (chk?.qualities.isNotEmpty == true
                                        ? chk!.qualities.join(' / ')
                                        : s.quality),
                                style: const TextStyle(
                                  color: XcomixTheme.dimText,
                                  fontSize: 11,
                                ),
                              ),
                              trailing: IconButton(
                                tooltip: isPrimary
                                    ? 'Unpin default server'
                                    : 'Pin as default server',
                                icon: Icon(
                                  isPrimary ? Icons.star : Icons.star_border,
                                  color: isPrimary
                                      ? XcomixTheme.violet
                                      : XcomixTheme.dimText,
                                  size: 20,
                                ),
                                onPressed: () => mgr
                                    .setPrimary(isPrimary ? null : s.sourceId),
                              ),
                              onTap: () {
                                Navigator.pop(ctx);
                                setState(() {
                                  _serverIndex = i;
                                  _autoFailCount = 0;
                                  _autoSkippedMissing = true;
                                });
                                _mountCurrentServer();
                              },
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _actionBtn({
    required IconData icon,
    required String label,
    required VoidCallback? onTap,
    bool accent = false,
  }) {
    return Expanded(
      child: OutlinedButton(
        onPressed: onTap,
        style: OutlinedButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
          side: BorderSide(
            color: accent
                ? XcomixTheme.violet.withOpacity(0.55)
                : XcomixTheme.glassBorder,
          ),
          backgroundColor: accent
              ? XcomixTheme.violet.withOpacity(0.10)
              : Colors.white.withOpacity(0.03),
          foregroundColor: accent ? XcomixTheme.violet : XcomixTheme.text,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 18),
            const SizedBox(height: 3),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style:
                  const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700),
            ),
          ],
        ),
      ),
    );
  }

  Widget _playerBox() {
    final box = Stack(
      fit: StackFit.expand,
      children: [
        Container(color: Colors.black),
        if (_browser != null && _nativeInitialUrl.isNotEmpty)
          SmartBrowserView(
            key: ValueKey('mb-$_nativeViewGen'),
            controller: _browser!,
            initialUrl: _nativeInitialUrl,
            initialHeaders: _nativeInitialHeaders,
            allowedHosts: _trustedEmbedKeywords,
            allowedUrlSubstrings: _nativeAllowedSubs,
            userAgent: kMoviePlayerUserAgent,
            sniffingEnabled: false,
            adBlockEnabled: true,
          )
        else if (_controller != null)
          WebViewWidget(controller: _controller!),
        if (_loading && !_error)
          IgnorePointer(
            child: Align(
              alignment: Alignment.topCenter,
              child: Container(
                margin: const EdgeInsets.only(top: 10),
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: Colors.black.withOpacity(0.80),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: XcomixTheme.violet.withOpacity(0.45)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const SizedBox(
                      width: 12,
                      height: 12,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: XcomixTheme.violet,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      _statusNote.isNotEmpty
                          ? _statusNote
                          : 'Loading ${_serverDisplayLabel(_serverIndex)}…',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        if (_error)
          Container(
            color: Colors.black.withOpacity(0.92),
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(Icons.error_outline,
                    color: XcomixTheme.violet, size: 32),
                const SizedBox(height: 8),
                const Text(
                  'This option failed to load',
                  style: TextStyle(
                      color: Colors.white, fontWeight: FontWeight.w800),
                ),
                if (_errorMsg.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    _errorMsg,
                    maxLines: 2,
                    textAlign: TextAlign.center,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        color: XcomixTheme.dimText, fontSize: 12),
                  ),
                ],
                const SizedBox(height: 12),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  alignment: WrapAlignment.center,
                  children: [
                    FilledButton.icon(
                      onPressed: () => _stepServer(1),
                      style: FilledButton.styleFrom(
                        backgroundColor: XcomixTheme.violet,
                        foregroundColor: const Color(0xFF0B0D1A),
                      ),
                      icon: const Icon(Icons.skip_next, size: 18),
                      label: const Text('Next working option'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _mountCurrentServer,
                      icon: const Icon(Icons.refresh, size: 18),
                      label: const Text('Retry'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        // Minimal fullscreen-only floating corner controls so the server's
        // native player UI remains completely unobstructed.
        if (_fullscreen && !_error)
          Positioned(
            top: 8,
            right: 8,
            child: SafeArea(
              bottom: false,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: 'Switch option',
                    onPressed: _pickServerSheet,
                    icon: const Icon(Icons.dns_outlined, color: Colors.white, size: 20),
                    style: IconButton.styleFrom(
                      backgroundColor: Colors.black.withOpacity(0.5),
                      minimumSize: const Size(38, 38),
                    ),
                  ),
                  const SizedBox(width: 6),
                  IconButton(
                    tooltip: 'Reload',
                    onPressed: _mountCurrentServer,
                    icon: const Icon(Icons.refresh_rounded, color: Colors.white, size: 20),
                    style: IconButton.styleFrom(
                      backgroundColor: Colors.black.withOpacity(0.5),
                      minimumSize: const Size(38, 38),
                    ),
                  ),
                  const SizedBox(width: 6),
                  IconButton(
                    tooltip: 'Exit Fullscreen',
                    onPressed: _toggleFullscreen,
                    icon: const Icon(Icons.fullscreen_exit, color: Colors.white, size: 22),
                    style: IconButton.styleFrom(
                      backgroundColor: Colors.black.withOpacity(0.5),
                      minimumSize: const Size(38, 38),
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );

    if (_fullscreen) return box;
    return AspectRatio(aspectRatio: 16 / 9, child: box);
  }

  @override
  Widget build(BuildContext context) {
    if (_fullscreen) {
      return Scaffold(
        backgroundColor: Colors.black,
        body: _playerBox(),
      );
    }

    final active = _streams.isNotEmpty
        ? _streams[_serverIndex.clamp(0, _streams.length - 1)]
        : null;
    final activeCheck = active != null
        ? _checker.resultFor(_item.id, _season, _episode, active.sourceId)
        : null;
    final verifiedLangs =
        _checker.verifiedLanguagesFor(_item.id, _season, _episode);
    final activeQualities = active != null
        ? _checker.qualitiesFor(_item.id, _season, _episode, active.sourceId)
        : const <String>[];
    final checking = _checker.isChecking(_item.id, _season, _episode);
    final results = _checker.resultsFor(_item.id, _season, _episode);
    final playableCount =
        results.values.where((r) => !r.isConfirmedMissing).length;
    final supportsSubParam =
        active?.sourceId == 'hdplay4u' || active?.sourceId == 'vidfast';

    final seasons = _item.seasons;
    final seasonEps = _item.isSeries
        ? _item.episodesForSeason(_season)
        : const <MovieEpisode>[];
    final prevEp = _adjacentEpisode(-1);
    final nextEp = _adjacentEpisode(1);

    return Scaffold(
      backgroundColor: XcomixTheme.background,
      appBar: AppBar(
        backgroundColor: Colors.black,
        elevation: 0,
        title: Text(
          _item.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          IconButton(
            tooltip: 'Copy Title & IMDb Link',
            icon: const Icon(Icons.share_outlined),
            onPressed: _copyShareInfo,
          ),
          IconButton(
            tooltip: 'Switch option',
            icon: const Icon(Icons.dns_outlined),
            onPressed: _pickServerSheet,
          ),
          IconButton(
            tooltip: 'Fullscreen',
            icon: const Icon(Icons.fullscreen_rounded),
            onPressed: _toggleFullscreen,
          ),
        ],
      ),
      body: AuroraBackground(
        child: Column(
          children: [
            _playerBox(),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 28),
                children: [
                  Entrance(
                    child: Text(
                      _item.isSeries
                          ? '${_item.title} · S${_season.toString().padLeft(2, '0')}E${_episode.toString().padLeft(2, '0')}'
                          : _item.title,
                      style: const TextStyle(
                        color: XcomixTheme.text,
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Flexible(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: (activeCheck?.isConfirmedMissing == true
                                    ? Color(0xFFE93A5E)
                                    : activeCheck?.status ==
                                            MovieServerStatus.verified
                                        ? const Color(0xFF3FBF7F)
                                        : XcomixTheme.violet)
                                .withOpacity(0.14),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: (activeCheck?.isConfirmedMissing == true
                                      ? Color(0xFFE93A5E)
                                      : activeCheck?.status ==
                                              MovieServerStatus.verified
                                          ? const Color(0xFF3FBF7F)
                                          : XcomixTheme.violet)
                                  .withOpacity(0.4),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                activeCheck?.isConfirmedMissing == true
                                    ? Icons.error_outline
                                    : activeCheck?.status ==
                                            MovieServerStatus.verified
                                        ? Icons.verified_rounded
                                        : Icons.play_circle_outline,
                                size: 13,
                                color: activeCheck?.isConfirmedMissing == true
                                    ? Color(0xFFE93A5E)
                                    : activeCheck?.status ==
                                            MovieServerStatus.verified
                                        ? const Color(0xFF3FBF7F)
                                        : XcomixTheme.violet,
                              ),
                              const SizedBox(width: 4),
                              Flexible(
                                child: Text(
                                  active != null
                                      ? '${_serverDisplayLabel(_serverIndex)}${activeCheck?.isConfirmedMissing == true ? ' · No Video' : ''}'
                                      : 'No option',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: activeCheck?.isConfirmedMissing == true
                                        ? Color(0xFFE93A5E)
                                        : activeCheck?.status ==
                                                MovieServerStatus.verified
                                            ? const Color(0xFF3FBF7F)
                                            : XcomixTheme.violet,
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      if (_item.year.isNotEmpty) ...[
                        const SizedBox(width: 8),
                        Text(
                          _item.year,
                          style: const TextStyle(
                            color: XcomixTheme.dimText,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      _actionBtn(
                        icon: Icons.skip_previous_rounded,
                        label: _item.isSeries ? 'Prev Ep' : 'Prev',
                        onTap: _item.isSeries
                            ? (prevEp != null
                                ? () => _switchEpisode(
                                    prevEp.season, prevEp.episode)
                                : null)
                            : (_streams.length > 1
                                ? () => _stepServer(-1)
                                : null),
                      ),
                      const SizedBox(width: 8),
                      _actionBtn(
                        icon: Icons.skip_next_rounded,
                        label: _item.isSeries ? 'Next Ep' : 'Next',
                        onTap: _item.isSeries
                            ? (nextEp != null
                                ? () => _switchEpisode(
                                    nextEp.season, nextEp.episode)
                                : null)
                            : (_streams.length > 1
                                ? () => _stepServer(1)
                                : null),
                      ),
                      const SizedBox(width: 8),
                      _actionBtn(
                        icon: Icons.dns_outlined,
                        label: results.isNotEmpty
                            ? 'Watch options ($playableCount)'
                            : 'Watch options (${_streams.length})',
                        accent: true,
                        onTap: _pickServerSheet,
                      ),
                      const SizedBox(width: 8),
                      _actionBtn(
                        icon: Icons.refresh_rounded,
                        label: 'Reload',
                        onTap: _mountCurrentServer,
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  if (active?.sourceId == 'flixmet' &&
                      _flixmetMirrors.length > 1) ...[
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          for (var i = 0; i < _flixmetMirrors.length; i++)
                            Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: NeonPill(
                                label: 'Mirror ${i + 1}',
                                selected: i == _flixmetMirrorIdx,
                                selectedColor: XcomixTheme.violet,
                                onTap: () {
                                  if (i == _flixmetMirrorIdx) return;
                                  setState(() => _flixmetMirrorIdx = i);
                                  _mountCurrentServer();
                                },
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],
                  if (verifiedLangs.isNotEmpty) ...[
                    const Text(
                      'AUDIO TRACKS',
                      style: TextStyle(
                        color: XcomixTheme.dimText,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 1.0,
                      ),
                    ),
                    const SizedBox(height: 6),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          for (final track in verifiedLangs)
                            Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: ChoiceChip(
                                label: Text(track.name),
                                selected: _selectedLangCode?.toLowerCase() ==
                                    track.code.toLowerCase(),
                                selectedColor:
                                    XcomixTheme.violet.withOpacity(0.28),
                                onSelected: (_) =>
                                    _selectVerifiedLanguage(track),
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        ChoiceChip(
                          avatar: const Icon(Icons.translate_rounded,
                              size: 16, color: XcomixTheme.violet),
                          label: Text(
                            'Audio: ${languageDisplayName(_effectivePreferredLangCode())} ▾',
                          ),
                          selected: (_selectedLangCode ?? '').isNotEmpty,
                          selectedColor: XcomixTheme.violet.withOpacity(0.26),
                          onSelected: (_) => _openAudioLanguageSheet(),
                        ),
                        const SizedBox(width: 8),
                        ChoiceChip(
                          label: const Text('Original'),
                          selected: _audioMode == 'original' &&
                              (_selectedLangCode == null ||
                                  _selectedLangCode!.isEmpty),
                          selectedColor: XcomixTheme.violet.withOpacity(0.24),
                          onSelected: (_) =>
                              _switchAudioModePreference('original'),
                        ),
                        const SizedBox(width: 8),
                        ChoiceChip(
                          label: Text(checking ? 'Checking Hindi…' : 'Hindi'),
                          selected: _selectedLangCode == 'hi' ||
                              _audioMode == 'hindi',
                          selectedColor: XcomixTheme.violet.withOpacity(0.24),
                          onSelected: (_) =>
                              _switchAudioModePreference('hindi'),
                        ),
                      ],
                    ),
                  ),
                  if (activeQualities.isNotEmpty ||
                      supportsSubParam ||
                      _item.isSeries) ...[
                    const SizedBox(height: 10),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          if (active?.sourceId == 'hdplay4u' &&
                              activeQualities.isNotEmpty) ...[
                            ChoiceChip(
                              label: const Text('Auto Q'),
                              selected: _selectedQuality == null,
                              selectedColor: XcomixTheme.violet.withOpacity(0.22),
                              onSelected: (_) => _selectQuality(null),
                            ),
                            const SizedBox(width: 8),
                            for (final q in activeQualities) ...[
                              ChoiceChip(
                                label: Text(q),
                                selected: _selectedQuality == q.toLowerCase(),
                                selectedColor:
                                    XcomixTheme.violet.withOpacity(0.22),
                                onSelected: (_) =>
                                    _selectQuality(q.toLowerCase()),
                              ),
                              const SizedBox(width: 8),
                            ],
                          ],
                          if (supportsSubParam) ...[
                            ChoiceChip(
                              label: const Text('Sub Off'),
                              selected: _selectedSubCode == 'off',
                              onSelected: (_) => _selectSub('off'),
                            ),
                            const SizedBox(width: 8),
                            ChoiceChip(
                              label: const Text('EN Sub'),
                              selected: _selectedSubCode == 'en',
                              onSelected: (_) => _selectSub('en'),
                            ),
                            const SizedBox(width: 8),
                            if (active?.sourceId == 'hdplay4u') ...[
                              ChoiceChip(
                                label: const Text('HI Sub'),
                                selected: _selectedSubCode == 'hi',
                                onSelected: (_) => _selectSub('hi'),
                              ),
                              const SizedBox(width: 8),
                            ],
                          ],
                          if (_item.isSeries)
                            ListenableBuilder(
                              listenable: MovieLibrary.instance,
                              builder: (_, __) {
                                final watched = MovieLibrary.instance
                                    .isEpisodeWatched(
                                        _item.id, _season, _episode);
                                return FilterChip(
                                  avatar: Icon(
                                    watched
                                        ? Icons.check_circle_rounded
                                        : Icons.circle_outlined,
                                    size: 16,
                                    color: watched
                                        ? XcomixTheme.violet
                                        : XcomixTheme.dimText,
                                  ),
                                  label:
                                      Text(watched ? 'Watched' : 'Mark Done'),
                                  selected: watched,
                                  selectedColor:
                                      XcomixTheme.violet.withOpacity(0.22),
                                  onSelected: (_) => MovieLibrary.instance
                                      .toggleEpisodeWatched(
                                          _item.id, _season, _episode),
                                );
                              },
                            ),
                        ],
                      ),
                    ),
                  ],
                  if (_item.isSeries && seasons.length > 1) ...[
                    const SizedBox(height: 18),
                    const Text('Seasons', style: XcomixTheme.titleMedium),
                    const SizedBox(height: 8),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          for (final s in seasons)
                            Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: ChoiceChip(
                                label: Text('Season $s'),
                                selected: s == _season,
                                selectedColor:
                                    XcomixTheme.violet.withOpacity(0.24),
                                onSelected: (_) {
                                  final eps = _item.episodesForSeason(s);
                                  final firstEp =
                                      eps.isNotEmpty ? eps.first.episode : 1;
                                  _switchEpisode(s, firstEp);
                                },
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                  if (_item.isSeries && seasonEps.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    Text(
                      'Season $_season Episodes (${seasonEps.length})',
                      style: XcomixTheme.titleMedium,
                    ),
                    const SizedBox(height: 10),
                    ListenableBuilder(
                      listenable: MovieLibrary.instance,
                      builder: (_, __) => Column(
                        children: [
                          for (final ep in seasonEps)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: ListTile(
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                  side: BorderSide(
                                    color: ep.episode == _episode &&
                                            ep.season == _season
                                        ? XcomixTheme.violet
                                        : XcomixTheme.glassBorder,
                                  ),
                                ),
                                tileColor: ep.episode == _episode &&
                                        ep.season == _season
                                    ? XcomixTheme.violet.withOpacity(0.14)
                                    : Colors.white.withOpacity(0.04),
                                leading: Text(
                                  ep.label,
                                  style: const TextStyle(
                                    color: XcomixTheme.violet,
                                    fontWeight: FontWeight.w800,
                                    fontSize: 12,
                                  ),
                                ),
                                title: Text(
                                  ep.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: XcomixTheme.text,
                                    fontWeight: FontWeight.w700,
                                    fontSize: 13.5,
                                  ),
                                ),
                                trailing: MovieLibrary.instance
                                        .isEpisodeWatched(
                                            _item.id, ep.season, ep.episode)
                                    ? const Icon(Icons.check_circle_rounded,
                                        color: XcomixTheme.violet, size: 18)
                                    : null,
                                onTap: () =>
                                    _switchEpisode(ep.season, ep.episode),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                  if (_item.description.isNotEmpty) ...[
                    const SizedBox(height: 18),
                    const Text('Synopsis', style: XcomixTheme.titleMedium),
                    const SizedBox(height: 6),
                    Text(
                      _item.description,
                      style: const TextStyle(
                        color: Color(0xFFC9CEDE),
                        fontSize: 13.5,
                        height: 1.5,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
