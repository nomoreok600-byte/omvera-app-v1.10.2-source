// Vertical Reel-style Microdrama Player (TikTok / DramaBox swipe UX).
// Supports both:
//   - Series Mode: swipe up/down between EP 1..N with auto-advance on end.
//   - For You Feed Mode: swipe up/down across endless short dramas.
// Uses a single shared WebViewController on the active settled reel so memory
// stays low and swiping stays buttery smooth.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

import '../anime/anime_local_proxy.dart';
import '../theme.dart';
import 'drama_api.dart';
import 'drama_detail.dart';
import 'drama_library.dart';
import 'drama_models.dart';
import 'drama_widgets.dart';

const String _kReelUserAgent =
    'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36';

/// Builds a minimal, zero-clutter vertical HLS/MP4 player page controlled by
/// Flutter's native Reels UI overlay via the XcomixPlayer JS bridge.
String buildDramaReelHtml({
  required String streamUrl,
  required bool isHls,
  int startSec = 0,
  double initialSpeed = 1.0,
  String initialFit = 'cover',
  bool initialMuted = false,
}) {
  final urlJson = jsonEncode(streamUrl);
  final fitCss = initialFit == 'contain' ? 'contain' : 'cover';
  final mutedAttr = initialMuted ? 'muted' : '';
  return '''<!doctype html>
<html>
<head>
<meta charset="utf-8"/>
<meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no"/>
<style>
  html,body{margin:0;padding:0;width:100%;height:100%;background:#000;overflow:hidden;}
  #v{width:100%;height:100%;object-fit:$fitCss;background:#000;display:block;}
</style>
<script src="https://cdnjs.cloudflare.com/ajax/libs/hls.js/1.5.17/hls.min.js"></script>
</head>
<body>
<video id="v" playsinline webkit-playsinline autoplay preload="auto" $mutedAttr></video>
<script>
(function(){
  var v = document.getElementById('v');
  var src = $urlJson;
  var isHls = ${isHls ? 'true' : 'false'};
  var startSec = $startSec;
  var hls = null;
  var didSeek = false;
  var lastPos = -1;
  var didReady = false;
  var endedSent = false;

  function post(m) {
    try {
      if (window.XcomixPlayer && window.XcomixPlayer.postMessage) {
        window.XcomixPlayer.postMessage(String(m));
      }
    } catch (_) {}
  }

  function applyStart() {
    if (!didSeek && startSec > 2 && isFinite(v.duration) && v.duration > startSec + 2) {
      didSeek = true;
      try { v.currentTime = startSec; } catch (_) {}
    }
  }

  function tryPlay() {
    try {
      v.playbackRate = $initialSpeed;
      var p = v.play();
      if (p && typeof p.catch === 'function') {
        p.catch(function() {
          post('play_blocked');
        });
      }
    } catch (_) {}
  }

  v.addEventListener('loadedmetadata', function() {
    if (!didReady) { didReady = true; post('ready'); }
    if (isFinite(v.duration) && v.duration > 0) post('dur:' + Math.floor(v.duration));
    applyStart();
  });
  v.addEventListener('canplay', function() {
    if (!didReady) { didReady = true; post('ready'); }
    applyStart();
    tryPlay();
  });
  v.addEventListener('playing', function() {
    post('playing');
    post('paused:0');
  });
  v.addEventListener('pause', function() {
    if (!v.ended) post('paused:1');
  });
  v.addEventListener('waiting', function() { post('buffering:1'); });
  v.addEventListener('timeupdate', function() {
    var p = Math.floor(v.currentTime || 0);
    if (p !== lastPos) {
      lastPos = p;
      post('pos:' + p);
    }
    if (isFinite(v.duration) && v.duration > 0 && p <= 2) {
      post('dur:' + Math.floor(v.duration));
    }
  });
  v.addEventListener('ended', function() {
    if (!endedSent) { endedSent = true; post('ended'); }
  });
  v.addEventListener('error', function() {
    post('err:video');
  });

  window.dramaTogglePlay = function() {
    if (v.paused) { tryPlay(); return 1; }
    v.pause();
    return 0;
  };
  window.dramaSetPaused = function(flag) {
    if (flag) { v.pause(); } else { tryPlay(); }
  };
  window.dramaSeek = function(sec) {
    try { v.currentTime = Math.max(0, Number(sec) || 0); } catch (_) {}
  };
  window.dramaSetSpeed = function(s) {
    try { v.playbackRate = Number(s) || 1; } catch (_) {}
  };
  window.dramaSetFit = function(f) {
    try { v.style.objectFit = (f === 'contain' ? 'contain' : 'cover'); } catch (_) {}
  };
  window.dramaSetMuted = function(m) {
    try { v.muted = !!m; } catch (_) {}
  };

  if (isHls && window.Hls && Hls.isSupported()) {
    hls = new Hls({
      enableWorker: true,
      enableSoftwareAES: true,
      maxBufferLength: 18,
      maxMaxBufferLength: 36,
      manifestLoadingTimeOut: 8000,
      levelLoadingTimeOut: 8000,
      fragLoadingTimeOut: 10000
    });
    hls.loadSource(src);
    hls.attachMedia(v);
    hls.on(Hls.Events.MANIFEST_PARSED, function() {
      tryPlay();
    });
    hls.on(Hls.Events.ERROR, function(_, data) {
      if (data && data.fatal) {
        if (data.type === Hls.ErrorTypes.NETWORK_ERROR) {
          post('err:net');
        } else if (data.type === Hls.ErrorTypes.MEDIA_ERROR) {
          try { hls.recoverMediaError(); } catch (_) { post('err:media'); }
        } else {
          post('err:hls');
        }
      }
    });
  } else {
    v.src = src;
    tryPlay();
  }
})();
</script>
</body>
</html>''';
}

class DramaReelPlayerScreen extends StatefulWidget {
  final DramaItem? item;
  final List<DramaEpisode> initialEpisodes;
  final int initialEpisode;
  final List<DramaItem> feedItems;
  final int initialFeedIndex;
  final bool isFeedMode;

