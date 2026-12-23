// Shared custom player controls & native-control stripper for both Anime
// embed servers and Movies/TV players.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'theme.dart';

/// JavaScript injected into embedded WebView players (Anime embed mirrors and
/// Movies/TV servers). It:
/// 1. Strips the native HTML5 `<video controls>` attribute and hides browser
///    media control pseudo-elements via CSS (plus keeps removing `controls`
///    when SPA players re-render).
/// 2. Hides common third-party player control bar chrome inside the same frame
///    without ever hiding the `<video>` element or interrupting playback.
/// 3. Binds to the largest `<video>` element and reports playback state to
///    Flutter via the `XcomixPlayer` JavaScriptChannel.
/// 4. Exposes `window.__xcomixCmd(cmd, arg)` so XCOMIX's native Flutter HUD
///    drives play/pause, seek, mute, playback speed, and video fit directly.
///
/// Cross-origin iframes remain protected by browser same-origin policy; when
/// no `<video>` element is accessible in the top frame, the Flutter overlay
/// automatically stays non-blocking so the user can still interact normally.
const String kStripNativePlayerControlsJs = r'''
(function(){
  if (window.__xcomixBridgeInstalled) {
    if (window.__xcomixScanVideos) window.__xcomixScanVideos();
    return;
  }
  window.__xcomixBridgeInstalled = true;

  function notify(msg){
    try {
      if (window.XcomixPlayer && window.XcomixPlayer.postMessage) {
        window.XcomixPlayer.postMessage(String(msg));
      }
    } catch (e) { debugPrint('ignored error: $e'); }
  }

  function injectCss(){
    if (document.getElementById('xcomix-strip-native-css')) return;
    var style = document.createElement('style');
    style.id = 'xcomix-strip-native-css';
    style.textContent = [
      'video::-webkit-media-controls,',
      'video::-webkit-media-controls-enclosure,',
      'video::-webkit-media-controls-panel,',
      'video::-webkit-media-controls-play-button,',
      'video::-webkit-media-controls-start-playback-button,',
      'video::-webkit-media-controls-timeline,',
      'video::-webkit-media-controls-current-time-display,',
      'video::-webkit-media-controls-time-remaining-display,',
      'video::-webkit-media-controls-mute-button,',
      'video::-webkit-media-controls-volume-slider,',
      'video::-webkit-media-controls-fullscreen-button,',
      'video::-webkit-media-controls-overflow-button,',
      '.jw-controls, .jw-controlbar, .jw-display, .jw-title,',
      '.vjs-control-bar, .vjs-big-play-button, .vjs-loading-spinner,',
      '.plyr__controls, .plyr__control--overlaid,',
      '.art-bottom, .art-controls, .art-state,',
      '.dplayer-controller, .dplayer-controller-mask, .dplayer-play-icon,',
      '.shaka-controls-container, .shaka-bottom-controls, .shaka-spinner-container,',
      '.fp-controls, .fp-ui > .fp-play, .fp-header,',
      '.clappr-controls, [data-player] .media-control',
      '{ display:none !important; opacity:0 !important; pointer-events:none !important; visibility:hidden !important; }',
      'video { -webkit-tap-highlight-color:transparent !important; }'
    ].join('\n');
    (document.head || document.documentElement).appendChild(style);
  }

  var activeVideo = null;
  var lastPosSent = -1;
  var lastDurSent = -1;
  var lastStateSent = '';
  var lastMutedSent = -1;
  var reportedFound = false;

  function findBestVideo(){
    var list = Array.prototype.slice.call(document.querySelectorAll('video'));
    if (!list.length) return null;
    var best = null;
    var bestArea = -1;
    for (var i = 0; i < list.length; i++){
      var v = list[i];
      var r = v.getBoundingClientRect ? v.getBoundingClientRect() : {width:0,height:0};
      var area = Math.max(0, r.width * r.height);
      if (v.currentSrc || v.src) area += 50000;
      if (!v.paused) area += 100000;
      if (area >= bestArea){ bestArea = area; best = v; }
    }
    return best;
  }

  function stripControls(v){
    try {
      v.controls = false;
      v.removeAttribute('controls');
      v.setAttribute('playsinline', '');
      v.setAttribute('webkit-playsinline', '');
    } catch (e) { debugPrint('ignored error: $e'); }
  }

  function emitSnapshot(v, force){
    if (!v) return;
    var st = v.paused ? 'paused' : 'playing';
    if (force || st !== lastStateSent){
      lastStateSent = st;
      notify('state:' + st);
    }
    var m = v.muted ? 1 : 0;
    if (force || m !== lastMutedSent){
      lastMutedSent = m;
      notify('muted:' + m);
    }
    if (isFinite(v.duration) && v.duration > 0){
      var d = Math.floor(v.duration);
      if (force || d !== lastDurSent){
        lastDurSent = d;
        notify('dur:' + d);
      }
    }
    if (isFinite(v.currentTime) && v.currentTime >= 0){
      var p = Math.floor(v.currentTime);
      if (force || p !== lastPosSent){
        lastPosSent = p;
        notify('pos:' + p);
      }
    }
  }

  function bindVideo(v){
    if (!v) return;
    stripControls(v);
    if (v.__xcomixBound) return;
    v.__xcomixBound = true;
    ['loadedmetadata','durationchange','play','playing','pause','volumechange','timeupdate'].forEach(function(ev){
      v.addEventListener(ev, function(){
        stripControls(v);
        if (v === activeVideo) emitSnapshot(v, ev === 'loadedmetadata' || ev === 'durationchange');
      }, { passive: true });
    });
    v.addEventListener('ended', function(){
      if (v === activeVideo){
        lastStateSent = 'paused';
        notify('state:paused');
        notify('ended');
      }
    }, { passive: true });
  }

  function scan(){
    injectCss();
    var all = document.querySelectorAll('video');
    for (var i = 0; i < all.length; i++) stripControls(all[i]);
    var best = findBestVideo();
    if (!best) return;
    if (best !== activeVideo){
      activeVideo = best;
      lastPosSent = -1;
      lastDurSent = -1;
      lastStateSent = '';
      lastMutedSent = -1;
      bindVideo(best);
      if (!reportedFound){
        reportedFound = true;
        notify('video_found:1');
      }
      emitSnapshot(best, true);
    } else {
      bindVideo(best);
      if (!reportedFound){
        reportedFound = true;
        notify('video_found:1');
      }
      emitSnapshot(best, false);
    }
  }

  window.__xcomixScanVideos = scan;

  window.__xcomixCmd = function(cmd, arg){
    scan();
    var v = activeVideo || findBestVideo();
    if (!v) return false;
    try {
      switch (cmd) {
        case 'play':
          v.play().catch(function(){});
          break;
        case 'pause':
          v.pause();
          break;
        case 'toggle':
          if (v.paused) v.play().catch(function(){});
          else v.pause();
          break;
        case 'seek':
          var target = Math.max(0, Number(arg) || 0);
          if (isFinite(v.duration) && v.duration > 0){
            target = Math.min(v.duration, target);
          }
          v.currentTime = target;
          break;
        case 'seekBy':
          var delta = Number(arg) || 0;
          var next = Math.max(0, (v.currentTime || 0) + delta);
          if (isFinite(v.duration) && v.duration > 0){
            next = Math.min(v.duration, next);
          }
          v.currentTime = next;
          break;
        case 'mute':
          v.muted = (arg === true || arg === 1 || arg === '1');
          break;
        case 'toggleMute':
          v.muted = !v.muted;
          break;
        case 'speed':
          v.playbackRate = Math.max(0.25, Math.min(3.0, Number(arg) || 1.0));
          break;
        case 'fit':
          v.style.objectFit = (arg === 'cover' || arg === 'fill') ? arg : 'contain';
          break;
      }
      emitSnapshot(v, true);
      return true;
    } catch (_) {
      return false;
    }
  };

  scan();
  try {
    var obs = new MutationObserver(function(){ scan(); });
    obs.observe(document.documentElement, { childList: true, subtree: true });
  } catch (e) { debugPrint('ignored error: $e'); }
  setInterval(scan, 1000);
})();
''';

/// Parsed state update from [kStripNativePlayerControlsJs].
class EmbedBridgeState {
  final bool hasVideo;
  final bool isPlaying;
  final int positionSec;
  final int durationSec;
  final bool muted;

  const EmbedBridgeState({
    this.hasVideo = false,
    this.isPlaying = false,
    this.positionSec = 0,
    this.durationSec = 0,
    this.muted = false,
  });

  EmbedBridgeState copyWith({
    bool? hasVideo,
    bool? isPlaying,
    int? positionSec,
    int? durationSec,
    bool? muted,
  }) =>
      EmbedBridgeState(
        hasVideo: hasVideo ?? this.hasVideo,
        isPlaying: isPlaying ?? this.isPlaying,
        positionSec: positionSec ?? this.positionSec,
        durationSec: durationSec ?? this.durationSec,
        muted: muted ?? this.muted,
      );

  static EmbedBridgeState applyMessage(EmbedBridgeState prev, String msg) {
    if (msg == 'video_found:1') {
      return prev.copyWith(hasVideo: true);
    }
    if (msg == 'state:playing') {
      return prev.copyWith(hasVideo: true, isPlaying: true);
    }
    if (msg == 'state:paused' || msg == 'ended') {
      return prev.copyWith(hasVideo: true, isPlaying: false);
    }
    if (msg.startsWith('pos:')) {
      final p = int.tryParse(msg.substring(4));
      if (p != null && p >= 0) {
        return prev.copyWith(hasVideo: true, positionSec: p);
      }
    }
    if (msg.startsWith('dur:')) {
      final d = int.tryParse(msg.substring(4));
      if (d != null && d > 0) {
        return prev.copyWith(hasVideo: true, durationSec: d);
      }
    }
    if (msg.startsWith('muted:')) {
      return prev.copyWith(hasVideo: true, muted: msg.substring(6) == '1');
    }
    return prev;
  }
}

String formatPlayerTime(int totalSeconds) {
  final safe = totalSeconds < 0 ? 0 : totalSeconds;
  final h = safe ~/ 3600;
  final m = (safe % 3600) ~/ 60;
  final s = safe % 60;
  final mm = m.toString().padLeft(2, '0');
  final ss = s.toString().padLeft(2, '0');
  if (h > 0) return '$h:$mm:$ss';
  return '$mm:$ss';
}

/// Unified custom XCOMIX player controls overlay for both Anime and Movies/TV.
///
/// - When [hasVideoBridge] is true (direct `<video>` controlled via
///   [kStripNativePlayerControlsJs]), this overlay renders full custom playback
///   controls (tap to toggle, double-tap ±10s with animated pill, play/pause,
///   scrub bar, mute, speed, fit, lock, prev/next, servers, fullscreen).
/// - When [hasVideoBridge] is false (cross-origin iframe player where browser
///   security prevents touching the inner `<video>`), the center video area
///   remains completely touchable while providing sleek floating top/bottom
///   XCOMIX controls (back, title, prev/next, server picker, settings,
///   reload, fullscreen, lock/hide).
class XcomixPlayerOverlay extends StatefulWidget {
  final String title;
  final String subtitle;
  final bool fullscreen;
  final bool hasVideoBridge;
  final bool isPlaying;
  final int positionSec;
  final int durationSec;
  final bool muted;
  final double playbackSpeed;
  final String videoFit;
  final bool canPrev;
  final bool canNext;
  final String? audioBadge;

  final VoidCallback? onTogglePlay;
  final ValueChanged<int>? onSeek;
  final ValueChanged<int>? onSeekBy;
  final VoidCallback? onToggleMute;
  final ValueChanged<double>? onSpeedChanged;
  final ValueChanged<String>? onFitChanged;
  final VoidCallback? onPrev;
  final VoidCallback? onNext;
  final VoidCallback? onPickServer;
  final VoidCallback? onPickEpisodes;
  final VoidCallback? onCycleAudio;
  final VoidCallback? onReload;
  final VoidCallback? onOpenSettings;
  final VoidCallback? onToggleFullscreen;
  final VoidCallback? onDisableCustomHud;

  const XcomixPlayerOverlay({
    super.key,
    required this.title,
    this.subtitle = '',
    this.fullscreen = false,
    this.hasVideoBridge = false,
    this.isPlaying = false,
    this.positionSec = 0,
    this.durationSec = 0,
    this.muted = false,
    this.playbackSpeed = 1.0,
    this.videoFit = 'contain',
    this.canPrev = false,
    this.canNext = false,
    this.audioBadge,
    this.onTogglePlay,
    this.onSeek,
    this.onSeekBy,
    this.onToggleMute,
    this.onSpeedChanged,
    this.onFitChanged,
    this.onPrev,
    this.onNext,
    this.onPickServer,
    this.onPickEpisodes,
    this.onCycleAudio,
    this.onReload,
    this.onOpenSettings,
    this.onToggleFullscreen,
    this.onDisableCustomHud,
  });

  @override
  State<XcomixPlayerOverlay> createState() => _XcomixPlayerOverlayState();
}

class _XcomixPlayerOverlayState extends State<XcomixPlayerOverlay> {
  bool _visible = true;
  bool _locked = false;
  double? _dragSec;
  Timer? _hideTimer;
  Timer? _toastTimer;
  String? _seekToast;
  bool _toastRight = false;

  static const _speeds = <double>[0.5, 0.75, 1.0, 1.25, 1.5, 2.0];
  static const _fits = <String>['contain', 'cover', 'fill'];

  @override
  void initState() {
    super.initState();
    _scheduleAutoHide();
  }

  @override
  void didUpdateWidget(covariant XcomixPlayerOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isPlaying != widget.isPlaying ||
        oldWidget.fullscreen != widget.fullscreen ||
        oldWidget.hasVideoBridge != widget.hasVideoBridge) {
      if (widget.isPlaying) {
        _scheduleAutoHide();
      } else {
        _hideTimer?.cancel();
      }
    }
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _toastTimer?.cancel();
    super.dispose();
  }

  void _scheduleAutoHide() {
    _hideTimer?.cancel();
    if (_locked || _dragSec != null) return;
    final shouldHide = widget.hasVideoBridge
        ? widget.isPlaying
        : widget.fullscreen;
    if (!shouldHide) return;
    final delay = widget.hasVideoBridge
        ? const Duration(seconds: 4)
        : const Duration(seconds: 3);
    _hideTimer = Timer(delay, () {
      if (mounted && !_locked && _dragSec == null) {
        setState(() => _visible = false);
      }
    });
  }

  void _toggleVisible() {
    if (_locked) return;
    setState(() => _visible = !_visible);
    if (_visible) _scheduleAutoHide();
  }

  void _flashSeek(int delta) {
    widget.onSeekBy?.call(delta);
    _toastTimer?.cancel();
    setState(() {
      _seekToast = delta > 0 ? '+${delta}s' : '${delta}s';
      _toastRight = delta > 0;
    });
    _toastTimer = Timer(const Duration(milliseconds: 650), () {
      if (mounted) setState(() => _seekToast = null);
    });
    _scheduleAutoHide();
  }

  void _cycleSpeed() {
    final idx = _speeds.indexWhere((s) => (s - widget.playbackSpeed).abs() < 0.02);
    final next = _speeds[(idx + 1) % _speeds.length];
    widget.onSpeedChanged?.call(next);
    _scheduleAutoHide();
  }

  void _cycleFit() {
    final idx = _fits.indexOf(widget.videoFit);
    final next = _fits[(idx + 1) % _fits.length];
    widget.onFitChanged?.call(next);
    _scheduleAutoHide();
  }

  String _fitLabel(String fit) => switch (fit) {
        'cover' => 'Zoom',
        'fill' => 'Fill',
        _ => 'Fit',
      };

  @override
  Widget build(BuildContext context) {
    final bridge = widget.hasVideoBridge;

    // Cross-origin / third-party custom players: keep inline mode 100% clean
    // and unobstructed (zero overlapping bars!). In fullscreen, show only a
    // tiny auto-hiding corner pill clear of the player's own controls.
    if (!bridge) {
      if (!widget.fullscreen) return const SizedBox.shrink();
      return _fullscreenEdgePill();
    }

    // Locked state: absorb accidental touches, show compact Unlock pill.
    if (_locked) {
      return Stack(
        fit: StackFit.expand,
        children: [
          const AbsorbPointer(child: SizedBox.expand()),
          Positioned(
            left: 12,
            top: widget.fullscreen ? 14 : 10,
            child: SafeArea(
              bottom: false,
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  onTap: () {
                    setState(() {
                      _locked = false;
                      _visible = true;
                    });
                    _scheduleAutoHide();
                  },
                  borderRadius: BorderRadius.circular(999),
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                    decoration: BoxDecoration(
                      color: const Color(0xCC070812),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                          color: XcomixTheme.violet.withOpacity(0.65)),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.lock_open_rounded,
                            size: 15, color: XcomixTheme.violet),
                        SizedBox(width: 6),
                        Text(
                          'Unlock',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    }

    final dur = widget.durationSec;
    final pos = (_dragSec ?? widget.positionSec.toDouble())
        .clamp(0.0, dur > 0 ? dur.toDouble() : 0.0);

    return Stack(
      fit: StackFit.expand,
      children: [
        // When we have direct <video> control, own tap + double-tap seek across
        // the frame so users get our full custom XCOMIX player gesture UX.
        if (bridge)
          LayoutBuilder(
            builder: (context, constraints) => GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: _toggleVisible,
              onDoubleTapDown: (d) {
                final rel = d.localPosition.dx /
                    (constraints.maxWidth <= 0 ? 1 : constraints.maxWidth);
                if (rel < 0.40) {
                  _flashSeek(-10);
                } else if (rel > 0.60) {
                  _flashSeek(10);
                } else {
                  widget.onTogglePlay?.call();
                  _scheduleAutoHide();
                }
              },
              onDoubleTap: () {},
              child: const SizedBox.expand(),
            ),
          ),

        // Double-tap seek animated pill toast
        if (_seekToast != null)
          Align(
            alignment:
                _toastRight ? const Alignment(0.55, 0) : const Alignment(-0.55, 0),
            child: IgnorePointer(
              child: TweenAnimationBuilder<double>(
                key: ValueKey('seek-toast-$_seekToast-$_toastRight'),
                tween: Tween(begin: 0.8, end: 1.0),
                duration: const Duration(milliseconds: 160),
                curve: Curves.easeOutBack,
                builder: (_, scale, child) =>
                    Transform.scale(scale: scale, child: child),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                  decoration: BoxDecoration(
                    color: const Color(0xCC070812),
                    borderRadius: BorderRadius.circular(999),
                    border:
                        Border.all(color: XcomixTheme.violet.withOpacity(0.75)),
                    boxShadow: [
                      BoxShadow(
                        color: XcomixTheme.violet.withOpacity(0.35),
                        blurRadius: 14,
                      ),
                    ],
                  ),
                  child: Text(
                    _seekToast!,
                    style: const TextStyle(
                      color: XcomixTheme.violet,
                      fontSize: 13,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ),
              ),
            ),
          ),

        // Full custom XCOMIX controls (only mounted when bridged to <video>)
        if (_visible)
          AnimatedOpacity(
            opacity: _visible ? 1.0 : 0.0,
            duration: const Duration(milliseconds: 200),
            child: DecoratedBox(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Color(0xC8070812),
                    Color(0x30070812),
                    Color(0xD8070812),
                  ],
                  stops: [0.0, 0.45, 1.0],
                ),
              ),
              child: SafeArea(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    _topBar(),
                    _centerTransport(),
                    _bottomBar(pos: pos, dur: dur),
                  ],
                ),
              ),
            ),
          ),

        // Compact restore pill when user hides controls.
        if (!_visible)
          Positioned(
            right: 10,
            top: widget.fullscreen ? 12 : 8,
            child: SafeArea(
              bottom: false,
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  onTap: () {
                    setState(() => _visible = true);
                    _scheduleAutoHide();
                  },
                  borderRadius: BorderRadius.circular(999),
                  child: Container(
                    padding: const EdgeInsets.all(7),
                    decoration: BoxDecoration(
                      color: Colors.black.withOpacity(0.55),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: Colors.white.withOpacity(0.22),
                      ),
                    ),
                    child: const Icon(Icons.tune_rounded,
                        color: Colors.white, size: 17),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _topBar() {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        widget.fullscreen ? 8 : 6,
        widget.fullscreen ? 4 : 2,
        6,
        4,
      ),
      child: Row(
        children: [
          if (widget.fullscreen && widget.onToggleFullscreen != null)
            IconButton(
              tooltip: 'Exit fullscreen',
              icon: const Icon(Icons.arrow_back_rounded,
                  color: Colors.white, size: 22),
              visualDensity: VisualDensity.compact,
              onPressed: widget.onToggleFullscreen,
            ),
          if (widget.fullscreen || widget.subtitle.isNotEmpty)
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (widget.fullscreen)
                    Text(
                      widget.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  if (widget.subtitle.isNotEmpty)
                    Text(
                      widget.subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: XcomixTheme.violet,
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                ],
              ),
            )
          else
            const Spacer(),
          if (widget.audioBadge != null && widget.onCycleAudio != null)
            _pillBtn(
              label: widget.audioBadge!.toUpperCase(),
              color: XcomixTheme.violet,
              onTap: () {
                widget.onCycleAudio!();
                _scheduleAutoHide();
              },
            ),
          if (widget.onDisableCustomHud != null) ...[
            const SizedBox(width: 6),
            _pillBtn(
              label: 'Native',
              color: Colors.white70,
              onTap: widget.onDisableCustomHud!,
            ),
          ],
          if (widget.onPickEpisodes != null && widget.fullscreen)
            IconButton(
              tooltip: 'Episodes',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.playlist_play_rounded,
                  color: Colors.white, size: 22),
              onPressed: () {
                widget.onPickEpisodes!();
                _scheduleAutoHide();
              },
            ),
          if (widget.onPickServer != null)
            IconButton(
              tooltip: 'Switch server',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.dns_outlined,
                  color: Colors.white, size: 19),
              onPressed: () {
                widget.onPickServer!();
                _scheduleAutoHide();
              },
            ),
          if (widget.onOpenSettings != null)
            IconButton(
              tooltip: 'Settings',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.tune_rounded,
                  color: Colors.white, size: 19),
              onPressed: () {
                widget.onOpenSettings!();
                _scheduleAutoHide();
              },
            ),
          IconButton(
            tooltip: 'Lock screen',
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.lock_outline_rounded,
                color: Colors.white, size: 19),
            onPressed: () {
              _hideTimer?.cancel();
              setState(() => _locked = true);
            },
          ),
          IconButton(
            tooltip: 'Hide controls',
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.visibility_off_outlined,
                color: Colors.white, size: 18),
            onPressed: () => setState(() => _visible = false),
          ),
        ],
      ),
    );
  }

  Widget _centerTransport() {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (widget.canPrev && widget.onPrev != null)
          _circleBtn(
            icon: Icons.skip_previous_rounded,
            size: 38,
            onTap: () {
              widget.onPrev!();
              _scheduleAutoHide();
            },
          ),
        if (widget.canPrev && widget.onPrev != null) const SizedBox(width: 14),
        _circleBtn(
          icon: Icons.replay_10_rounded,
          size: 44,
          onTap: () => _flashSeek(-10),
        ),
        const SizedBox(width: 22),
        Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: () {
              widget.onTogglePlay?.call();
              _scheduleAutoHide();
            },
            customBorder: const CircleBorder(),
            child: Container(
              width: 58,
              height: 58,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: XcomixTheme.violet.withOpacity(0.92),
                boxShadow: [
                  BoxShadow(
                    color: XcomixTheme.violet.withOpacity(0.42),
                    blurRadius: 18,
                  ),
                ],
              ),
              child: Icon(
                widget.isPlaying
                    ? Icons.pause_rounded
                    : Icons.play_arrow_rounded,
                color: const Color(0xFF0B0D1A),
                size: 34,
              ),
            ),
          ),
        ),
        const SizedBox(width: 22),
        _circleBtn(
          icon: Icons.forward_10_rounded,
          size: 44,
          onTap: () => _flashSeek(10),
        ),
        if (widget.canNext && widget.onNext != null) const SizedBox(width: 14),
        if (widget.canNext && widget.onNext != null)
          _circleBtn(
            icon: Icons.skip_next_rounded,
            size: 38,
            onTap: () {
              widget.onNext!();
              _scheduleAutoHide();
            },
          ),
      ],
    );
  }

  Widget _bottomBar({required double pos, required int dur}) {
    final speedText = widget.playbackSpeed == widget.playbackSpeed.roundToDouble()
        ? '${widget.playbackSpeed.toInt()}x'
        : '${widget.playbackSpeed}x';
    return Padding(
      padding: EdgeInsets.fromLTRB(
        widget.fullscreen ? 14 : 10,
        0,
        widget.fullscreen ? 10 : 6,
        widget.fullscreen ? 8 : 4,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (dur > 0)
            SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 3.5,
                thumbShape:
                    const RoundSliderThumbShape(enabledThumbRadius: 6.5),
                overlayShape:
                    const RoundSliderOverlayShape(overlayRadius: 12),
                activeTrackColor: XcomixTheme.violet,
                inactiveTrackColor: Colors.white.withOpacity(0.24),
                thumbColor: XcomixTheme.violet,
                overlayColor: XcomixTheme.violet.withOpacity(0.25),
              ),
              child: Slider(
                value: pos.clamp(0.0, dur.toDouble()),
                min: 0,
                max: dur.toDouble(),
                onChangeStart: (v) {
                  _hideTimer?.cancel();
                  setState(() => _dragSec = v);
                },
                onChanged: (v) => setState(() => _dragSec = v),
                onChangeEnd: (v) {
                  setState(() => _dragSec = null);
                  widget.onSeek?.call(v.round());
                  _scheduleAutoHide();
                },
              ),
            ),
          Row(
            children: [
              Text(
                dur > 0
                    ? '${formatPlayerTime(pos.round())} / ${formatPlayerTime(dur)}'
                    : formatPlayerTime(pos.round()),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const Spacer(),
              if (widget.onToggleMute != null)
                IconButton(
                  tooltip: widget.muted ? 'Unmute' : 'Mute',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(
                    widget.muted
                        ? Icons.volume_off_rounded
                        : Icons.volume_up_rounded,
                    color: Colors.white,
                    size: 19,
                  ),
                  onPressed: () {
                    widget.onToggleMute!();
                    _scheduleAutoHide();
                  },
                ),
              if (widget.onSpeedChanged != null)
                _pillBtn(label: speedText, onTap: _cycleSpeed),
              const SizedBox(width: 6),
              if (widget.onFitChanged != null)
                _pillBtn(label: _fitLabel(widget.videoFit), onTap: _cycleFit),
              if (widget.onToggleFullscreen != null)
                IconButton(
                  tooltip: widget.fullscreen ? 'Exit fullscreen' : 'Fullscreen',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(
                    widget.fullscreen
                        ? Icons.fullscreen_exit_rounded
                        : Icons.fullscreen_rounded,
                    color: Colors.white,
                    size: 22,
                  ),
                  onPressed: widget.onToggleFullscreen,
                ),
            ],
          ),
        ],
      ),
    );
  }

  /// Compact auto-hiding corner pill for fullscreen cross-origin iframe
  /// embeds so the embedded player's own controls are never overlapped.
  Widget _fullscreenEdgePill() {
    return Stack(
      children: [
        Positioned(
          left: 12,
          top: 10,
          child: SafeArea(
            bottom: false,
            child: _visible
                ? Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                    decoration: BoxDecoration(
                      color: const Color(0xBA070812),
                      borderRadius: BorderRadius.circular(999),
                      border:
                          Border.all(color: Colors.white.withOpacity(0.18)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (widget.onToggleFullscreen != null)
                          IconButton(
                            tooltip: 'Exit fullscreen',
                            visualDensity: VisualDensity.compact,
                            constraints: const BoxConstraints(
                                minWidth: 34, minHeight: 34),
                            padding: EdgeInsets.zero,
                            icon: const Icon(Icons.arrow_back_rounded,
                                color: Colors.white, size: 19),
                            onPressed: widget.onToggleFullscreen,
                          ),
                        if (widget.onPickServer != null)
                          IconButton(
                            tooltip: 'Switch server',
                            visualDensity: VisualDensity.compact,
                            constraints: const BoxConstraints(
                                minWidth: 34, minHeight: 34),
                            padding: EdgeInsets.zero,
                            icon: const Icon(Icons.dns_outlined,
                                color: XcomixTheme.violet, size: 17),
                            onPressed: () {
                              widget.onPickServer!();
                              _scheduleAutoHide();
                            },
                          ),
                        if (widget.onReload != null)
                          IconButton(
                            tooltip: 'Reload',
                            visualDensity: VisualDensity.compact,
                            constraints: const BoxConstraints(
                                minWidth: 34, minHeight: 34),
                            padding: EdgeInsets.zero,
                            icon: const Icon(Icons.refresh_rounded,
                                color: Colors.white, size: 17),
                            onPressed: () {
                              widget.onReload!();
                              _scheduleAutoHide();
                            },
                          ),
                        IconButton(
                          tooltip: 'Hide pill',
                          visualDensity: VisualDensity.compact,
                          constraints: const BoxConstraints(
                              minWidth: 32, minHeight: 34),
                          padding: EdgeInsets.zero,
                          icon: const Icon(Icons.close_rounded,
                              color: Colors.white70, size: 16),
                          onPressed: () => setState(() => _visible = false),
                        ),
                      ],
                    ),
                  )
                : Material(
                    color: Colors.transparent,
                    child: InkWell(
                      onTap: () {
                        setState(() => _visible = true);
                        _scheduleAutoHide();
                      },
                      borderRadius: BorderRadius.circular(999),
                      child: Container(
                        padding: const EdgeInsets.all(7),
                        decoration: BoxDecoration(
                          color: Colors.black.withOpacity(0.50),
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: Colors.white.withOpacity(0.20),
                          ),
                        ),
                        child: const Icon(Icons.more_horiz_rounded,
                            color: Colors.white, size: 16),
                      ),
                    ),
                  ),
          ),
        ),
      ],
    );
  }

  Widget _circleBtn({
    required IconData icon,
    required double size,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        customBorder: const CircleBorder(),
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: const Color(0xA6070812),
            border: Border.all(color: Colors.white.withOpacity(0.22)),
          ),
          child: Icon(icon, color: Colors.white, size: size * 0.56),
        ),
      ),
    );
  }

  Widget _pillBtn({
    required String label,
    Color color = Colors.white,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
          decoration: BoxDecoration(
            color: const Color(0xA6070812),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: color.withOpacity(0.35)),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: color,
              fontSize: 11,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
      ),
    );
  }
}