  /// Series mode: swipe up/down through episodes of a single short drama.
  const DramaReelPlayerScreen({
    super.key,
    required DramaItem this.item,
    this.initialEpisodes = const [],
    this.initialEpisode = 1,
  })  : isFeedMode = false,
        feedItems = const [],
        initialFeedIndex = 0;

  /// For You mode: swipe up/down across endless short dramas (Episode 1 each).
  const DramaReelPlayerScreen.feed({
    super.key,
    required this.feedItems,
    this.initialFeedIndex = 0,
  })  : isFeedMode = true,
        item = null,
        initialEpisodes = const [],
        initialEpisode = 1;

  @override
  State<DramaReelPlayerScreen> createState() => _DramaReelPlayerScreenState();
}

class _DramaReelPlayerScreenState extends State<DramaReelPlayerScreen> {
  late PageController _pageController;
  DramaItem? _seriesItem;
  List<DramaEpisode> _episodes = const [];
  List<DramaItem> _feed = [];
  bool _loadingMoreFeed = false;

  int _activeIndex = 0;
  int _loadGen = 0;
  WebViewController? _controller;
  int _playerKeyGen = 0;

  bool _loading = true;
  bool _buffering = false;
  bool _paused = false;
  bool _muted = false;
  bool _error = false;
  String _errorMsg = '';
  bool _autoNext = true;
  double _speed = 1.0;
  String _fit = 'cover';
  int _posSec = 0;
  int _durSec = 0;
  int _lastSavedSec = 0;
  bool _expandSynopsis = false;

  bool _showPlayFlash = false;
  bool _showHeartBurst = false;
  bool _controlsVisible = true;
  String _seekFlash = '';
  bool _scrubbing = false;
  Timer? _controlsTimer;
  Timer? _seekFlashTimer;
  Timer? _flashTimer;
  Timer? _heartTimer;
  Timer? _settleTimer;
  bool _usedProxyFallback = false;
  bool _usedRefreshFallback = false;

  DramaLibrary get _lib => DramaLibrary.instance;

  @override
  void initState() {
    super.initState();
    unawaited(
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky));
    unawaited(_lib.ensureLoaded());
    unawaited(_restorePlayerPrefs());