/// Canonical audio/subtitle language table (ISO 639-1 codes + display names)
/// used across Movies, TV, Anime, HLS/DASH manifests, and sniffed streams.
const List<({String code, String name})> kKnownAudioLanguages = [
  (code: 'en', name: 'English'),
  (code: 'hi', name: 'Hindi'),
  (code: 'bn', name: 'Bangla'),
  (code: 'ta', name: 'Tamil'),
  (code: 'te', name: 'Telugu'),
  (code: 'ml', name: 'Malayalam'),
  (code: 'kn', name: 'Kannada'),
  (code: 'mr', name: 'Marathi'),
  (code: 'pa', name: 'Punjabi'),
  (code: 'ur', name: 'Urdu'),
  (code: 'gu', name: 'Gujarati'),
  (code: 'ja', name: 'Japanese'),
  (code: 'ko', name: 'Korean'),
  (code: 'zh', name: 'Chinese'),
  (code: 'es', name: 'Spanish'),
  (code: 'fr', name: 'French'),
  (code: 'de', name: 'German'),
  (code: 'it', name: 'Italian'),
  (code: 'pt', name: 'Portuguese'),
  (code: 'ru', name: 'Russian'),
  (code: 'ar', name: 'Arabic'),
  (code: 'tr', name: 'Turkish'),
  (code: 'id', name: 'Indonesian'),
  (code: 'th', name: 'Thai'),
  (code: 'vi', name: 'Vietnamese'),
  (code: 'pl', name: 'Polish'),
  (code: 'nl', name: 'Dutch'),
  (code: 'tl', name: 'Filipino'),
];

const Map<String, String> _kLangAliasToCode = {
  // English
  'en': 'en', 'eng': 'en', 'english': 'en', 'en-us': 'en', 'en-gb': 'en',
  'en_us': 'en', 'en_gb': 'en', 'american': 'en', 'british': 'en',
  // Hindi
  'hi': 'hi', 'hin': 'hi', 'hindi': 'hi', 'hi-in': 'hi', 'hi_in': 'hi',
  'hnd': 'hi',
  // Bangla / Bengali
  'bn': 'bn', 'ben': 'bn', 'bangla': 'bn', 'bengali': 'bn', 'bn-bd': 'bn',
  'bn-in': 'bn',
  // Tamil
  'ta': 'ta', 'tam': 'ta', 'tamil': 'ta', 'ta-in': 'ta',
  // Telugu
  'te': 'te', 'tel': 'te', 'telugu': 'te', 'te-in': 'te',
  // Malayalam
  'ml': 'ml', 'mal': 'ml', 'malayalam': 'ml', 'ml-in': 'ml',
  // Kannada
  'kn': 'kn', 'kan': 'kn', 'kannada': 'kn', 'kn-in': 'kn',
  // Marathi
  'mr': 'mr', 'mar': 'mr', 'marathi': 'mr',
  // Punjabi
  'pa': 'pa', 'pan': 'pa', 'punjabi': 'pa',
  // Urdu
  'ur': 'ur', 'urd': 'ur', 'urdu': 'ur',
  // Gujarati
  'gu': 'gu', 'guj': 'gu', 'gujarati': 'gu',
  // Japanese
  'ja': 'ja', 'jp': 'ja', 'jpn': 'ja', 'japanese': 'ja', 'ja-jp': 'ja',
  // Korean
  'ko': 'ko', 'kor': 'ko', 'korean': 'ko', 'ko-kr': 'ko',
  // Chinese
  'zh': 'zh', 'zho': 'zh', 'chi': 'zh', 'chinese': 'zh', 'mandarin': 'zh',
  'cantonese': 'zh', 'zh-cn': 'zh', 'zh-tw': 'zh',
  // Spanish
  'es': 'es', 'spa': 'es', 'spanish': 'es', 'espanol': 'es', 'latino': 'es',
  'es-la': 'es', 'es-es': 'es', 'es-419': 'es', 'castellano': 'es',
  // French
  'fr': 'fr', 'fra': 'fr', 'fre': 'fr', 'french': 'fr', 'francais': 'fr',
  'fr-fr': 'fr',
  // German
  'de': 'de', 'deu': 'de', 'ger': 'de', 'german': 'de', 'deutsch': 'de',
  'de-de': 'de',
  // Italian
  'it': 'it', 'ita': 'it', 'italian': 'it', 'italiano': 'it', 'it-it': 'it',
  // Portuguese
  'pt': 'pt', 'por': 'pt', 'portuguese': 'pt', 'portugues': 'pt',
  'pt-br': 'pt', 'pt-pt': 'pt',
  // Russian
  'ru': 'ru', 'rus': 'ru', 'russian': 'ru', 'ru-ru': 'ru',
  // Arabic
  'ar': 'ar', 'ara': 'ar', 'arabic': 'ar', 'ar-sa': 'ar',
  // Turkish
  'tr': 'tr', 'tur': 'tr', 'turkish': 'tr', 'turkce': 'tr', 'tr-tr': 'tr',
  // Indonesian
  'id': 'id', 'ind': 'id', 'indonesian': 'id', 'bahasa': 'id',
  // Thai
  'th': 'th', 'tha': 'th', 'thai': 'th', 'th-th': 'th',
  // Vietnamese
  'vi': 'vi', 'vie': 'vi', 'vietnamese': 'vi', 'vi-vn': 'vi',
  // Polish
  'pl': 'pl', 'pol': 'pl', 'polish': 'pl', 'pl-pl': 'pl',
  // Dutch
  'nl': 'nl', 'nld': 'nl', 'dut': 'nl', 'dutch': 'nl', 'nl-nl': 'nl',
  // Filipino / Tagalog
  'tl': 'tl', 'fil': 'tl', 'tgl': 'tl', 'filipino': 'tl', 'tagalog': 'tl',
};

final List<({String code, String name, RegExp pattern})> _kUrlLangPatterns = [
  (code: 'en', name: 'English', pattern: RegExp(r'(?:^|[^a-z])(english|eng|en[-_]us|en[-_]gb|en)(?:[^a-z]|$)')),
  (code: 'hi', name: 'Hindi', pattern: RegExp(r'(?:^|[^a-z])(hindi|hin|hi[-_]in|hi)(?:[^a-z]|$)')),
  (code: 'bn', name: 'Bangla', pattern: RegExp(r'(?:^|[^a-z])(bangla|bengali|ben|bn[-_]bd|bn[-_]in|bn)(?:[^a-z]|$)')),
  (code: 'ta', name: 'Tamil', pattern: RegExp(r'(?:^|[^a-z])(tamil|tam|ta[-_]in)(?:[^a-z]|$)')),
  (code: 'te', name: 'Telugu', pattern: RegExp(r'(?:^|[^a-z])(telugu|tel|te[-_]in)(?:[^a-z]|$)')),
  (code: 'ml', name: 'Malayalam', pattern: RegExp(r'(?:^|[^a-z])(malayalam|mal|ml[-_]in)(?:[^a-z]|$)')),
  (code: 'kn', name: 'Kannada', pattern: RegExp(r'(?:^|[^a-z])(kannada|kan|kn[-_]in)(?:[^a-z]|$)')),
  (code: 'mr', name: 'Marathi', pattern: RegExp(r'(?:^|[^a-z])(marathi|mar)(?:[^a-z]|$)')),
  (code: 'pa', name: 'Punjabi', pattern: RegExp(r'(?:^|[^a-z])(punjabi|pan)(?:[^a-z]|$)')),
  (code: 'ur', name: 'Urdu', pattern: RegExp(r'(?:^|[^a-z])(urdu|urd)(?:[^a-z]|$)')),
  (code: 'gu', name: 'Gujarati', pattern: RegExp(r'(?:^|[^a-z])(gujarati|guj)(?:[^a-z]|$)')),
  (code: 'ja', name: 'Japanese', pattern: RegExp(r'(?:^|[^a-z])(japanese|jpn|ja[-_]jp)(?:[^a-z]|$)')),
  (code: 'ko', name: 'Korean', pattern: RegExp(r'(?:^|[^a-z])(korean|kor|ko[-_]kr)(?:[^a-z]|$)')),
  (code: 'zh', name: 'Chinese', pattern: RegExp(r'(?:^|[^a-z])(chinese|mandarin|cantonese|zho|chi|zh[-_]cn|zh[-_]tw)(?:[^a-z]|$)')),
  (code: 'es', name: 'Spanish', pattern: RegExp(r'(?:^|[^a-z])(spanish|espanol|latino|castellano|spa|es[-_]la|es[-_]es|es[-_]419)(?:[^a-z]|$)')),
  (code: 'fr', name: 'French', pattern: RegExp(r'(?:^|[^a-z])(french|francais|fra|fre|fr[-_]fr)(?:[^a-z]|$)')),
  (code: 'de', name: 'German', pattern: RegExp(r'(?:^|[^a-z])(german|deutsch|deu|ger|de[-_]de)(?:[^a-z]|$)')),
  (code: 'it', name: 'Italian', pattern: RegExp(r'(?:^|[^a-z])(italian|italiano|ita|it[-_]it)(?:[^a-z]|$)')),
  (code: 'pt', name: 'Portuguese', pattern: RegExp(r'(?:^|[^a-z])(portuguese|portugues|por|pt[-_]br|pt[-_]pt)(?:[^a-z]|$)')),
  (code: 'ru', name: 'Russian', pattern: RegExp(r'(?:^|[^a-z])(russian|rus|ru[-_]ru)(?:[^a-z]|$)')),
  (code: 'ar', name: 'Arabic', pattern: RegExp(r'(?:^|[^a-z])(arabic|ara|ar[-_]sa)(?:[^a-z]|$)')),
  (code: 'tr', name: 'Turkish', pattern: RegExp(r'(?:^|[^a-z])(turkish|turkce|tur|tr[-_]tr)(?:[^a-z]|$)')),
  (code: 'id', name: 'Indonesian', pattern: RegExp(r'(?:^|[^a-z])(indonesian|bahasa|ind)(?:[^a-z]|$)')),
  (code: 'th', name: 'Thai', pattern: RegExp(r'(?:^|[^a-z])(thai|tha|th[-_]th)(?:[^a-z]|$)')),
  (code: 'vi', name: 'Vietnamese', pattern: RegExp(r'(?:^|[^a-z])(vietnamese|vie|vi[-_]vn)(?:[^a-z]|$)')),
  (code: 'pl', name: 'Polish', pattern: RegExp(r'(?:^|[^a-z])(polish|pol|pl[-_]pl)(?:[^a-z]|$)')),
  (code: 'nl', name: 'Dutch', pattern: RegExp(r'(?:^|[^a-z])(dutch|nld|dut|nl[-_]nl)(?:[^a-z]|$)')),
  (code: 'tl', name: 'Filipino', pattern: RegExp(r'(?:^|[^a-z])(filipino|tagalog|fil|tgl)(?:[^a-z]|$)')),
];

/// Normalizes a raw language name or ISO code (e.g. "English", "eng", "en-US")
/// into a canonical ISO 639-1 code (e.g. "en"), or `''` if unknown.
String normalizeLanguageCode(String raw) {
  final cleaned = raw.trim().toLowerCase();
  if (cleaned.isEmpty || cleaned == 'und' || cleaned == 'unknown') return '';
  final direct = _kLangAliasToCode[cleaned];
  if (direct != null) return direct;
  final base = cleaned.split(RegExp(r'[-_\s,/;|()]+')).first;
  if (_kLangAliasToCode.containsKey(base)) return _kLangAliasToCode[base]!;
  for (final p in _kUrlLangPatterns) {
    if (p.pattern.hasMatch(cleaned)) return p.code;
  }
  return '';
}

/// Returns the human-friendly display name for a language code or raw label.
String languageDisplayName(String codeOrLabel) {
  final code = normalizeLanguageCode(codeOrLabel);
  if (code.isNotEmpty) {
    for (final l in kKnownAudioLanguages) {
      if (l.code == code) return l.name;
    }
  }
  final t = codeOrLabel.trim();
  if (t.isEmpty || t.toLowerCase() == 'und') return '';
  if (t.length <= 3) return t.toUpperCase();
  return t[0].toUpperCase() + t.substring(1);
}

/// Infers audio language code & display label from explicit metadata and/or URL
/// tokens (strict boundaries avoid false positives on words like "video", "index").
({String code, String label}) inferAudioLanguage({
  String url = '',
  String rawLang = '',
  String rawLabel = '',
}) {
  final fromRaw = normalizeLanguageCode(rawLang);
  if (fromRaw.isNotEmpty) {
    return (code: fromRaw, label: languageDisplayName(fromRaw));
  }
  final fromLabel = normalizeLanguageCode(rawLabel);
  if (fromLabel.isNotEmpty) {
    return (code: fromLabel, label: languageDisplayName(fromLabel));
  }
  if (url.isNotEmpty) {
    String decoded;
    try {
      decoded = Uri.decodeFull(url).toLowerCase();
    } catch (_) {
      decoded = url.toLowerCase();
    }
    final uri = Uri.tryParse(url);
    // Prioritize explicit query params like ?lang=en&audio=hindi
    if (uri != null) {
      for (final k in const ['lang', 'language', 'audio', 'aud', 'dub']) {
        final v = uri.queryParameters[k];
        if (v != null && v.trim().isNotEmpty) {
          final c = normalizeLanguageCode(v);
          if (c.isNotEmpty) {
            return (code: c, label: languageDisplayName(c));
          }
        }
      }
    }
    // Check path segments / filename tokens (avoid matching CDN domains).
    final pathOnly = uri != null ? '${uri.path} ${uri.query}'.toLowerCase() : decoded;
    final normPath = Uri.decodeComponent(pathOnly.replaceAll('%', '%25'))
        .toLowerCase();
    // Skip checking ambiguous 2-letter 'en'/'hi'/'bn' unless delimited cleanly
    for (final p in _kUrlLangPatterns) {
      if (p.pattern.hasMatch(normPath)) {
        // Guard against random short 2-letter tokens in hex hashes or query keys
        if (p.code == 'en' &&
            !RegExp(r'(?:^|[/_.\-?&=])(english|eng|en[-_]us|en[-_]gb|en)(?:[/_.\-?&=]|$)')
                .hasMatch(normPath)) {
          continue;
        }
        if (p.code == 'hi' &&
            !RegExp(r'(?:^|[/_.\-?&=])(hindi|hin|hi[-_]in|hi)(?:[/_.\-?&=]|$)')
                .hasMatch(normPath)) {
          continue;
        }
        if (p.code == 'bn' &&
            !RegExp(r'(?:^|[/_.\-?&=])(bangla|bengali|ben|bn[-_]bd|bn[-_]in|bn)(?:[/_.\-?&=]|$)')
                .hasMatch(normPath)) {
          continue;
        }
        return (code: p.code, label: p.name);
      }
    }
  }
  final fallbackLabel = rawLabel.trim();
  if (fallbackLabel.isNotEmpty && fallbackLabel.length <= 24) {
    return (code: '', label: fallbackLabel);
  }
  return (code: '', label: '');
}

/// Returns true when a track/stream matches [targetCode] (normalized ISO code).
bool languageMatches(
  String targetCode, {
  String lang = '',
  String label = '',
  String url = '',
}) {
  final target = normalizeLanguageCode(targetCode);
  if (target.isEmpty) return false;
  final detected = inferAudioLanguage(url: url, rawLang: lang, rawLabel: label);
  return detected.code.isNotEmpty && detected.code == target;
}

/// Detected unencrypted media stream URL passively observed inside a WebView
/// (UC Browser-style Smart Player). Never bypasses DRM or decrypts payloads.
class DetectedMediaStream {
  final String url;
  final bool isHls;
  final bool isDash;
  final String referer;
  final String origin;
  final String userAgent;
  final String cookie;
  final String sourceTag; // e.g. 'native', 'native-dash', 'json', 'script', 'ct'
  final String langCode; // normalized ISO code e.g. 'en', 'hi', 'bn', 'ta'
  final String langLabel; // display label e.g. 'English', 'Hindi'
  final int score;

  const DetectedMediaStream({
    required this.url,
    required this.isHls,
    this.isDash = false,
    this.referer = '',
    this.origin = '',
    this.userAgent = '',
    this.cookie = '',
    this.sourceTag = 'js',
    this.langCode = '',
    this.langLabel = '',
    this.score = 0,
  });

  String get formatLabel => isDash ? 'DASH' : (isHls ? 'HLS' : 'MP4');

  String get hostLabel {
    final uri = Uri.tryParse(url);
    return uri?.host.replaceFirst('www.', '') ?? '';
  }