    if (widget.isFeedMode) {
      _feed = List<DramaItem>.from(widget.feedItems);
      _activeIndex =
          widget.initialFeedIndex.clamp(0, (_feed.length - 1).clamp(0, 9999));
      _pageController = PageController(initialPage: _activeIndex);
      if (_feed.isNotEmpty) {
        unawaited(_loadReelAt(_activeIndex));
      } else {
        unawaited(_appendMoreFeed().then((_) {
          if (mounted && _feed.isNotEmpty) unawaited(_loadReelAt(0));
        }));
      }
    } else {
      _seriesItem = widget.item;
      _episodes = List<DramaEpisode>.from(widget.initialEpisodes);
      final idx = _episodes.indexWhere((e) => e.ep == widget.initialEpisode);
      _activeIndex = idx >= 0 ? idx : 0;
      _pageController = PageController(initialPage: _activeIndex);
      unawaited(_bootstrapSeries());
    }
  }

  Future<void> _restorePlayerPrefs() async {
    final prefs = await _lib.loadPlayerPrefs();
    if (!mounted) return;
    setState(() {
      _autoNext = prefs.autoNext;
      _speed = prefs.speed;
      _fit = prefs.fit;
      _muted = prefs.muted;
    });
  }

  void _persistPlayerPrefs() {
    unawaited(_lib.savePlayerPrefs(
      autoNext: _autoNext,
      speed: _speed,
      fit: _fit,
      muted: _muted,
    ));
  }

  void _pokeControls() {
    _controlsTimer?.cancel();
    if (!_controlsVisible && mounted) {
      setState(() => _controlsVisible = true);
    }
    _controlsTimer = Timer(const Duration(milliseconds: 3500), () {
      if (!mounted || _paused || _error || _loading) return;
      setState(() => _controlsVisible = false);
    });
  }

  void _setWakelock(bool on) {
    unawaited((on ? WakelockPlus.enable() : WakelockPlus.disable())
        .catchError((_) {}));
  }

  @override
  void dispose() {
    _loadGen++;
    _saveCurrentProgress();
    _flashTimer?.cancel();
    _heartTimer?.cancel();
    _settleTimer?.cancel();
    _controlsTimer?.cancel();
    _seekFlashTimer?.cancel();
    _pageController.dispose();
    unawaited(WakelockPlus.disable().catchError((_) {}));
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    super.dispose();
  }

  Future<void> _bootstrapSeries() async {
    var base = _seriesItem;
    if (base == null) return;
    if (_episodes.isEmpty) {
      setState(() => _loading = true);
      final resolved = await DramaApi.instance.resolvePlayable(base);
      if (!mounted) return;
      base = resolved.item;
      _seriesItem = base;
      final eps = resolved.episodes;
      if (eps.isNotEmpty) {
        final idx = eps.indexWhere((e) => e.ep == widget.initialEpisode);
        final target = idx >= 0 ? idx : 0;
        setState(() {
          _episodes = eps;
          _activeIndex = target;
        });
        if (_pageController.hasClients && target != 0) {
          _pageController.jumpToPage(target);
        }
        await _loadReelAt(target);
      } else if (base.webWatchUrl.isNotEmpty && mounted) {
        // Clean ad-blocked web player fallback when no direct stream exists yet.
        Navigator.of(context).pushReplacement(
          MaterialPageRoute(
            builder: (_) => DramaWebFallbackScreen(item: base!),
          ),
        );
      } else {
        setState(() {
          _loading = false;
          _error = true;
          _errorMsg = 'No playable episodes found for this drama.';
        });
      }
    } else {
      await _loadReelAt(_activeIndex);
    }
  }

  Future<void> _appendMoreFeed() async {
    if (_loadingMoreFeed) return;
    _loadingMoreFeed = true;
    try {
      final more = await DramaApi.instance.fetchRandom(limit: 12);
      if (!mounted || more.isEmpty) return;
      final existing = _feed.map((e) => e.slug).toSet();
      final fresh = more.where((e) => !existing.contains(e.slug)).toList();
      if (fresh.isNotEmpty) {
        setState(() => _feed.addAll(fresh));
      }
    } finally {
      _loadingMoreFeed = false;
    }
  }

  DramaItem? _itemAt(int index) {
    if (widget.isFeedMode) {
      if (index < 0 || index >= _feed.length) return null;
      return _feed[index];
    }
    return _seriesItem;
  }

  int _episodeNumberAt(int index) {
    if (widget.isFeedMode) return 1;
    if (index < 0 || index >= _episodes.length) return 1;
    return _episodes[index].ep;
  }

  void _saveCurrentProgress() {
    final item = _itemAt(_activeIndex);
    if (item == null) return;
    final ep = _episodeNumberAt(_activeIndex);
    final total = widget.isFeedMode ? item.episodeCountHint : _episodes.length;
    unawaited(_lib.recordWatch(
      item,
      episode: ep,
      totalEpisodes: total,
      positionSec: _posSec,
      durationSec: _durSec,
    ));
  }

  void _onPageChanged(int idx) {
    _saveCurrentProgress();
    setState(() {
      _activeIndex = idx;
      _expandSynopsis = false;
      _posSec = 0;
      _durSec = 0;
      _lastSavedSec = 0;
      _paused = false;
      _error = false;
      _errorMsg = '';
      _loading = true;
      _controller = null;
    });
    if (widget.isFeedMode && idx >= _feed.length - 4) {
      unawaited(_appendMoreFeed());
    }
    _settleTimer?.cancel();
    _settleTimer = Timer(const Duration(milliseconds: 120), () {
      if (!mounted || _activeIndex != idx) return;
      unawaited(_loadReelAt(idx));
    });
  }

  Future<void> _loadReelAt(
    int idx, {
    bool useProxy = false,
    String? overrideUrl,
  }) async {
    _loadGen++;
    final gen = _loadGen;
    if (!useProxy && overrideUrl == null) {
      _usedProxyFallback = false;
      _usedRefreshFallback = false;
    }

    DramaItem? item = _itemAt(idx);
    if (item == null) return;

    setState(() {
      _loading = true;
      _buffering = false;
      _error = false;
      _errorMsg = '';
    });

    int epNum = _episodeNumberAt(idx);
    String rawUrl = overrideUrl ?? '';

    if (rawUrl.isEmpty) {
      if (widget.isFeedMode) {
        if (item.dramaId.isEmpty &&
            !item.isDramaBoxSource &&
            !item.isNartoSource) {
          item = await DramaApi.instance.fetchDetail(item);
          if (!mounted || gen != _loadGen) return;
          _feed[idx] = item;
        }
        if (item.embedUrl.isNotEmpty) {
          rawUrl = item.embedUrl;
        } else {
          final resolved = await DramaApi.instance.resolvePlayable(item);
          if (!mounted || gen != _loadGen) return;
          item = resolved.item;
          _feed[idx] = item;
          if (resolved.episodes.isNotEmpty) {
            rawUrl = resolved.episodes.first.url;
          }
        }
      } else {
        if (idx >= 0 && idx < _episodes.length) {
          rawUrl = _episodes[idx].url;
          epNum = _episodes[idx].ep;
        }
      }
    }

    if (rawUrl.isEmpty) {
      setState(() {
        _loading = false;
        _error = true;
        _errorMsg = 'Stream unavailable for this episode.';
      });
      return;
    }

    // Resume saved position inside Series mode when reopening the same
    // episode. Read history BEFORE recording, and record with the resume
    // point so it is never wiped back to zero.
    int startSec = 0;
    int startDur = 0;
    if (!widget.isFeedMode) {
      final hist = _lib.historyFor(item.slug.isNotEmpty ? item.slug : item.id);
      if (hist != null && hist.episode == epNum && hist.positionSec > 5) {
        startSec = hist.positionSec;
        startDur = hist.durationSec;
      }
    }
    if (startSec > 0) {
      setState(() {
        _posSec = startSec;
        if (startDur > 0) _durSec = startDur;
      });
    }
    unawaited(_lib.recordWatch(
      item,
      episode: epNum,
      totalEpisodes:
          widget.isFeedMode ? item.episodeCountHint : _episodes.length,
      positionSec: startSec,
      durationSec: startDur,
    ));

    final isHls = rawUrl.toLowerCase().contains('.m3u8');
    String playUrl = rawUrl;
    String playerPageUrl;
    try {
      if (useProxy) {
        playUrl = await AnimeLocalProxy.instance.proxyUrl(
          rawUrl,
          headers: const {
            'User-Agent': _kReelUserAgent,
            'Referer': 'https://chartdrama.com/',
            'Origin': 'https://chartdrama.com',
          },
        );
      }
      final html = buildDramaReelHtml(
        streamUrl: playUrl,
        isHls: isHls,
        startSec: startSec,
        initialSpeed: _speed,
        initialFit: _fit,
        initialMuted: _muted,
      );
      playerPageUrl = await AnimeLocalProxy.instance.registerPlayerHtml(html);
    } catch (_) {
      if (!mounted || gen != _loadGen) return;
      setState(() {
        _loading = false;
        _error = true;
        _errorMsg = 'Could not prepare video stream.';
      });
      return;
    }
    if (!mounted || gen != _loadGen) return;

    final activeItem = item;
    final ctrl = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(Colors.black)
      ..setUserAgent(_kReelUserAgent)
      ..addJavaScriptChannel(
        'XcomixPlayer',
        onMessageReceived: (msg) =>
            _onPlayerMsg(gen, idx, activeItem, epNum, rawUrl, msg.message),
      )
      ..setNavigationDelegate(NavigationDelegate(
        onPageFinished: (_) {
          if (!mounted || gen != _loadGen) return;
          if (_loading) setState(() => _loading = false);
        },
      ));

    final platform = ctrl.platform;
    if (platform is AndroidWebViewController) {
      unawaited(platform
          .setMediaPlaybackRequiresUserGesture(false)
          .catchError((_) {}));
    }
    unawaited(ctrl.loadRequest(Uri.parse(playerPageUrl)));

    setState(() {
      _playerKeyGen++;
      _controller = ctrl;
      _loading = true;
      _paused = false;
      _error = false;
    });
  }

  void _onPlayerMsg(
    int gen,
    int idx,
    DramaItem item,
    int epNum,
    String rawUrl,
    String text,
  ) {
    if (!mounted || gen != _loadGen) return;
    if (text == 'ready' || text == 'playing') {
      setState(() {
        _loading = false;
        _buffering = false;
        _error = false;
        if (text == 'playing') _paused = false;
      });
      if (text == 'playing') {
        _setWakelock(true);
        _pokeControls();
      }
      return;
    }
    if (text == 'play_blocked') {
      setState(() {
        _loading = false;
        _paused = true;
      });
      return;
    }
    if (text == 'paused:1') {
      if (!_paused) setState(() => _paused = true);
      _setWakelock(false);
      _pokeControls();
      return;
    }
    if (text == 'paused:0') {
      if (_paused || _buffering) {
        setState(() {
          _paused = false;
          _buffering = false;
        });
      }
      return;
    }
    if (text == 'buffering:1') {
      if (!_buffering && !_loading) setState(() => _buffering = true);
      return;
    }
    if (text.startsWith('dur:')) {
      final d = int.tryParse(text.substring(4)) ?? 0;
      if (d > 0 && d != _durSec) setState(() => _durSec = d);
      return;
    }
    if (text.startsWith('pos:')) {
      final p = int.tryParse(text.substring(4)) ?? 0;
      if (_scrubbing) return;
      if (p != _posSec) {
        setState(() {
          _posSec = p;
          if (_loading || _buffering) {
            _loading = false;
            _buffering = false;
          }
        });
      }
      if (p > 0 && (p - _lastSavedSec).abs() >= 5) {
        _lastSavedSec = p;
        unawaited(_lib.recordWatch(
          item,
          episode: epNum,
          totalEpisodes:
              widget.isFeedMode ? item.episodeCountHint : _episodes.length,
          positionSec: p,
          durationSec: _durSec,
        ));
      }
      return;
    }
    if (text == 'ended') {
      final total = widget.isFeedMode ? _feed.length : _episodes.length;
      if (_autoNext && idx + 1 < total && _pageController.hasClients) {
        _pageController.nextPage(
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOutCubic,
        );
      } else {
        setState(() => _paused = true);
      }
      return;
    }
    if (text.startsWith('err:')) {
      if (!_usedProxyFallback) {
        _usedProxyFallback = true;
        unawaited(_loadReelAt(idx, useProxy: true, overrideUrl: rawUrl));
        return;
      }
      if (!_usedRefreshFallback && item.dramaId.isNotEmpty) {
        _usedRefreshFallback = true;
        unawaited(() async {
          final refreshed =
              await DramaApi.instance.refreshEpisodeUrl(item.dramaId, epNum);
          if (!mounted || gen != _loadGen) return;
          if (refreshed != null && refreshed.isNotEmpty) {
            await _loadReelAt(idx, useProxy: true, overrideUrl: refreshed);
          } else {
            setState(() {
              _loading = false;
              _error = true;
              _errorMsg = 'Episode failed to load. Tap Retry or swipe next.';
            });
          }
        }());
        return;
      }
      setState(() {
        _loading = false;
        _error = true;
        _errorMsg = 'Episode failed to load. Tap Retry or swipe next.';
      });
    }
  }

  void _togglePlayPause() {
    final ctrl = _controller;
    if (ctrl == null) return;
    unawaited(
        ctrl.runJavaScript('if(window.dramaTogglePlay) dramaTogglePlay();'));
    setState(() {
      _paused = !_paused;
      _showPlayFlash = true;
    });
    _pokeControls();
    _flashTimer?.cancel();
    _flashTimer = Timer(const Duration(milliseconds: 650), () {
      if (mounted) setState(() => _showPlayFlash = false);
    });
  }

  double _doubleTapX = 0;

  void _onDoubleTap(DramaItem item) {
    final width = MediaQuery.sizeOf(context).width;
    // Left third: -10s, right third: +10s, centre: like.
    if (_doubleTapX < width / 3) {
      _seekBy(-10);
      return;
    }
    if (_doubleTapX > width * 2 / 3) {
      _seekBy(10);
      return;
    }
    final key = item.slug.isNotEmpty ? item.slug : item.id;
    if (!_lib.isLiked(key)) {
      unawaited(_lib.toggleLike(item));
    }
    setState(() => _showHeartBurst = true);
    _heartTimer?.cancel();
    _heartTimer = Timer(const Duration(milliseconds: 700), () {
      if (mounted) setState(() => _showHeartBurst = false);
    });
  }

  void _seekBy(int deltaSec) {
    if (_durSec <= 0) return;
    final target = (_posSec + deltaSec).clamp(0, _durSec);
    setState(() {
      _posSec = target;
      _seekFlash = deltaSec > 0 ? '+${deltaSec}s' : '${deltaSec}s';
    });
    unawaited(
        _controller?.runJavaScript('if(window.dramaSeek) dramaSeek($target);'));
    _seekFlashTimer?.cancel();
    _seekFlashTimer = Timer(const Duration(milliseconds: 650), () {
      if (mounted) setState(() => _seekFlash = '');
    });
    _pokeControls();
  }

  void _goToIndex(int idx) {
    final total = widget.isFeedMode ? _feed.length : _episodes.length;
    if (idx < 0 || idx >= total || !_pageController.hasClients) return;
    _pokeControls();
    _pageController.animateToPage(
      idx,
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeOutCubic,
    );
  }

  Future<void> _showSpeedSheet() async {
    const speeds = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0];
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: XcomixTheme.background2,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(18, 16, 18, 6),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text('Playback Speed', style: XcomixTheme.titleMedium),
              ),
            ),
            for (final speed in speeds)
              ListTile(
                leading: Icon(
                  speed == _speed
                      ? Icons.check_circle_rounded
                      : Icons.circle_outlined,
                  color: speed == _speed
                      ? XcomixTheme.crimson
                      : XcomixTheme.dimText,
                ),
                title: Text(speed == 1.0 ? 'Normal' : '${speed}x'),
                onTap: () {
                  Navigator.pop(ctx);
                  setState(() => _speed = speed);
                  unawaited(_controller?.runJavaScript(
                      'if(window.dramaSetSpeed) dramaSetSpeed($speed);'));
                  _persistPlayerPrefs();
                  _pokeControls();
                },
              ),
            const SizedBox(height: 10),
          ],
        ),
      ),
    );
  }

  void _cycleSpeed() => unawaited(_showSpeedSheet());

  void _toggleFit() {
    final next = _fit == 'cover' ? 'contain' : 'cover';
    setState(() => _fit = next);
    unawaited(_controller
        ?.runJavaScript('if(window.dramaSetFit) dramaSetFit("$next");'));
    _persistPlayerPrefs();
    _pokeControls();
  }

  void _toggleMute() {
    final next = !_muted;
    setState(() => _muted = next);
    unawaited(_controller
        ?.runJavaScript('if(window.dramaSetMuted) dramaSetMuted($next);'));
    _persistPlayerPrefs();
    _pokeControls();
  }

  void _copyShare(DramaItem item, int ep) {
    unawaited(Clipboard.setData(
      ClipboardData(text: '${item.title} — EP $ep\nWatch on Omvera'),
    ));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Share text copied'),
        duration: Duration(seconds: 2),
      ),
    );
  }

  void _openEpisodesSheet(DramaItem item) {
    if (widget.isFeedMode) {
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => DramaDetailScreen(item: item),
        ),
      );
      return;
    }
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
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.68,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 14, 18, 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Center(
                      child: Container(
                        width: 40,
                        height: 4,
                        margin: const EdgeInsets.only(bottom: 12),
                        decoration: BoxDecoration(
                          color: Colors.white.withOpacity(0.22),
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                    Text(
                      '${item.title} (${_episodes.length} Eps)',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: XcomixTheme.titleMedium,
                    ),
                  ],
                ),
              ),
              Flexible(
                child: GridView.builder(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 5,
                    mainAxisSpacing: 8,
                    crossAxisSpacing: 8,
                    childAspectRatio: 1.45,
                  ),
                  itemCount: _episodes.length,
                  itemBuilder: (_, i) {
                    final ep = _episodes[i];
                    final selected = i == _activeIndex;
                    final key = item.slug.isNotEmpty ? item.slug : item.id;
                    final watched = _lib.isEpisodeWatched(key, ep.ep);
                    return InkWell(
                      onTap: () {
                        Navigator.pop(ctx);
                        if (_pageController.hasClients) {
                          _pageController.jumpToPage(i);
                        }
                      },
                      borderRadius: BorderRadius.circular(10),
                      child: Container(
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: selected
                              ? XcomixTheme.violet.withOpacity(0.25)
                              : watched
                                  ? Colors.white.withOpacity(0.08)
                                  : Colors.white.withOpacity(0.04),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: selected
                                ? XcomixTheme.violet
                                : watched
                                    ? XcomixTheme.violet.withOpacity(0.35)
                                    : XcomixTheme.glassBorder,
                          ),
                        ),
                        child: Text(
                          '${ep.ep}',
                          style: TextStyle(
                            color: selected
                                ? XcomixTheme.violet
                                : watched
                                    ? Colors.white70
                                    : XcomixTheme.text,
                            fontWeight: FontWeight.w800,
                            fontSize: 13,
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _fmt(int sec) {
    final m = sec ~/ 60;
    final s = sec % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final itemCount = widget.isFeedMode ? _feed.length : _episodes.length;
    if (itemCount == 0 && _loading) {
      return const Scaffold(
        backgroundColor: Colors.black,
        body: Center(
          child: CircularProgressIndicator(color: XcomixTheme.violet),
        ),
      );
    }
    if (itemCount == 0) {
      return Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(backgroundColor: Colors.transparent, elevation: 0),
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline,
                  color: XcomixTheme.violet, size: 36),
              const SizedBox(height: 10),
              Text(
                _errorMsg.isNotEmpty ? _errorMsg : 'No episodes available',
                style: const TextStyle(color: Colors.white),
              ),
              const SizedBox(height: 14),
              FilledButton.icon(
                onPressed: () => unawaited(_bootstrapSeries()),
                style: FilledButton.styleFrom(
                  backgroundColor: XcomixTheme.crimson,
                  foregroundColor: Colors.white,
                ),
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('Retry'),
              ),
            ],
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: Colors.black,
      body: PageView.builder(
        controller: _pageController,
        scrollDirection: Axis.vertical,
        itemCount: itemCount,
        onPageChanged: _onPageChanged,
        itemBuilder: (ctx, i) => _buildReelPage(i),
      ),
    );
  }

  Widget _buildReelPage(int index) {
    final item = _itemAt(index);
    if (item == null) return const ColoredBox(color: Colors.black);
    final isActive = index == _activeIndex;
    final epNum = _episodeNumberAt(index);
    final totalEps =
        widget.isFeedMode ? item.episodeCountHint : _episodes.length;
    final key = item.slug.isNotEmpty ? item.slug : item.id;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: isActive ? _togglePlayPause : null,
      onDoubleTapDown: (d) => _doubleTapX = d.globalPosition.dx,
      onDoubleTap: () => _onDoubleTap(item),
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Poster backdrop underneath (prevents black flashes while swiping).
          DramaPosterImage(item: item, cacheWidth: 540),
          Container(color: Colors.black.withOpacity(isActive ? 0.15 : 0.45)),

          // Single active hardware-accelerated video surface.
          if (isActive && _controller != null && !_error)
            WebViewWidget(
              key: ValueKey('reel-wv-$_playerKeyGen'),
              controller: _controller!,
            ),

          // Top gradient for back button / title legibility.
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: 110,
            child: IgnorePointer(
              child: Container(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.black.withOpacity(0.72),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
          ),

          // Bottom gradient for title/synopsis/scrubber legibility.
          Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            height: 250,
            child: IgnorePointer(
              child: Container(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.bottomCenter,
                    end: Alignment.topCenter,
                    colors: [
                      Colors.black.withOpacity(0.90),
                      Colors.black.withOpacity(0.45),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
          ),

          // Loading / buffering indicator on active reel.
          if (isActive && (_loading || _buffering) && !_error)
            const Center(
              child: SizedBox(
                width: 34,
                height: 34,
                child: CircularProgressIndicator(
                  strokeWidth: 2.8,
                  color: XcomixTheme.violet,
                ),
              ),
            ),

          // Play / Pause flash indicator.
          if (isActive && _showPlayFlash && !_error)
            Center(
              child: Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: Colors.black.withOpacity(0.55),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  _paused ? Icons.pause_rounded : Icons.play_arrow_rounded,
                  color: Colors.white,
                  size: 40,
                ),
              ),
            ),

          // Double-tap heart burst.
          if (isActive && _showHeartBurst)
            const Center(
              child: Icon(
                Icons.favorite_rounded,
                color: Color(0xFFE93A5E),
                size: 86,
              ),
            ),

          if (isActive && _seekFlash.isNotEmpty)
            Center(
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                decoration: BoxDecoration(
                  color: Colors.black.withOpacity(0.55),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  _seekFlash,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ),

          // Error overlay with quick Retry.
          if (isActive && _error)
            Center(
              child: Container(
                margin: const EdgeInsets.symmetric(horizontal: 28),
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  color: Colors.black.withOpacity(0.82),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: XcomixTheme.glassBorder),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.wifi_off_rounded,
                        color: XcomixTheme.violet, size: 32),
                    const SizedBox(height: 8),
                    Text(
                      _errorMsg.isNotEmpty
                          ? _errorMsg
                          : 'Could not play episode',
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white, fontSize: 13),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        FilledButton.icon(
                          onPressed: () => unawaited(_loadReelAt(index)),
                          style: FilledButton.styleFrom(
                            backgroundColor: XcomixTheme.crimson,
                            foregroundColor: Colors.white,
                          ),
                          icon: const Icon(Icons.refresh_rounded, size: 18),
                          label: const Text('Retry'),
                        ),
                        if (index + 1 <
                            (widget.isFeedMode
                                ? _feed.length
                                : _episodes.length)) ...[
                          const SizedBox(width: 10),
                          OutlinedButton.icon(
                            onPressed: () => _goToIndex(index + 1),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.white,
                              side: const BorderSide(color: Colors.white38),
                            ),
                            icon: const Icon(Icons.skip_next_rounded, size: 18),
                            label: const Text('Next'),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
            ),

          // Top bar.
          Positioned(
            top: 0,
            left: 6,
            right: 8,
            child: AnimatedOpacity(
                opacity: (!isActive || _controlsVisible || _paused || _error)
                    ? 1
                    : 0,
                duration: const Duration(milliseconds: 260),
                child: IgnorePointer(
                    ignoring:
                        isActive && !_controlsVisible && !_paused && !_error,
                    child: SafeArea(
                      bottom: false,
                      child: Row(
                        children: [
                          IconButton(
                            icon: const Icon(Icons.arrow_back_rounded,
                                color: Colors.white, size: 26),
                            onPressed: () => Navigator.of(context).maybePop(),
                          ),
                          Expanded(
                            child: Text(
                              widget.isFeedMode
                                  ? 'Short Drama Reels'
                                  : item.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 15.5,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                          if (!widget.isFeedMode)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 9, vertical: 4),
                              decoration: BoxDecoration(
                                color: XcomixTheme.violet.withOpacity(0.22),
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(
                                    color: XcomixTheme.violet.withOpacity(0.55)),
                              ),
                              child: Text(
                                totalEps > 0
                                    ? 'EP $epNum / $totalEps'
                                    : 'EP $epNum',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ))),
          ),

          // Right-side Reels vertical action rail.
          Positioned(
            right: 10,
            bottom: 84,
            child: AnimatedOpacity(
                opacity: (!isActive || _controlsVisible || _paused || _error)
                    ? 1
                    : 0,
                duration: const Duration(milliseconds: 260),
                child: IgnorePointer(
                    ignoring:
                        isActive && !_controlsVisible && !_paused && !_error,
                    child: ListenableBuilder(
                      listenable: _lib,
                      builder: (_, __) {
                        final liked = _lib.isLiked(key);
                        final saved = _lib.isBookmarked(key);
                        return Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _railAction(
                              icon: liked
                                  ? Icons.favorite_rounded
                                  : Icons.favorite_border_rounded,
                              color: liked
                                  ? const Color(0xFFE93A5E)
                                  : Colors.white,
                              label: liked ? 'Liked' : 'Like',
                              onTap: () => unawaited(_lib.toggleLike(item)),
                            ),
                            const SizedBox(height: 16),
                            _railAction(
                              icon: saved
                                  ? Icons.bookmark_rounded
                                  : Icons.bookmark_border_rounded,
                              color: saved ? XcomixTheme.violet : Colors.white,
                              label: saved ? 'Saved' : 'Save',
                              onTap: () => unawaited(_lib.toggleBookmark(item)),
                            ),
                            const SizedBox(height: 16),
                            _railAction(
                              icon: Icons.video_library_rounded,
                              label:
                                  totalEps > 0 ? '$totalEps Eps' : 'Episodes',
                              onTap: () => _openEpisodesSheet(item),
                            ),
                            const SizedBox(height: 16),
                            _railAction(
                              icon: Icons.speed_rounded,
                              label:
                                  '${_speed == _speed.roundToDouble() ? _speed.toInt() : _speed}x',
                              onTap: _cycleSpeed,
                            ),
                            const SizedBox(height: 16),
                            _railAction(
                              icon: _fit == 'cover'
                                  ? Icons.fit_screen_rounded
                                  : Icons.fullscreen_rounded,
                              label: _fit == 'cover' ? 'Fill' : 'Fit',
                              onTap: _toggleFit,
                            ),
                            const SizedBox(height: 16),
                            _railAction(
                              icon: _muted
                                  ? Icons.volume_off_rounded
                                  : Icons.volume_up_rounded,
                              label: _muted ? 'Muted' : 'Sound',
                              onTap: _toggleMute,
                            ),
                            const SizedBox(height: 16),
                            _railAction(
                              icon: _autoNext
                                  ? Icons.playlist_play_rounded
                                  : Icons.stop_circle_outlined,
                              color:
                                  _autoNext ? XcomixTheme.violet : Colors.white70,
                              label: _autoNext ? 'Auto' : 'Manual',
                              onTap: () {
                                setState(() => _autoNext = !_autoNext);
                                _persistPlayerPrefs();
                                _pokeControls();
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(_autoNext
                                        ? 'Autoplay next episode on'
                                        : 'Autoplay next episode off'),
                                    duration: const Duration(seconds: 1),
                                  ),
                                );
                              },
                            ),
                            const SizedBox(height: 16),
                            _railAction(
                              icon: Icons.share_rounded,
                              label: 'Share',
                              onTap: () => _copyShare(item, epNum),
                            ),
                          ],
                        );
                      },
                    ))),
          ),

          // Bottom metadata + seek scrubber.
          Positioned(
            left: 14,
            right: 78,
            bottom: 18,
            child: AnimatedOpacity(
                opacity: (!isActive || _controlsVisible || _paused || _error)
                    ? 1
                    : 0,
                duration: const Duration(milliseconds: 260),
                child: IgnorePointer(
                    ignoring:
                        isActive && !_controlsVisible && !_paused && !_error,
                    child: SafeArea(
                      top: false,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          GestureDetector(
                            onTap: () => Navigator.of(context).push(
                              MaterialPageRoute(
                                builder: (_) => DramaDetailScreen(item: item),
                              ),
                            ),
                            child: Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    item.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 16,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                const Icon(Icons.chevron_right_rounded,
                                    color: Colors.white70, size: 18),
                              ],
                            ),
                          ),
                          if (item.tags.isNotEmpty) ...[
                            const SizedBox(height: 6),
                            Wrap(
                              spacing: 6,
                              runSpacing: 4,
                              children: [
                                for (final tag in item.tags.take(3))
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 7, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: Colors.white.withOpacity(0.14),
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: Text(
                                      tag,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 10,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ],
                          if (item.synopsis.isNotEmpty) ...[
                            const SizedBox(height: 6),
                            GestureDetector(
                              onTap: () => setState(
                                  () => _expandSynopsis = !_expandSynopsis),
                              child: Text(
                                item.synopsis,
                                maxLines: _expandSynopsis ? 6 : 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Color(0xFFDCE1F0),
                                  fontSize: 12,
                                  height: 1.35,
                                ),
                              ),
                            ),
                          ],
                          if (isActive) ...[
                            const SizedBox(height: 6),
                            Row(
                              children: [
                                IconButton(
                                  tooltip: 'Previous episode',
                                  visualDensity: VisualDensity.compact,
                                  icon: Icon(
                                    Icons.skip_previous_rounded,
                                    color: index > 0
                                        ? Colors.white
                                        : Colors.white38,
                                  ),
                                  onPressed: index > 0
                                      ? () => _goToIndex(index - 1)
                                      : () => ScaffoldMessenger.of(context)
                                              .showSnackBar(const SnackBar(
                                            content: Text(
                                                'This is the first episode'),
                                            duration: Duration(seconds: 1),
                                          )),
                                ),
                                IconButton(
                                  tooltip: _paused ? 'Play' : 'Pause',
                                  visualDensity: VisualDensity.compact,
                                  icon: Icon(
                                    _paused
                                        ? Icons.play_arrow_rounded
                                        : Icons.pause_rounded,
                                    color: Colors.white,
                                  ),
                                  onPressed: _togglePlayPause,
                                ),
                                IconButton(
                                  tooltip: 'Next episode',
                                  visualDensity: VisualDensity.compact,
                                  icon: Icon(
                                    Icons.skip_next_rounded,
                                    color: index + 1 <
                                            (widget.isFeedMode
                                                ? _feed.length
                                                : _episodes.length)
                                        ? Colors.white
                                        : Colors.white38,
                                  ),
                                  onPressed: index + 1 <
                                          (widget.isFeedMode
                                              ? _feed.length
                                              : _episodes.length)
                                      ? () => _goToIndex(index + 1)
                                      : () => ScaffoldMessenger.of(context)
                                              .showSnackBar(const SnackBar(
                                            content: Text(
                                                'This is the last episode'),
                                            duration: Duration(seconds: 1),
                                          )),
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  _autoNext ? 'Autoplay on' : 'Autoplay off',
                                  style: const TextStyle(
                                    color: Colors.white70,
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ],
                            ),
                          ],
                          if (isActive && _durSec > 0) ...[
                            const SizedBox(height: 8),
                            Row(
                              children: [
                                Text(
                                  _fmt(_posSec),
                                  style: const TextStyle(
                                      color: Colors.white70, fontSize: 10.5),
                                ),
                                Expanded(
                                  child: SliderTheme(
                                    data: SliderTheme.of(context).copyWith(
                                      trackHeight: 2.5,
                                      thumbShape: const RoundSliderThumbShape(
                                          enabledThumbRadius: 5.5),
                                      overlayShape:
                                          const RoundSliderOverlayShape(
                                              overlayRadius: 12),
                                      activeTrackColor: XcomixTheme.crimson,
                                      inactiveTrackColor: Colors.white24,
                                      thumbColor: XcomixTheme.crimson,
                                    ),
                                    child: Slider(
                                      min: 0,
                                      max: _durSec.toDouble(),
                                      value:
                                          _posSec.clamp(0, _durSec).toDouble(),
                                      onChangeStart: (_) {
                                        _scrubbing = true;
                                        _pokeControls();
                                      },
                                      onChanged: (v) =>
                                          setState(() => _posSec = v.round()),
                                      onChangeEnd: (v) {
                                        _scrubbing = false;
                                        final target = v.round();
                                        setState(() => _posSec = target);
                                        unawaited(_controller?.runJavaScript(
                                            'if(window.dramaSeek) dramaSeek($target);'));
                                        _pokeControls();
                                      },
                                    ),
                                  ),
                                ),
                                Text(
                                  _fmt(_durSec),
                                  style: const TextStyle(
                                      color: Colors.white70, fontSize: 10.5),
                                ),
                              ],
                            ),
                          ] else
                            const SizedBox(height: 8),
                          if (totalEps > 1 &&
                              index + 1 <
                                  (widget.isFeedMode
                                      ? _feed.length
                                      : _episodes.length))
                            const Text(
                              'Swipe up for next',
                              style: TextStyle(
                                color: Colors.white54,
                                fontSize: 10.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                        ],
                      ),
                    ))),
          ),
        ],
      ),
    );
  }

  Widget _railAction({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    Color color = Colors.white,
  }) {
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: Colors.black.withOpacity(0.38),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, color: color, size: 22),
          ),
          const SizedBox(height: 3),
          Text(
            label,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 10,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

/// Clean ad-blocked inline WebView player used when a drama from one of the
/// 59 NartoDrama platforms does not yet have a direct DramaBox MP4 or
/// ChartDrama HLS stream match.
class DramaWebFallbackScreen extends StatefulWidget {
  final DramaItem item;
  const DramaWebFallbackScreen({super.key, required this.item});

  @override
  State<DramaWebFallbackScreen> createState() => _DramaWebFallbackScreenState();
}

class _DramaWebFallbackScreenState extends State<DramaWebFallbackScreen> {
  static const List<String> _blockedHosts = [
    'bancadeltempoidea.org',
    'dv5vwlgir0hsc.cloudfront.net',
    'doubleclick.net',
    'googlesyndication.com',
    'googletagmanager.com',
    'google-analytics.com',
    'popads.net',
    'popcash.net',
    'exoclick.com',
    'propellerads.com',
    'adsterra.com',
    'effectivegatecpm.com',
    'highperformanceformat.com',
    'profitableratecpm.com',
    'monetag.com',
    'hilltopads.net',
    'trafficjunky.net',
    'juicyads.com',
    'clickadu.com',
    'acscdn.com',
  ];

  late final WebViewController _ctrl;
  bool _loading = true;
  bool _canBack = false;
  bool _loadError = false;

  bool _isBlocked(String rawUrl) {
    final uri = Uri.tryParse(rawUrl);
    if (uri == null) return false;
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') return true;
    final host = uri.host.toLowerCase();
    for (final bad in _blockedHosts) {
      if (host == bad || host.endsWith('.$bad')) return true;
    }
    return false;
  }

  String _cleanupJs() => '''
(function(){
  try {
    if (!document.cookie.includes('nd_ck=')) {
      document.cookie = '${DramaApi.nartoCookieHeader};path=/;max-age=7200;samesite=Lax';
    }
    window.open = function(){ return null; };
    window.alert = function(){};
    window.confirm = function(){ return false; };
    var kill = function(){
      var sel = 'iframe[src*="ad"],iframe[src*="banner"],iframe[src*="pop"],'
        + '.nd-ad,.ad-banner,.adsbox,[id*="ad-"],[class*="popunder"]';
      document.querySelectorAll(sel).forEach(function(el){ el.remove(); });
    };
    kill();
    setInterval(kill, 1500);
  } catch (_) {}
})();
''';

  @override
  @override
  void dispose() {
    unawaited(WakelockPlus.disable().catchError((_) {}));
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    unawaited(WakelockPlus.enable().catchError((_) {}));
    unawaited(DramaLibrary.instance.ensureLoaded());
    unawaited(DramaLibrary.instance.recordWatch(widget.item, episode: 1));
    final initialUrl = widget.item.webWatchUrl.trim();
    _ctrl = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(Colors.black)
      ..setUserAgent(_kReelUserAgent)
      ..setNavigationDelegate(NavigationDelegate(
        onNavigationRequest: (req) {
          if (_isBlocked(req.url)) return NavigationDecision.prevent;
          return NavigationDecision.navigate;
        },
        onWebResourceError: (err) {
          if (err.isForMainFrame == true && mounted) {
            setState(() {
              _loading = false;
              _loadError = true;
            });
          }
        },
        onPageStarted: (_) {
          if (mounted) {
            setState(() {
              _loading = true;
              _loadError = false;
            });
          }
          unawaited(_ctrl.runJavaScript(_cleanupJs()).catchError((_) {}));
        },
        onPageFinished: (_) async {
          unawaited(_ctrl.runJavaScript(_cleanupJs()).catchError((_) {}));
          final canBack = await _ctrl.canGoBack();
          if (mounted) {
            setState(() {
              _loading = false;
              _canBack = canBack;
            });
          }
        },
      ));
    final platform = _ctrl.platform;
    if (platform is AndroidWebViewController) {
      unawaited(platform
          .setMediaPlaybackRequiresUserGesture(false)
          .catchError((_) {}));
    }
    if (initialUrl.isNotEmpty) {
      unawaited(_ctrl.loadRequest(
        Uri.parse(initialUrl),
        headers: {'Cookie': DramaApi.nartoCookieHeader},
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        elevation: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              widget.item.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
            ),
          ],
        ),
        actions: [
          if (_canBack)
            IconButton(
              icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 18),
              onPressed: () => unawaited(_ctrl.goBack()),
            ),
          IconButton(
            icon: const Icon(Icons.refresh_rounded),
            onPressed: () => unawaited(_ctrl.reload()),
          ),
        ],
      ),
      body: Stack(
        children: [
          WebViewWidget(controller: _ctrl),
          if (_loading)
            const LinearProgressIndicator(
              color: XcomixTheme.crimson,
              backgroundColor: Colors.transparent,
              minHeight: 2.5,
            ),
          if (_loadError)
            ColoredBox(
              color: Colors.black,
              child: DramaEmptyState(
                icon: Icons.wifi_off_rounded,
                title: 'Could not load this drama',
                message: 'Check your connection and try again.',
                actionLabel: 'Retry',
                onAction: () {
                  setState(() => _loadError = false);
                  unawaited(_ctrl.reload());
                },
              ),
            ),
        ],
      ),
    );
  }
}