  String get qualityHint {
    final lower = url.toLowerCase();
    if (lower.contains('2160') || lower.contains('4k')) return '4K';
    if (lower.contains('1440')) return '1440p';
    if (lower.contains('1080')) return '1080p';
    if (lower.contains('720')) return '720p';
    if (lower.contains('480')) return '480p';
    if (lower.contains('360')) return '360p';
    if (isDash) return 'Adaptive';
    if (isHls &&
        (lower.contains('master') ||
            lower.contains('playlist') ||
            lower.contains('index'))) {
      return 'Master';
    }
    return formatLabel;
  }

  static DetectedMediaStream? tryParse(String msg) {
    if (!msg.startsWith('media:')) return null;
    try {
      final decoded = jsonDecode(msg.substring(6));
      if (decoded is! Map) return null;
      return fromMap(decoded.cast<String, dynamic>());
    } catch (_) {
      return null;
    }
  }

  static DetectedMediaStream? fromMap(Map<String, dynamic> map) {
    final url = '${map['url'] ?? ''}'.trim();
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      return null;
    }
    final lower = url.toLowerCase();
    final mime = '${map['mime'] ?? ''}'.toLowerCase();
    final isDash = map['isDash'] == true ||
        mime.contains('dash+xml') ||
        RegExp(r'\.mpd(\?|#|&|$)|[?&](?:format|type|ext)=(?:mpd|dash)',
                caseSensitive: false)
            .hasMatch(lower);
    final isHls = !isDash &&
        (map['isHls'] == true ||
            lower.contains('.m3u8') ||
            mime.contains('mpegurl'));
    final inferred = inferAudioLanguage(
      url: url,
      rawLang: '${map['lang'] ?? map['langCode'] ?? map['language'] ?? ''}',
      rawLabel: '${map['langLabel'] ?? map['label'] ?? ''}',
    );
    return DetectedMediaStream(
      url: url,
      isHls: isHls,
      isDash: isDash,
      referer: '${map['ref'] ?? map['referer'] ?? ''}'.trim(),
      origin: '${map['origin'] ?? ''}'.trim(),
      userAgent: '${map['ua'] ?? ''}'.trim(),
      cookie: '${map['cookie'] ?? ''}'.trim(),
      sourceTag: '${map['tag'] ?? 'js'}'.trim(),
      langCode: inferred.code,
      langLabel: inferred.label,
      score: (map['score'] as num?)?.toInt() ??
          (isHls ? 105 : (isDash ? 96 : 65)),
    );
  }
}

/// Detected subtitle track (`.vtt`, `.srt`, `.ass`, `.ssa`) captured passively
/// from the player so XCOMIX Smart Player keeps real synced subtitles.
class DetectedSubtitleTrack {
  final String url;
  final String label;
  final String referer;
  final String origin;
  final String cookie;

  const DetectedSubtitleTrack({
    required this.url,
    required this.label,
    this.referer = '',
    this.origin = '',
    this.cookie = '',
  });

  static String inferLabelFromUrl(String url, {String explicit = ''}) {
    final inferred = inferAudioLanguage(url: url, rawLabel: explicit);
    if (inferred.label.isNotEmpty) return inferred.label;
    final seg = Uri.tryParse(url)?.pathSegments.lastOrNull ?? '';
    final cleaned =
        seg.replaceAll(RegExp(r'\.(vtt|srt|ass|ssa)$', caseSensitive: false), '');
    if (cleaned.isNotEmpty && cleaned.length <= 18) return cleaned;
    return 'Subtitle';
  }

  static DetectedSubtitleTrack? tryParse(String msg) {
    if (!msg.startsWith('sub:')) return null;
    try {
      final decoded = jsonDecode(msg.substring(4));
      if (decoded is! Map) return null;
      return fromMap(decoded.cast<String, dynamic>());
    } catch (_) {
      return null;
    }
  }

  static DetectedSubtitleTrack? fromMap(Map<String, dynamic> map) {
    final url = '${map['url'] ?? ''}'.trim();
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      return null;
    }
    return DetectedSubtitleTrack(
      url: url,
      label: inferLabelFromUrl(
        url,
        explicit: '${map['label'] ?? map['lang'] ?? map['language'] ?? ''}',
      ),
      referer: '${map['ref'] ?? map['referer'] ?? ''}'.trim(),
      origin: '${map['origin'] ?? ''}'.trim(),
      cookie: '${map['cookie'] ?? ''}'.trim(),
    );
  }
}

/// Passive, read-only browser media & subtitle detector (v3) inspired by UC
/// Browser's Smart Video engine.
///
/// Detects:
/// 1. Standard `<video>`, `<source>`, `<track>`, and `data-src`/`data-file`/
///    `data-hls`/`data-video` attributes (plus same-origin nested iframes).
/// 2. Inline `<script>` config URLs (common in JWPlayer, Plyr, Video.js, Clappr).
/// 3. Live resource loads via `PerformanceObserver({ type: 'resource',
///    buffered: true })`.
/// 4. Disguised/extensionless HLS, clear DASH (`.mpd` without DRM), and MP4
///    streams via passive `Content-Type`, `#EXTM3U`/`<MPD` magic bytes, and
///    JSON response URL extraction on `fetch`/`XHR` (skipped when
///    `window.__xcomixPassiveOnly` is true).
/// 5. Subtitle tracks (`.vtt`, `.srt`, `.ass`, `.ssa`).
///
/// Does NOT decrypt payloads, bypass DRM, or tamper with site responses.
const String kSmartMediaSnifferJs = r'''
(function(){
  if (window.__xcomixSnifferInstalled) {
    if (window.__xcomixScanMedia) window.__xcomixScanMedia();
    return;
  }
  window.__xcomixSnifferInstalled = true;

  var seenMedia = {};
  var seenSubs = {};
  var scannedScripts = {};
  var stopped = false;
  var ticks = 0;

  var BAD_HOST_RE = /(doubleclick|googlesyndication|googletagmanager|google-analytics|facebook\.net|imasdk\.googleapis\.com|llvpn\.com|acscdn\.com|accountut\.com|popads|popcash|exoclick|juicyads|trafficjunky|trafficstars|adsterra|propellerads|monetag|highperformanceformat|outbrain|taboola|adserv|adsystem|adnxs|adskeeper|adform|clickadu|galaksion|hilltopads|magsrv|tsyndicate|realsrv|adcolony|applovin|unityads|vungle|pubmatic|rubiconproject|criteo|smartadserver|openx|admob|adroll|bidswitch|casalemedia|sharethrough|teads|springserve|spotx|innovid|flashtalking|serving-sys|moatads|doubleverify|connatix|jwpltx|bet365|1xbet|melbet|1win|mostbet|pinup|parimatch|megapari|linebet|yandex|cloudflareinsights)/i;
  var BAD_PATH_RE = /(logo|bumper|intro\.mp4|outro\.mp4|logo[-_]?\d*\.mp4|preview|sprite|thumb|poster|avatar|favicon|banner|placeholder|watermark|pre[-_]?roll|mid[-_]?roll|post[-_]?roll|advert|\/ads?\/|\/adv\/|video[-_]?ad|ad[-_]?video|adbreak|adunit|adslot|adpod|vast|vpaid|promo[-_]?clip|sponsor[-_]?clip|beacon|ping|analytics|\.ts(\?|$)|\.m4s(\?|$)|\.aac(\?|$)|\.jpg(\?|$)|\.jpeg(\?|$)|\.png(\?|$)|\.webp(\?|$)|\.gif(\?|$)|\.svg(\?|$)|\.key(\?|$)|\.woff2?(\?|$)|\.css(\?|$))/i;
  var MEDIA_RE = /\.(m3u8|mpd|mp4|m4v|webm|mkv|mov|ogv|ogg)(\?|#|&|$)/i;
  var DASH_RE = /\.(mpd)(\?|#|&|$)|[?&](?:format|type|ext)=(?:mpd|dash)/i;
  var HLS_RE = /\.m3u8|\/m3u8(\/|\?|$)|[?&](?:format|type|ext)=m3u8/i;
  var SUB_RE = /\.(vtt|srt|ass|ssa)(\?|#|&|$)/i;
  var INLINE_MEDIA_RE = /https?:\\?\/\\?\/[^\s"'<>\\)]+?\.(?:m3u8|mpd|mp4|m4v|webm|mkv|vtt|srt)(?:\?[^\s"'<>\\)]*)?/gi;
  var AD_CONTAINER_SEL = '.ad,.ads,.ad-box,.ad-wrap,.ad-container,.ad-overlay,.video-ads,.ima-ad-container,.jw-flag-ads,.vjs-ad-playing,[class*="preroll"],[class*="midroll"],[class*="postroll"],[class*="vast"],[id*="ima-"],[id*="google_ads"],[data-ad],[data-ad-slot]';

  function isInsideAdContainer(el){
    try {
      return !!(el && typeof el.closest === 'function' && el.closest(AD_CONTAINER_SEL));
    } catch (_) { return false; }
  }

  function notify(prefix, payload){
    try {
      if (window.XcomixPlayer && window.XcomixPlayer.postMessage) {
        window.XcomixPlayer.postMessage(prefix + JSON.stringify(payload));
      }
    } catch (e) { debugPrint('ignored error: $e'); }
  }

  function normalizeUrl(raw){
    if (!raw || typeof raw !== 'string') return '';
    var u = raw.replace(/\\\//g, '/').replace(/\\u0026/g, '&').trim();
    if (u.indexOf('//') === 0) u = 'https:' + u;
    if (u.indexOf('http://') !== 0 && u.indexOf('https://') !== 0) return '';
    if (u.indexOf('blob:') === 0 || u.indexOf('data:') === 0) return '';
    if (u.indexOf('127.0.0.1') !== -1 || u.indexOf('localhost') !== -1) return '';
    // Trim stray trailing punctuation captured from inline JS/JSON.
    u = u.replace(/[,;)\]}]+$/, '');
    return u;
  }

  function scoreUrl(raw, mimeHint){
    var u = normalizeUrl(raw);
    if (!u) return -1;
    var lower = u.toLowerCase();
    if (BAD_HOST_RE.test(lower)) return -1;
    if (BAD_PATH_RE.test(lower)) return -1;
    if (SUB_RE.test(lower)) return -1;

    var mh = (mimeHint || '').toLowerCase();
    var isHlsMime = mh.indexOf('mpegurl') !== -1 || mh.indexOf('apple.mpegurl') !== -1;
    var isDashMime = mh.indexOf('dash+xml') !== -1;
    var isVideoMime = mh.indexOf('video/') === 0;
    var isHls = isHlsMime || HLS_RE.test(lower);
    var isDash = !isHls && (isDashMime || DASH_RE.test(lower));
    var isVideoFile = isVideoMime || MEDIA_RE.test(lower);
    if (!isHls && !isDash && !isVideoFile) return -1;

    var score = isHls ? 105 : (isDash ? 96 : 65);
    if (isHls) {
      if (lower.indexOf('master') !== -1 || lower.indexOf('playlist') !== -1 || lower.indexOf('index') !== -1) {
        score += 40;
      }
      if (/(?:240|360|480|720|1080|1440|2160)p?\.m3u8/.test(lower) || /chunklist|variant|sublist/.test(lower)) {
        score -= 25;
      }
    } else if (!isDash) {
      if (lower.indexOf('2160') !== -1 || lower.indexOf('4k') !== -1) score += 28;
      else if (lower.indexOf('1080') !== -1) score += 20;
      else if (lower.indexOf('720') !== -1) score += 12;
      if (lower.indexOf('.mp4') !== -1) score += 5;
      if (/\/(?:5|10|15|20|30)s[._/-]/.test(lower)) score -= 45;
    }
    return score;
  }

  function considerSub(raw, label, pageOrigin, pageRef){
    if (stopped) return;
    var u = normalizeUrl(raw);
    if (!u) return;
    var lower = u.toLowerCase();
    if (BAD_HOST_RE.test(lower)) return;
    if (!SUB_RE.test(lower)) return;
    if (seenSubs[u]) return;
    seenSubs[u] = true;
    notify('sub:', {
      url: u,
      label: label || '',
      ref: pageRef || window.location.href || '',
      origin: pageOrigin || window.location.origin || ''
    });
  }

  function extractLangHint(raw){
    if (!raw || typeof raw !== 'string') return '';
    var s = raw.trim();
    if (!s || s.length > 48) return '';
    var m = s.match(/(english|hindi|bangla|bengali|tamil|telugu|malayalam|kannada|marathi|punjabi|urdu|gujarati|japanese|korean|chinese|mandarin|cantonese|spanish|espanol|latino|french|francais|german|deutsch|italian|portuguese|russian|arabic|turkish|indonesian|thai|vietnamese|polish|dutch|filipino|tagalog|original)/i);
    if (m) return m[1];
    if (/^(en|eng|en-us|en-gb|hi|hin|hi-in|bn|ben|ta|tam|te|tel|ml|mal|kn|kan|mr|mar|pa|pan|ur|urd|gu|guj|ja|jpn|ko|kor|zh|zho|chi|es|spa|fr|fra|fre|de|deu|ger|it|ita|pt|por|ru|rus|ar|ara|tr|tur|id|ind|th|tha|vi|vie|pl|pol|nl|nld|dut|tl|fil)$/i.test(s)) {
      return s;
    }
    return '';
  }

  function consider(raw, pageOrigin, pageRef, mimeHint, tag, langHint){
    if (stopped) return;
    var u = normalizeUrl(raw);
    if (!u) return;
    var lower = u.toLowerCase();
    if (SUB_RE.test(lower)) {
      considerSub(u, langHint || '', pageOrigin, pageRef);
      return;
    }
    var sc = scoreUrl(u, mimeHint);
    if (sc < 0) return;
    var cleanLang = extractLangHint(langHint || '');
    if (seenMedia[u]) {
      // Upgrade language label if a richer JSON/script hint arrived later.
      if (cleanLang && !seenMedia[u].lang) {
        seenMedia[u].lang = cleanLang;
        var mh2 = (mimeHint || '').toLowerCase();
        var isHls2 = mh2.indexOf('mpegurl') !== -1 || HLS_RE.test(lower);
        var isDash2 = !isHls2 && (mh2.indexOf('dash+xml') !== -1 || DASH_RE.test(lower));
        notify('media:', {
          url: u,
          isHls: isHls2,
          isDash: isDash2,
          mime: mimeHint || '',
          score: sc,
          tag: tag || 'js',
          lang: cleanLang,
          ref: pageRef || window.location.href || '',
          origin: pageOrigin || window.location.origin || ''
        });
      }
      return;
    }
    seenMedia[u] = { lang: cleanLang };
    var mh = (mimeHint || '').toLowerCase();
    var isHls = mh.indexOf('mpegurl') !== -1 || HLS_RE.test(lower);
    var isDash = !isHls && (mh.indexOf('dash+xml') !== -1 || DASH_RE.test(lower));
    notify('media:', {
      url: u,
      isHls: isHls,
      isDash: isDash,
      mime: mimeHint || '',
      score: sc,
      tag: tag || 'js',
      lang: cleanLang,
      ref: pageRef || window.location.href || '',
      origin: pageOrigin || window.location.origin || ''
    });
  }

  function scanJsonForStreams(node, pageOrigin, pageRef, inheritedLang, depth, budget){
    if (!node || stopped || depth > 8 || budget.n > 60) return;
    if (typeof node === 'string') {
      if (node.indexOf('.m3u8') !== -1 || node.indexOf('.mpd') !== -1 || node.indexOf('.mp4') !== -1 || node.indexOf('.vtt') !== -1 || node.indexOf('.srt') !== -1) {
        var u = normalizeUrl(node);
        if (u) {
          budget.n++;
          consider(u, pageOrigin, pageRef, '', 'json', inheritedLang);
        }
      }
      return;
    }
    if (Array.isArray(node)) {
      for (var i = 0; i < node.length && budget.n <= 60; i++) {
        scanJsonForStreams(node[i], pageOrigin, pageRef, inheritedLang, depth + 1, budget);
      }
      return;
    }
    if (typeof node === 'object') {
      var localLang = inheritedLang || '';
      var metaKeys = ['language', 'lang', 'langCode', 'audio', 'audioLang', 'audio_lang', 'audioTrack', 'label', 'title', 'name', 'server', 'voice', 'dub', 'track', 'srclang'];
      for (var m = 0; m < metaKeys.length; m++) {
        var v = node[metaKeys[m]];
        if (typeof v === 'string') {
          var hint = extractLangHint(v);
          if (hint) { localLang = hint; break; }
        }
      }
      var keys = Object.keys(node);
      for (var k = 0; k < keys.length && budget.n <= 60; k++) {
        var key = keys[k];
        var keyLang = extractLangHint(key) || localLang;
        scanJsonForStreams(node[key], pageOrigin, pageRef, keyLang, depth + 1, budget);
      }
    }
  }

  function scanTextBlob(text, pageOrigin, pageRef, tag){
    if (!text || text.length < 12 || text.length > 260000 || stopped) return;
    var trimmed = text.replace(/^\uFEFF/, '').trim();
    if (trimmed.charAt(0) === '{' || trimmed.charAt(0) === '[') {
      try {
        var parsed = JSON.parse(trimmed);
        scanJsonForStreams(parsed, pageOrigin, pageRef, '', 0, { n: 0 });
        return;
      } catch (e) { debugPrint('ignored error: $e'); }
    }
    var m;
    var count = 0;
    INLINE_MEDIA_RE.lastIndex = 0;
    while ((m = INLINE_MEDIA_RE.exec(text)) !== null && count < 32) {
      count++;
      var start = Math.max(0, m.index - 120);
      var end = Math.min(text.length, m.index + m[0].length + 120);
      var ctx = text.slice(start, end);
      var ctxMatch = ctx.match(/["']?(?:language|lang|label|title|name|audio)["']?\s*[:=]\s*["']([^"']{2,32})["']/i);
      var hint = ctxMatch ? extractLangHint(ctxMatch[1]) : '';
      consider(m[0], pageOrigin, pageRef, '', tag, hint);
    }
  }

  function scanDoc(doc){
    if (!doc || stopped) return;
    var origin = '';
    var href = '';
    try {
      origin = doc.location.origin || '';
      href = doc.location.href || '';
    } catch (e) { debugPrint('ignored error: $e'); }

    try {
      var videos = doc.querySelectorAll('video, source, [data-src], [data-file], [data-hls], [data-video]');
      for (var i = 0; i < videos.length; i++) {
        var el = videos[i];
        if (isInsideAdContainer(el)) continue;
        // Skip pre-roll ads and short bumper clips (< 60s) playing over embeds.
        var tagName = (el.tagName || '').toUpperCase();
        if (tagName === 'VIDEO' && isFinite(el.duration) && el.duration > 0 && el.duration < 60) {
          continue;
        }
        if (tagName === 'SOURCE' && el.parentElement && (el.parentElement.tagName || '').toUpperCase() === 'VIDEO') {
          var pd = el.parentElement.duration;
          if (isFinite(pd) && pd > 0 && pd < 60) continue;
          if (isInsideAdContainer(el.parentElement)) continue;
        }
        var type = el.getAttribute ? (el.getAttribute('type') || '') : '';
        var candidates = [
          el.currentSrc,
          el.src,
          el.getAttribute && el.getAttribute('src'),
          el.getAttribute && el.getAttribute('data-src'),
          el.getAttribute && el.getAttribute('data-file'),
          el.getAttribute && el.getAttribute('data-hls'),
          el.getAttribute && el.getAttribute('data-video')
        ];
        for (var c = 0; c < candidates.length; c++) {
          if (candidates[c]) consider(candidates[c], origin, href, type, 'dom');
        }
      }
      var tracks = doc.querySelectorAll('track');
      for (var t = 0; t < tracks.length; t++) {
        var tr = tracks[t];
        var tsrc = tr.src || tr.getAttribute('src') || '';
        var tlbl = tr.label || tr.getAttribute('label') || tr.srclang || '';
        if (tsrc) considerSub(tsrc, tlbl, origin, href);
      }
    } catch (e) { debugPrint('ignored error: $e'); }

    try {
      if (doc.scripts && doc.scripts.length) {
        var lim = Math.min(doc.scripts.length, 24);
        for (var s = 0; s < lim; s++) {
          var sc = doc.scripts[s];
          if (!sc || sc.src) continue;
          var key = href + '#' + s;
          if (scannedScripts[key]) continue;
          var body = sc.textContent || '';
          if (body.length > 0 && body.length <= 200000) {
            scannedScripts[key] = true;
            if (body.indexOf('.m3u8') !== -1 || body.indexOf('.mpd') !== -1 || body.indexOf('.mp4') !== -1 || body.indexOf('.vtt') !== -1 || body.indexOf('.srt') !== -1) {
              scanTextBlob(body, origin, href, 'script');
            }
          }
        }
      }
    } catch (e) { debugPrint('ignored error: $e'); }

    try {
      if (doc.defaultView && doc.defaultView.performance && doc.defaultView.performance.getEntriesByType) {
        var entries = doc.defaultView.performance.getEntriesByType('resource');
        for (var j = 0; j < entries.length; j++) {
          var name = entries[j] && entries[j].name;
          if (name) consider(name, origin, href, '', 'perf');
        }
      }
    } catch (e) { debugPrint('ignored error: $e'); }

    try {
      var frames = doc.querySelectorAll('iframe');
      for (var k = 0; k < frames.length; k++) {
        try {
          var inner = frames[k].contentDocument;
          if (inner) scanDoc(inner);
        } catch (e) { debugPrint('ignored error: $e'); }
      }
    } catch (e) { debugPrint('ignored error: $e'); }
  }

  function scanShadowRoots(root){
    try {
      var all = root.querySelectorAll ? root.querySelectorAll('*') : [];
      var lim = Math.min(all.length, 300);
      for (var i = 0; i < lim; i++) {
        var el = all[i];
        if (el && el.shadowRoot) {
          scanDoc(el.shadowRoot);
        }
      }
    } catch (e) { debugPrint('ignored error: $e'); }
  }

  function scanAll(){
    if (stopped) return;
    scanDoc(document);
    scanShadowRoots(document);
  }

  try {
    ['loadedmetadata', 'canplay', 'play', 'playing', 'emptied'].forEach(function(ev){
      document.addEventListener(ev, function(e){
        if (stopped) return;
        try {
          var t = e && e.target;
          if (t && (t.currentSrc || t.src)) {
            consider(t.currentSrc || t.src, window.location.origin, window.location.href, '', 'video');
          }
        } catch (e) { debugPrint('ignored error: $e'); }
        scanAll();
      }, true);
    });
    document.addEventListener('click', function(){
      if (stopped) return;
      setTimeout(scanAll, 350);
      setTimeout(scanAll, 1200);
    }, true);
  } catch (e) { debugPrint('ignored error: $e'); }

  function inspectResponseText(finalUrl, ct, txt){
    if (!txt || stopped) return;
    var trimmed = txt.replace(/^\uFEFF/, '').trimLeft();
    if (trimmed.slice(0, 7) === '#EXTM3U') {
      consider(finalUrl, window.location.origin, window.location.href, 'application/vnd.apple.mpegurl', 'extm3u');
      return;
    }
    if (trimmed.slice(0, 400).indexOf('<MPD') !== -1) {
      // Only take clear/unencrypted DASH manifests — skip DRM ContentProtection.
      if (txt.indexOf('ContentProtection') === -1) {
        consider(finalUrl, window.location.origin, window.location.href, 'application/dash+xml', 'mpd');
      }
      return;
    }
    var lct = (ct || '').toLowerCase();
    if (lct.indexOf('json') !== -1 || lct.indexOf('text/') !== -1 || trimmed.charAt(0) === '{' || trimmed.charAt(0) === '[') {
      if (txt.indexOf('.m3u8') !== -1 || txt.indexOf('.mpd') !== -1 || txt.indexOf('.mp4') !== -1 || txt.indexOf('.vtt') !== -1 || txt.indexOf('.srt') !== -1) {
        scanTextBlob(txt, window.location.origin, window.location.href, 'json');
      }
    }
  }

  // Live PerformanceObserver catches streams loaded anytime (even after rollover).
  try {
    if (typeof PerformanceObserver === 'function') {
      var po = new PerformanceObserver(function(list){
        if (stopped) return;
        var entries = list.getEntries ? list.getEntries() : [];
        for (var i = 0; i < entries.length; i++) {
          var name = entries[i] && entries[i].name;
          if (name) consider(name, window.location.origin, window.location.href, '', 'perfobs');
        }
      });
      po.observe({ type: 'resource', buffered: true });
    }
  } catch (e) { debugPrint('ignored error: $e'); }

  // Passive read-only fetch/XHR observation (captures disguised HLS/DASH/MP4
  // via Content-Type, #EXTM3U/<MPD signatures, and JSON player config responses).
  // Skipped when passiveOnly is true (e.g. CineSrc).
  if (!window.__xcomixPassiveOnly) {
    try {
      if (typeof window.fetch === 'function' && !window.fetch.__xcomixWrapped) {
        var origFetch = window.fetch;
        var wrappedFetch = function(input, init){
          var reqUrl = '';
          try {
            reqUrl = typeof input === 'string' ? input : (input && input.url ? input.url : '');
            if (reqUrl) consider(reqUrl, window.location.origin, window.location.href, '', 'fetch');
          } catch (e) { debugPrint('ignored error: $e'); }
          var promise = origFetch.apply(this, arguments);
          try {
            if (promise && typeof promise.then === 'function') {
              promise.then(function(res){
                try {
                  if (!res || stopped) return;
                  var ct = res.headers && res.headers.get ? (res.headers.get('content-type') || '') : '';
                  var finalUrl = res.url || reqUrl;
                  var lct = ct.toLowerCase();
                  if (finalUrl && (lct.indexOf('mpegurl') !== -1 || lct.indexOf('dash+xml') !== -1 || lct.indexOf('video/') === 0)) {
                    consider(finalUrl, window.location.origin, window.location.href, ct, 'ct');
                  }
                  var len = parseInt((res.headers && res.headers.get && res.headers.get('content-length')) || '0', 10) || 0;
                  var shouldPeek = (len === 0 || len <= 260000) &&
                    (lct.indexOf('json') !== -1 || lct.indexOf('text/') !== -1 || lct.indexOf('mpegurl') !== -1 || lct.indexOf('dash+xml') !== -1) &&
                    lct.indexOf('html') === -1 && lct.indexOf('css') === -1 && lct.indexOf('javascript') === -1;
                  if (shouldPeek && typeof res.clone === 'function') {
                    res.clone().text().then(function(txt){
                      inspectResponseText(finalUrl, ct, txt);
                    }, function(){});
                  }
                } catch (e) { debugPrint('ignored error: $e'); }
              }, function(){});
            }
          } catch (e) { debugPrint('ignored error: $e'); }
          return promise;
        };
        wrappedFetch.__xcomixWrapped = true;
        window.fetch = wrappedFetch;
      }
    } catch (e) { debugPrint('ignored error: $e'); }

    try {
      if (window.XMLHttpRequest && XMLHttpRequest.prototype && !XMLHttpRequest.prototype.open.__xcomixWrapped) {
        var origOpen = XMLHttpRequest.prototype.open;
        var wrappedOpen = function(method, url){
          try {
            var self = this;
            var u = typeof url === 'string' ? url : '';
            if (u) {
              consider(u, window.location.origin, window.location.href, '', 'xhr');
              self.addEventListener('readystatechange', function(){
                try {
                  if (self.readyState === 2 || self.readyState === 4) {
                    var ct = self.getResponseHeader ? (self.getResponseHeader('content-type') || '') : '';
                    var finalUrl = self.responseURL || u;
                    var lct = ct.toLowerCase();
                    if (finalUrl && (lct.indexOf('mpegurl') !== -1 || lct.indexOf('dash+xml') !== -1 || lct.indexOf('video/') === 0)) {
                      consider(finalUrl, window.location.origin, window.location.href, ct, 'ct');
                    }
                    if (self.readyState === 4 && (self.responseType === '' || self.responseType === 'text')) {
                      inspectResponseText(finalUrl, ct, self.responseText);
                    }
                  }
                } catch (e) { debugPrint('ignored error: $e'); }
              }, { passive: true });
            }
          } catch (e) { debugPrint('ignored error: $e'); }
          return origOpen.apply(this, arguments);
        };
        wrappedOpen.__xcomixWrapped = true;
        XMLHttpRequest.prototype.open = wrappedOpen;
      }
    } catch (e) { debugPrint('ignored error: $e'); }
  }

  window.__xcomixScanMedia = scanAll;
  window.__xcomixStopSniffer = function(){ stopped = true; };

  scanAll();
  [120, 400, 850, 1500, 2400, 3800, 5600, 8000].forEach(function(ms){
    setTimeout(function(){ if (!stopped) scanAll(); }, ms);
  });
  var timer = setInterval(function(){
    ticks++;
    if (stopped || ticks > 150) {
      clearInterval(timer);
      return;
    }
    scanAll();
  }, 1100);
})();
''';

/// Compact glowing pill shown when Smart Player detects a playable stream
/// while in `Ask` mode (never blocks the center of the video).
class SmartTakeoverBanner extends StatelessWidget {
  final String formatLabel;
  final VoidCallback onTakeover;
  final VoidCallback? onDismiss;

  const SmartTakeoverBanner({
    super.key,
    required this.formatLabel,
    required this.onTakeover,
    this.onDismiss,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
        decoration: BoxDecoration(
          color: const Color(0xE0070812),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: XcomixTheme.violet.withOpacity(0.70)),
          boxShadow: [
            BoxShadow(
              color: XcomixTheme.violet.withOpacity(0.28),
              blurRadius: 16,
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            InkWell(
              onTap: onTakeover,
              borderRadius: BorderRadius.circular(999),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.bolt_rounded,
                    color: XcomixTheme.violet,
                    size: 16,
                  ),
                  const SizedBox(width: 5),
                  Text(
                    'Play in Omvera ($formatLabel)',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ],
              ),
            ),
            if (onDismiss != null) ...[
              const SizedBox(width: 4),
              InkWell(
                onTap: onDismiss,
                customBorder: const CircleBorder(),
                child: const Padding(
                  padding: EdgeInsets.all(4),
                  child: Icon(
                    Icons.close_rounded,
                    color: Colors.white60,
                    size: 14,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Controller for the Android native [SmartBrowserView] (`PlatformView`),
/// which uses `WebViewClient.shouldInterceptRequest` to passively observe
/// unencrypted video & subtitle streams across ALL nested cross-origin iframes
/// — just like UC Browser's Smart Video engine — with 3rd-party cookies enabled.
class SmartBrowserController {
  MethodChannel? _channel;
  bool _disposed = false;

  ValueChanged<DetectedMediaStream>? onMedia;
  ValueChanged<DetectedSubtitleTrack>? onSubtitle;
  ValueChanged<String>? onJsMessage;
  ValueChanged<String>? onPageStarted;
  ValueChanged<String>? onPageFinished;
  ValueChanged<int>? onProgress;
  void Function(String description, int errorCode, bool isMainFrame)? onError;

  final List<Future<void> Function(MethodChannel)> _pending = [];

  bool get isAttached => _channel != null && !_disposed;

  void attach(int viewId) {
    if (_disposed) return;
    _channel?.setMethodCallHandler(null);
    final ch = MethodChannel('top.xcomix.app/smart_webview_$viewId');
    _channel = ch;
    ch.setMethodCallHandler(_handleCall);
    final queued = List<Future<void> Function(MethodChannel)>.from(_pending);
    _pending.clear();
    for (final fn in queued) {
      unawaited(fn(ch).catchError((_) {}));
    }
  }

  Future<dynamic> _handleCall(MethodCall call) async {
    if (_disposed) return null;
    switch (call.method) {
      case 'onMedia':
        final args = call.arguments;
        if (args is Map) {
          final parsed =
              DetectedMediaStream.fromMap(args.cast<String, dynamic>());
          if (parsed != null) onMedia?.call(parsed);
        }
        return null;
      case 'onSubtitle':
        final args = call.arguments;
        if (args is Map) {
          final parsed =
              DetectedSubtitleTrack.fromMap(args.cast<String, dynamic>());
          if (parsed != null) onSubtitle?.call(parsed);
        }
        return null;
      case 'jsMessage':
        final msg = call.arguments;
        if (msg is String) onJsMessage?.call(msg);
        return null;
      case 'onPageStarted':
        onPageStarted?.call('${call.arguments ?? ''}');
        return null;
      case 'onPageFinished':
        onPageFinished?.call('${call.arguments ?? ''}');
        return null;
      case 'onProgress':
        final p = (call.arguments as num?)?.toInt();
        if (p != null) onProgress?.call(p);
        return null;
      case 'onError':
        final args = call.arguments;
        if (args is Map) {
          onError?.call(
            '${args['description'] ?? ''}',
            (args['errorCode'] as num?)?.toInt() ?? -1,
            args['isMainFrame'] == true,
          );
        }
        return null;
    }
    return null;
  }

  Future<void> _send(String method, [Object? args]) async {
    if (_disposed) return;
    final ch = _channel;
    if (ch == null) {
      _pending.add((c) => c.invokeMethod<void>(method, args));
      return;
    }
    try {
      await ch.invokeMethod<void>(method, args);
    } catch (e) { debugPrint('ignored error: $e'); }
  }

  Future<void> loadUrl(
    String url, {
    Map<String, String> headers = const {},
    List<String> allowedHosts = const [],
    List<String> allowedUrlSubstrings = const [],
  }) =>
      _send('loadUrl', <String, dynamic>{
        'url': url,
        'headers': headers,
        'allowedHosts': allowedHosts,
        'allowedUrlSubstrings': allowedUrlSubstrings,
      });

  Future<void> runJavaScript(String js) =>
      _send('evaluateJavascript', <String, dynamic>{'js': js});

  Future<void> reload() => _send('reload');

  Future<void> stop() => _send('stop');

  Future<void> setSniffingEnabled(bool enabled) =>
      _send('setSniffingEnabled', <String, dynamic>{'enabled': enabled});

  Future<void> setAdBlockEnabled(bool enabled) =>
      _send('setAdBlockEnabled', <String, dynamic>{'enabled': enabled});

  Future<String> getCookie(String url) async {
    if (_disposed) return '';
    final ch = _channel;
    if (ch == null) return '';
    try {
      return await ch.invokeMethod<String>(
            'getCookie',
            <String, dynamic>{'url': url},
          ) ??
          '';
    } catch (_) {
      return '';
    }
  }

  void dispose() {
    _disposed = true;
    _pending.clear();
    _channel?.setMethodCallHandler(null);
    _channel = null;
  }
}

/// Embeds the Android native `SmartWebViewFactory` platform view with
/// cross-iframe stream interception & 3rd-party cookie support.
class SmartBrowserView extends StatelessWidget {
  final SmartBrowserController controller;
  final String initialUrl;
  final Map<String, String> initialHeaders;
  final List<String> allowedHosts;
  final List<String> allowedUrlSubstrings;
  final String? userAgent;
  final bool sniffingEnabled;
  final bool adBlockEnabled;

  const SmartBrowserView({
    super.key,
    required this.controller,
    required this.initialUrl,
    this.initialHeaders = const {},
    this.allowedHosts = const [],
    this.allowedUrlSubstrings = const [],
    this.userAgent,
    this.sniffingEnabled = true,
    this.adBlockEnabled = false,
  });

  static bool get isSupported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  @override
  Widget build(BuildContext context) {
    if (!isSupported) return const SizedBox.shrink();
    return AndroidView(
      viewType: 'top.xcomix.app/smart_webview',
      creationParamsCodec: const StandardMessageCodec(),
      creationParams: <String, dynamic>{
        'initialUrl': initialUrl,
        'initialHeaders': initialHeaders,
        'allowedHosts': allowedHosts,
        'allowedUrlSubstrings': allowedUrlSubstrings,
        if (userAgent != null && userAgent!.isNotEmpty) 'userAgent': userAgent,
        'sniffingEnabled': sniffingEnabled,
        'adBlockEnabled': adBlockEnabled,
      },
      onPlatformViewCreated: controller.attach,
    );
  }
}

/// UC Browser / 1DM-style bottom sheet listing all detected unencrypted video
/// streams and subtitle tracks so the user can switch or pick manually.
Future<void> showSmartStreamPickerSheet({
  required BuildContext context,
  required List<DetectedMediaStream> streams,
  required List<DetectedSubtitleTrack> subtitles,
  required String activeStreamUrl,
  required bool usingSmartPlayer,
  required ValueChanged<DetectedMediaStream> onPickStream,
  VoidCallback? onOpenWebPlayer,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: XcomixTheme.background2,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
    ),
    builder: (ctx) => SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(ctx).height * 0.72,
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
                  Row(
                    children: [
                      const Icon(Icons.bolt_rounded,
                          color: XcomixTheme.violet, size: 20),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          'Detected Streams (${streams.length})',
                          style: XcomixTheme.titleMedium,
                        ),
                      ),
                      if (usingSmartPlayer && onOpenWebPlayer != null)
                        TextButton.icon(
                          onPressed: () {
                            Navigator.pop(ctx);
                            onOpenWebPlayer();
                          },
                          icon: const Icon(Icons.public_rounded, size: 16),
                          label: const Text('Web Player'),
                        ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  const Text(
                    'Cross-frame observer captures unencrypted HLS/MP4 & subtitles. DRM-protected streams stay in the site player.',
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
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 18),
                children: [
                  if (streams.isEmpty)
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: Colors.white.withOpacity(0.03),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: XcomixTheme.glassBorder),
                      ),
                      child: const Text(
                        'No direct stream captured yet. Start playing the video for a few seconds and reopen this list.',
                        style: TextStyle(
                          color: XcomixTheme.dimText,
                          fontSize: 12.5,
                        ),
                      ),
                    )
                  else
                    for (final s in streams)
                      Builder(
                        builder: (_) {
                          final isActive =
                              usingSmartPlayer && s.url == activeStreamUrl;
                          final sourceLabel = switch (s.sourceTag) {
                            'native' => 'Browser',
                            'native-hls' => 'Browser · HLS',
                            'native-dash' => 'Browser · DASH',
                            'native-video' => 'Browser · Video',
                            'extm3u' => 'EXTM3U',
                            'mpd' => 'DASH Manifest',
                            'json' => 'API Config',
                            'script' => 'Page Script',
                            'ct' => 'Header',
                            'perfobs' || 'perf' => 'Network',
                            'dom' => 'Video Tag',
                            _ => 'Page',
                          };
                          final badgeColor = s.isDash
                              ? const Color(0xFFE3B341)
                              : (s.isHls
                                  ? XcomixTheme.violet
                                  : const Color(0xFF3FBF7F));
                          return Container(
                            margin: const EdgeInsets.only(bottom: 8),
                            decoration: BoxDecoration(
                              color: isActive
                                  ? XcomixTheme.violet.withOpacity(0.14)
                                  : Colors.white.withOpacity(0.03),
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                color: isActive
                                    ? XcomixTheme.violet.withOpacity(0.70)
                                    : XcomixTheme.glassBorder,
                              ),
                            ),
                            child: ListTile(
                              dense: true,
                              leading: Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 5),
                                decoration: BoxDecoration(
                                  color: badgeColor.withOpacity(0.16),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(
                                  s.formatLabel,
                                  style: TextStyle(
                                    color: badgeColor,
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w900,
                                  ),
                                ),
                              ),
                              title: Row(
                                children: [
                                  Flexible(
                                    child: Text(
                                      '${s.langLabel.isNotEmpty ? '${s.langLabel} · ' : ''}${s.qualityHint}${s.hostLabel.isNotEmpty ? ' · ${s.hostLabel}' : ''}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: isActive
                                            ? XcomixTheme.violet
                                            : XcomixTheme.text,
                                        fontWeight: FontWeight.w800,
                                        fontSize: 13,
                                      ),
                                    ),
                                  ),
                                  if (s.langCode.isNotEmpty) ...[
                                    const SizedBox(width: 6),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 5, vertical: 1.5),
                                      decoration: BoxDecoration(
                                        color: const Color(0xFF3FBF7F)
                                            .withOpacity(0.16),
                                        borderRadius: BorderRadius.circular(5),
                                      ),
                                      child: Text(
                                        s.langCode.toUpperCase(),
                                        style: const TextStyle(
                                          color: Color(0xFF3FBF7F),
                                          fontSize: 9.5,
                                          fontWeight: FontWeight.w900,
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                              subtitle: Text(
                                '$sourceLabel${s.cookie.isNotEmpty ? ' · Session Cookie' : ''}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: XcomixTheme.dimText,
                                  fontSize: 11,
                                ),
                              ),
                              trailing: isActive
                                  ? const Icon(Icons.play_circle_filled_rounded,
                                      color: XcomixTheme.violet, size: 22)
                                  : const Icon(Icons.play_arrow_rounded,
                                      color: Colors.white70, size: 22),
                              onTap: () {
                                Navigator.pop(ctx);
                                onPickStream(s);
                              },
                            ),
                          );
                        },
                      ),
                  if (subtitles.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Text(
                        'CAPTURED SUBTITLES (${subtitles.length})',
                        style: const TextStyle(
                          color: XcomixTheme.dimText,
                          fontSize: 10.5,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 1.0,
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    for (final sub in subtitles)
                      Container(
                        margin: const EdgeInsets.only(bottom: 6),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 8),
                        decoration: BoxDecoration(
                          color: Colors.white.withOpacity(0.03),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: XcomixTheme.glassBorder),
                        ),
                        child: Row(
                          children: [
                            const Icon(Icons.subtitles_rounded,
                                color: XcomixTheme.violet, size: 16),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                sub.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: XcomixTheme.text,
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            Text(
                              Uri.tryParse(sub.url)
                                      ?.host
                                      .replaceFirst('www.', '') ??
                                  '',
                              style: const TextStyle(
                                color: XcomixTheme.dimText,
                                fontSize: 10.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

/// Custom XCOMIX Smart Loading Curtain shown over the player area until a real
/// video stream actually starts playing frames (hiding ad flashes, blank loads,
/// and third-party chrome). Always provides `Show Web Player` & `Next Server`
/// escape hatches so users are never stuck on DRM or verification embeds.
class SmartLoadingCurtain extends StatelessWidget {
  final bool visible;
  final String title;
  final String serverName;
  final String stageLabel;
  final int activeStep; // 0 = Find, 1 = Filter, 2 = Play
  final String? backdropUrl;
  final VoidCallback? onShowWebPlayer;
  final VoidCallback? onNextServer;

  const SmartLoadingCurtain({
    super.key,
    required this.visible,
    required this.title,
    this.serverName = '',
    this.stageLabel = 'Finding stream…',
    this.activeStep = 0,
    this.backdropUrl,
    this.onShowWebPlayer,
    this.onNextServer,
  });

  @override
  Widget build(BuildContext context) {
    final bgUrl = (backdropUrl ?? '').trim();
    return IgnorePointer(
      ignoring: !visible,
      child: AnimatedOpacity(
        opacity: visible ? 1.0 : 0.0,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic,
        child: Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                Color(0xFF060814),
                Color(0xFF0B1022),
                Color(0xFF070A16),
              ],
            ),
          ),
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (bgUrl.startsWith('http'))
                Opacity(
                  opacity: 0.22,
                  child: Image.network(
                    bgUrl,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                  ),
                ),
              DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: Alignment.center,
                    radius: 0.9,
                    colors: [
                      XcomixTheme.violet.withOpacity(0.14),
                      const Color(0xEB070812),
                    ],
                  ),
                ),
              ),
              Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // Glowing cyan ring loader
                      Container(
                        width: 48,
                        height: 48,
                        padding: const EdgeInsets.all(6),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: const Color(0xCC060916),
                          border: Border.all(
                            color: XcomixTheme.violet.withOpacity(0.35),
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: XcomixTheme.violet.withOpacity(0.28),
                              blurRadius: 18,
                              spreadRadius: 1,
                            ),
                          ],
                        ),
                        child: const CircularProgressIndicator(
                          strokeWidth: 2.8,
                          color: XcomixTheme.violet,
                        ),
                      ),
                      const SizedBox(height: 11),
                      Text(
                        stageLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.2,
                        ),
                      ),
                      if (serverName.isNotEmpty || title.isNotEmpty) ...[
                        const SizedBox(height: 3),
                        Text(
                          serverName.isNotEmpty ? serverName : title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: Colors.white.withOpacity(0.68),
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                      const SizedBox(height: 10),
                      // 3-step stage progress row
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _stepChip('Find', 0),
                          _stepLine(activeStep >= 1),
                          _stepChip('Filter', 1),
                          _stepLine(activeStep >= 2),
                          _stepChip('Play', 2),
                        ],
                      ),
                      if (onShowWebPlayer != null || onNextServer != null) ...[
                        const SizedBox(height: 12),
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          alignment: WrapAlignment.center,
                          children: [
                            if (onShowWebPlayer != null)
                              InkWell(
                                onTap: onShowWebPlayer,
                                borderRadius: BorderRadius.circular(999),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 11, vertical: 5),
                                  decoration: BoxDecoration(
                                    color: Colors.white.withOpacity(0.08),
                                    borderRadius: BorderRadius.circular(999),
                                    border: Border.all(
                                      color: Colors.white.withOpacity(0.20),
                                    ),
                                  ),
                                  child: const Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(Icons.public_rounded,
                                          size: 13, color: Colors.white),
                                      SizedBox(width: 5),
                                      Text(
                                        'Show Web Player',
                                        style: TextStyle(
                                          color: Colors.white,
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            if (onNextServer != null)
                              InkWell(
                                onTap: onNextServer,
                                borderRadius: BorderRadius.circular(999),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 11, vertical: 5),
                                  decoration: BoxDecoration(
                                    color: XcomixTheme.violet.withOpacity(0.14),
                                    borderRadius: BorderRadius.circular(999),
                                    border: Border.all(
                                      color: XcomixTheme.violet.withOpacity(0.45),
                                    ),
                                  ),
                                  child: const Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(Icons.skip_next_rounded,
                                          size: 14, color: XcomixTheme.violet),
                                      SizedBox(width: 4),
                                      Text(
                                        'Next option',
                                        style: TextStyle(
                                          color: XcomixTheme.violet,
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w800,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _stepChip(String label, int step) {
    final done = activeStep > step;
    final current = activeStep == step;
    final color = (done || current) ? XcomixTheme.violet : Colors.white38;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 7,
          height: 7,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: done
                ? XcomixTheme.violet
                : (current ? XcomixTheme.violet.withOpacity(0.85) : Colors.white24),
            boxShadow: current
                ? [
                    BoxShadow(
                      color: XcomixTheme.violet.withOpacity(0.6),
                      blurRadius: 6,
                    ),
                  ]
                : null,
          ),
        ),
        const SizedBox(width: 4),
        Text(
          label,
          style: TextStyle(
            color: color,
            fontSize: 10,
            fontWeight: current ? FontWeight.w800 : FontWeight.w600,
          ),
        ),
      ],
    );
  }

  Widget _stepLine(bool lit) {
    return Container(
      width: 18,
      height: 1.5,
      margin: const EdgeInsets.symmetric(horizontal: 6),
      color: lit ? XcomixTheme.violet.withOpacity(0.65) : Colors.white12,
    );
  }
}
