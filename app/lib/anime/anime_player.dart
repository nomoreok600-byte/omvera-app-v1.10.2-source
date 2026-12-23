// In-app anime player (v1.9.6+):
// - Plays XCOMIX HLS (.m3u8) and direct MP4 streams inside a same-origin
//   WebView with hls.js, WebVTT subtitles, Sub/Dub + server switching,
//   Skip Intro/Outro (manual & auto), auto-next episode, next-episode
//   preloading, and advanced player settings (quality, speed, video fit,
//   subtitle sizing, automation toggles).
// - Preserves YouTube IFrame API playback + embed-blocked fallback for
//   trailers & YouTube items.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

import '../comments.dart';
import '../fx.dart';
import '../player_controls.dart';
import '../theme.dart';
import 'anime_api.dart';
import 'anime_detail.dart';
import 'anime_library.dart';
import 'anime_local_proxy.dart';
import 'anime_models.dart';
import 'anime_widgets.dart';

/// Mobile Chrome UA without the WebView "; wv" marker — YouTube
/// restricts playback for WebView user agents (v1.9.4 fix).
const String kAnimePlayerUserAgent =
    'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36';

/// Origin presented to the IFrame API.
const String kAnimePlayerOrigin = 'https://xcomix.top';

/// Persisted advanced settings for the anime player.
class AnimePlayerSettings {
  final double playbackSpeed;
  final String videoFit; // 'contain' | 'cover' | 'fill'
  final int preferredQuality; // -1 = Auto, else height e.g. 1080, 720, 480
  final bool autoPlayNext;
  final bool autoSkipIntroOutro;
  final bool preloadNextEpisode;
  final int subtitleSize; // px: 14, 16, 18, 22

  const AnimePlayerSettings({
    this.playbackSpeed = 1.0,
    this.videoFit = 'contain',
    this.preferredQuality = -1,
    this.autoPlayNext = true,
    this.autoSkipIntroOutro = false,
    this.preloadNextEpisode = true,
    this.subtitleSize = 16,
  });

  AnimePlayerSettings copyWith({
    double? playbackSpeed,
    String? videoFit,
    int? preferredQuality,
    bool? autoPlayNext,
    bool? autoSkipIntroOutro,
    bool? preloadNextEpisode,
    int? subtitleSize,
  }) =>
      AnimePlayerSettings(
        playbackSpeed: playbackSpeed ?? this.playbackSpeed,
        videoFit: videoFit ?? this.videoFit,
        preferredQuality: preferredQuality ?? this.preferredQuality,
        autoPlayNext: autoPlayNext ?? this.autoPlayNext,
        autoSkipIntroOutro: autoSkipIntroOutro ?? this.autoSkipIntroOutro,
        preloadNextEpisode: preloadNextEpisode ?? this.preloadNextEpisode,
        subtitleSize: subtitleSize ?? this.subtitleSize,
      );

  static const _kPrefix = 'xcomix_anime_player_';

  static Future<AnimePlayerSettings> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return AnimePlayerSettings(
        playbackSpeed: prefs.getDouble('${_kPrefix}speed') ?? 1.0,
        videoFit: prefs.getString('${_kPrefix}fit') ?? 'contain',
        preferredQuality: prefs.getInt('${_kPrefix}quality') ?? -1,
        autoPlayNext: prefs.getBool('${_kPrefix}auto_next') ?? true,
        autoSkipIntroOutro: prefs.getBool('${_kPrefix}auto_skip') ?? false,
        preloadNextEpisode: prefs.getBool('${_kPrefix}preload') ?? true,
        subtitleSize: prefs.getInt('${_kPrefix}sub_size') ?? 16,
      );
    } catch (_) {
      return const AnimePlayerSettings();
    }
  }

  Future<void> save() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await Future.wait([
        prefs.setDouble('${_kPrefix}speed', playbackSpeed),
        prefs.setString('${_kPrefix}fit', videoFit),
        prefs.setInt('${_kPrefix}quality', preferredQuality),
        prefs.setBool('${_kPrefix}auto_next', autoPlayNext),
        prefs.setBool('${_kPrefix}auto_skip', autoSkipIntroOutro),
        prefs.setBool('${_kPrefix}preload', preloadNextEpisode),
        prefs.setInt('${_kPrefix}sub_size', subtitleSize),
      ]);
    } catch (e) { debugPrint('ignored error: $e'); }
  }

  String get fitLabel => switch (videoFit) {
        'cover' => 'Zoom / Fill',
        'fill' => 'Stretch',
        _ => 'Fit',
      };

  String get qualityLabel =>
      preferredQuality > 0 ? '${preferredQuality}p' : 'Auto';
}

class _HlsQualityLevel {
  final int index;
  final int height;
  final int bitrate;
  const _HlsQualityLevel({
    required this.index,
    required this.height,
    required this.bitrate,
  });

  String get label => height > 0
      ? '${height}p'
      : (bitrate > 0 ? '${(bitrate / 1000).round()}k' : 'Stream ${index + 1}');
}

/// IFrame API embed page (pure, unit-tested).
String buildYoutubeEmbedHtml(String videoId, int startSec) => '''
<!DOCTYPE html><html><head>
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="referrer" content="strict-origin-when-cross-origin">
<style>html,body{margin:0;padding:0;background:#000;height:100%}
#player{width:100%;height:100%}</style></head>
<body><div id="player"></div>
<script src="https://www.youtube.com/iframe_api"></script>
<script>
var player;
function onYouTubeIframeAPIReady(){
  player = new YT.Player('player',{
    host:'https://www.youtube.com',
    videoId:'$videoId',
    playerVars:{autoplay:1,playsinline:1,rel:0,fs:1,modestbranding:1,
      enablejsapi:1,origin:'$kAnimePlayerOrigin',start:$startSec},
    events:{
      onReady:function(e){e.target.playVideo();},
      onError:function(e){
        try{XcomixPlayer.postMessage('error:'+e.data);}catch(err){}
      }
    }
  });
  setInterval(function(){
    try{
      if(player && player.getCurrentTime){
        XcomixPlayer.postMessage('pos:'+Math.floor(player.getCurrentTime()));
      }
    }catch(e){}
  },5000);
}
</script></body></html>''';

/// Builds a responsive full-bleed embed wrapper HTML (unit-tested & fallback).
String buildEmbedPlayerHtml(String embedUrl) {
  final safeUrl = const HtmlEscape(HtmlEscapeMode.attribute).convert(embedUrl);
  return '''
<!DOCTYPE html><html><head>
<meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1">
<meta name="referrer" content="no-referrer-when-downgrade">
<style>
html,body{margin:0;padding:0;background:#000;height:100%;width:100%;overflow:hidden}
iframe{border:0;width:100%;height:100%;background:#000;display:block}
</style></head><body>
<iframe id="embedFrame" src="$safeUrl" allowfullscreen allow="autoplay; fullscreen; encrypted-media; picture-in-picture; accelerometer; gyroscope" referrerpolicy="no-referrer-when-downgrade"></iframe>
<script>
(function(){
  function notify(msg){
    try{ if(window.XcomixPlayer) XcomixPlayer.postMessage(msg); }catch(e){}
  }
  var fr = document.getElementById('embedFrame');
  fr.addEventListener('load', function(){ notify('ready'); });
  fr.addEventListener('error', function(){ notify('hls_error:embed load failed'); });
})();
</script></body></html>''';
}

/// Same-origin HTML5 + hls.js + native player page with custom touch HUD
/// (tap controls, double-tap +/-10s seek, scrub bar, lock toggle), WebVTT
/// subtitles, CORS-safe loading, multi-CDN hls.js + native fallback, resume seek,
/// playback speed, video fit, dynamic subtitle sizing, HLS quality switching,
/// duration reporting, and Skip Intro/Outro hooks.
String buildHlsPlayerHtml({
  required String streamUrl,
  required bool isHls,
  bool isDash = false,
  int startSec = 0,
  List<({String label, String url, bool isDefault})> subtitles = const [],
  double initialSpeed = 1.0,
  String initialFit = 'contain',
  int initialSubtitleSize = 16,
  int preferredQualityHeight = -1,
  String preferredAudioLang = '',
}) {
  final tracksJson = jsonEncode([
    for (final s in subtitles)
      {'label': s.label, 'url': s.url, 'default': s.isDefault},
  ]);
  final streamJson = jsonEncode(streamUrl);
  final safeFit = switch (initialFit) {
    'cover' => 'cover',
    'fill' => 'fill',
    _ => 'contain',
  };
  final safeSpeed = initialSpeed.clamp(0.25, 3.0);
  final safeSubSize = initialSubtitleSize.clamp(12, 32);
  return '''
<!DOCTYPE html><html><head>
<meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no">
<style>
*{box-sizing:border-box;-webkit-tap-highlight-color:transparent;user-select:none}
html,body{margin:0;padding:0;background:#000;height:100%;width:100%;overflow:hidden;font-family:-apple-system,BlinkMacSystemFont,Segoe UI,Roboto,sans-serif;color:#fff}
#wrap{position:relative;width:100%;height:100%;background:#000}
video{width:100%;height:100%;background:#000;object-fit:$safeFit;display:block}
video::-webkit-media-controls,video::-webkit-media-controls-enclosure,video::-webkit-media-controls-panel{display:none!important;opacity:0!important;pointer-events:none!important}
#hud{position:absolute;inset:0;display:flex;flex-direction:column;justify-content:space-between;background:linear-gradient(180deg,rgba(7,8,18,.55) 0%,rgba(7,8,18,.15) 45%,rgba(7,8,18,.82) 100%);opacity:0;pointer-events:none;transition:opacity .22s ease}
#hud.open{opacity:1;pointer-events:auto}
#topRow{display:flex;justify-content:flex-end;align-items:center;padding:8px 10px;gap:8px;transition:padding .2s ease}
#wrap.fs-mode #topRow{padding:58px 14px 4px}
#centerRow{display:flex;align-items:center;justify-content:center;gap:28px}
.cbtn{background:rgba(10,14,26,.65);border:1px solid rgba(255,255,255,.18);color:#fff;border-radius:999px;display:flex;align-items:center;justify-content:center;cursor:pointer;backdrop-filter:blur(6px)}
.cbtn.sm{width:42px;height:42px;font-size:12px;font-weight:800}
.cbtn.play{width:58px;height:58px;background:rgba(124,108,240,.92);color:#0B0D1A;border-color:transparent}
.ibtn{background:rgba(10,14,26,.65);border:1px solid rgba(255,255,255,.16);color:#fff;border-radius:999px;padding:5px 10px;font-size:11px;font-weight:700;cursor:pointer}
#bottomRow{padding:6px 12px 10px;display:flex;flex-direction:column;gap:4px}
#scrubWrap{position:relative;height:22px;display:flex;align-items:center;cursor:pointer;touch-action:none}
#trackBg{position:relative;width:100%;height:4px;background:rgba(255,255,255,.22);border-radius:999px;overflow:visible}
#bufBar{position:absolute;left:0;top:0;height:100%;width:0%;background:rgba(255,255,255,.42);border-radius:999px}
#progBar{position:absolute;left:0;top:0;height:100%;width:0%;background:#7C6CF0;border-radius:999px}
#thumb{position:absolute;top:50%;left:0%;width:13px;height:13px;border-radius:50%;background:#7C6CF0;transform:translate(-50%,-50%);box-shadow:0 0 8px rgba(124,108,240,.8)}
#timeRow{display:flex;justify-content:space-between;align-items:center;font-size:11.5px;font-weight:700;color:#E2E8F0;padding-right:48px}
#spinner{position:absolute;left:50%;top:50%;transform:translate(-50%,-50%);width:38px;height:38px;border:3px solid rgba(255,255,255,.2);border-top-color:#7C6CF0;border-radius:50%;animation:spin .8s linear infinite;display:none;pointer-events:none}
#spinner.on{display:block}
#seekToast{position:absolute;top:50%;transform:translateY(-50%);background:rgba(7,8,18,.78);border:1px solid rgba(124,108,240,.55);padding:6px 12px;border-radius:999px;font-size:12.5px;font-weight:800;color:#7C6CF0;opacity:0;pointer-events:none;transition:opacity .2s}
#seekToast.left{left:14%}
#seekToast.right{right:14%}
#seekToast.show{opacity:1}
#lockPill{position:absolute;left:10px;top:10px;display:none;z-index:5}
#wrap.fs-mode #lockPill{left:14px;top:60px}
#lockPill.show{display:block}
#dimmer{position:absolute;inset:0;background:#000;opacity:0;pointer-events:none;z-index:2;transition:opacity .08s linear}
#gesturePill{position:absolute;left:50%;top:22%;transform:translateX(-50%);background:rgba(7,8,18,.86);border:1px solid rgba(124,108,240,.6);color:#fff;padding:7px 14px;border-radius:999px;font-size:12.5px;font-weight:800;letter-spacing:.2px;opacity:0;pointer-events:none;z-index:6;transition:opacity .15s;white-space:nowrap;backdrop-filter:blur(6px)}
#gesturePill.show{opacity:1}
#boostPill{position:absolute;left:50%;top:12px;transform:translateX(-50%);background:rgba(124,108,240,.94);color:#0B0D1A;padding:5px 12px;border-radius:999px;font-size:11.5px;font-weight:900;opacity:0;pointer-events:none;z-index:6;transition:opacity .15s;box-shadow:0 0 14px rgba(124,108,240,.45)}
#boostPill.show{opacity:1}
#unmutePill{position:absolute;left:50%;top:12px;transform:translateX(-50%);background:rgba(7,8,18,.88);border:1px solid rgba(124,108,240,.75);color:#7C6CF0;padding:6px 14px;border-radius:999px;font-size:11.5px;font-weight:800;display:none;z-index:7;cursor:pointer;backdrop-filter:blur(6px)}
#unmutePill.show{display:block}
#scrubTip{position:absolute;bottom:28px;left:0%;transform:translateX(-50%);background:rgba(7,8,18,.88);border:1px solid rgba(124,108,240,.55);color:#7C6CF0;padding:2px 7px;border-radius:6px;font-size:11px;font-weight:800;display:none;pointer-events:none}
#scrubTip.show{display:block}
#subOverlay{position:absolute;left:5%;right:5%;bottom:7%;text-align:center;pointer-events:none;z-index:4;transition:bottom .2s ease}
#hud.open ~ #subOverlay, #wrap.hud-open #subOverlay{bottom:18%}
#subText{display:inline-block;max-width:92%;padding:3px 10px;border-radius:6px;background:rgba(7,8,18,0.78);color:#fff;font-size:${safeSubSize}px;font-weight:700;line-height:1.35;text-shadow:0 1px 4px rgba(0,0,0,0.95);white-space:pre-line;word-break:break-word}
#subText:empty{display:none}
.hud-right{display:flex;align-items:center;gap:6px;flex-wrap:nowrap}
.ibtn.accent{border-color:rgba(124,108,240,.6);color:#7C6CF0}
.ibtn.hide{display:none}
#audioMenu{position:absolute;top:46px;right:10px;min-width:168px;max-width:240px;max-height:62%;overflow-y:auto;background:rgba(10,14,26,.96);border:1px solid rgba(124,108,240,.45);border-radius:12px;padding:6px;display:none;z-index:8;backdrop-filter:blur(10px);box-shadow:0 8px 28px rgba(0,0,0,.6)}
#wrap.fs-mode #audioMenu{top:96px;right:14px}
#audioMenu.open{display:block}
.am-title{font-size:10px;font-weight:800;letter-spacing:.8px;color:#94A3B8;padding:4px 8px 6px;text-transform:uppercase}
.am-item{display:flex;align-items:center;justify-content:space-between;width:100%;background:transparent;border:0;color:#E2E8F0;padding:8px 10px;border-radius:8px;font-size:12px;font-weight:700;cursor:pointer;text-align:left}
.am-item:active{background:rgba(255,255,255,.08)}
.am-item.active{background:rgba(124,108,240,.18);color:#7C6CF0}
.am-code{font-size:9.5px;font-weight:900;opacity:.85;margin-left:8px}
@keyframes spin{to{transform:translate(-50%,-50%) rotate(360deg)}}
</style>
<style id="xcomix-cue-style">
video::cue{background:rgba(7,8,18,0.78);color:#fff;font-size:${safeSubSize}px}
#subText{font-size:${safeSubSize}px}
</style>
</head><body>
<div id="wrap">
  <video id="v" playsinline autoplay preload="auto"></video>
  <div id="dimmer"></div>
  <div id="spinner" class="on"></div>
  <div id="subOverlay"><span id="subText"></span></div>
  <div id="gesturePill"></div>
  <div id="boostPill">2× Speed</div>
  <button id="unmutePill" type="button">Tap to unmute</button>
  <div id="seekToast"></div>
  <button id="lockPill" class="ibtn" type="button">Unlock</button>
  <div id="audioMenu"></div>
  <div id="hud" class="open">
    <div id="topRow">
      <button id="audioBtn" class="ibtn hide accent" type="button">Audio</button>
      <button id="ccBtn" class="ibtn hide" type="button">CC</button>
      <button id="qualBtn" class="ibtn hide" type="button">Auto</button>
      <button id="speedBtn" class="ibtn" type="button">1x</button>
      <button id="fitBtn" class="ibtn" type="button">Fit</button>
      <button id="muteBtn" class="ibtn" type="button">Sound</button>
      <button id="lockBtn" class="ibtn" type="button">Lock</button>
    </div>
    <div id="centerRow">
      <button id="rewBtn" class="cbtn sm" type="button">-10s</button>
      <button id="playBtn" class="cbtn play" type="button" aria-label="Play or Pause">&#10074;&#10074;</button>
      <button id="fwdBtn" class="cbtn sm" type="button">+10s</button>
    </div>
    <div id="bottomRow">
      <div id="scrubWrap">
        <div id="scrubTip">00:00</div>
        <div id="trackBg">
          <div id="bufBar"></div>
          <div id="progBar"></div>
          <div id="thumb"></div>
        </div>
      </div>
      <div id="timeRow">
        <span id="curTime">00:00</span>
        <span id="durTime">00:00</span>
      </div>
    </div>
  </div>
</div>
<script>
(function(){
  var wrap = document.getElementById('wrap');
  var video = document.getElementById('v');
  // Replace Android WebView's giant grey play-button default video poster
  // with a 1x1 obsidian dark pixel while keeping the <video> tag clean.
  try{ video.poster = 'data:image/gif;base64,R0lGODlhAQABAIAAAAUEBAAAACwAAAAAAQABAAACAkQBADs='; }catch(e){}
  var hud = document.getElementById('hud');
  var spinner = document.getElementById('spinner');
  var playBtn = document.getElementById('playBtn');
  var rewBtn = document.getElementById('rewBtn');
  var fwdBtn = document.getElementById('fwdBtn');
  var muteBtn = document.getElementById('muteBtn');
  var lockBtn = document.getElementById('lockBtn');
  var lockPill = document.getElementById('lockPill');
  var speedBtn = document.getElementById('speedBtn');
  var fitBtn = document.getElementById('fitBtn');
  var qualBtn = document.getElementById('qualBtn');
  var ccBtn = document.getElementById('ccBtn');
  var audioBtn = document.getElementById('audioBtn');
  var audioMenu = document.getElementById('audioMenu');
  var dimmer = document.getElementById('dimmer');
  var gesturePill = document.getElementById('gesturePill');
  var boostPill = document.getElementById('boostPill');
  var unmutePill = document.getElementById('unmutePill');
  var scrubTip = document.getElementById('scrubTip');
  var scrubWrap = document.getElementById('scrubWrap');
  var bufBar = document.getElementById('bufBar');
  var progBar = document.getElementById('progBar');
  var thumb = document.getElementById('thumb');
  var curTimeEl = document.getElementById('curTime');
  var durTimeEl = document.getElementById('durTime');
  var seekToast = document.getElementById('seekToast');
  var subTextEl = document.getElementById('subText');
  var parsedCuesByTrack = {};
  var activeSubIdx = -1;
  var hlsSubCount = 0;

  var streamUrl = $streamJson;
  var isHls = ${isHls ? 'true' : 'false'};
  var isDash = ${isDash ? 'true' : 'false'};
  var startSec = $startSec;
  var tracks = $tracksJson;
  var preferredHeight = $preferredQualityHeight;
  var preferredAudioLang = ${jsonEncode(preferredAudioLang.trim().toLowerCase())};
  var currentSpeed = $safeSpeed;
  var currentFit = ${jsonEncode(safeFit)};
  var levelsList = [];
  var activeLevelIdx = -1;
  var audioTracksList = [];
  var activeAudioIdx = -1;
  var autoAudioApplied = false;
  var brightness = 1.0;
  var hls = null;
  var dashPlayer = null;
  var seekDone = false;
  var readyFired = false;
  var playingFired = false;
  var autoplayBlocked = false;
  var startupStallTimer = null;
  var nativeFallbackTried = false;
  var corsRetried = false;
  var locked = false;
  var hudTimer = null;
  var toastTimer = null;
  var gestureTimer = null;
  var lastTapTime = 0;
  var singleTapTimer = null;
  var dragging = false;
  var lastProgTime = 0;
  var stallCount = 0;

  function notify(msg){
    try{ if(window.XcomixPlayer) XcomixPlayer.postMessage(msg); }catch(e){}
  }

  function showGesture(text){
    if(!gesturePill) return;
    gesturePill.textContent = text;
    gesturePill.classList.add('show');
    clearTimeout(gestureTimer);
    gestureTimer = setTimeout(function(){ gesturePill.classList.remove('show'); }, 800);
  }

  var LANG_ALIASES = {
    en:'en',eng:'en',english:'en','en-us':'en','en-gb':'en',american:'en',british:'en',
    hi:'hi',hin:'hi',hindi:'hi','hi-in':'hi',hnd:'hi',
    bn:'bn',ben:'bn',bangla:'bn',bengali:'bn','bn-bd':'bn','bn-in':'bn',
    ta:'ta',tam:'ta',tamil:'ta',
    te:'te',tel:'te',telugu:'te',
    ml:'ml',mal:'ml',malayalam:'ml',
    kn:'kn',kan:'kn',kannada:'kn',
    mr:'mr',mar:'mr',marathi:'mr',
    pa:'pa',pan:'pa',punjabi:'pa',
    ur:'ur',urd:'ur',urdu:'ur',
    gu:'gu',guj:'gu',gujarati:'gu',
    ja:'ja',jp:'ja',jpn:'ja',japanese:'ja',
    ko:'ko',kor:'ko',korean:'ko',
    zh:'zh',zho:'zh',chi:'zh',chinese:'zh',mandarin:'zh',cantonese:'zh',
    es:'es',spa:'es',spanish:'es',espanol:'es',latino:'es',castellano:'es',
    fr:'fr',fra:'fr',fre:'fr',french:'fr',francais:'fr',
    de:'de',deu:'de',ger:'de',german:'de',deutsch:'de',
    it:'it',ita:'it',italian:'it',italiano:'it',
    pt:'pt',por:'pt',portuguese:'pt',portugues:'pt',
    ru:'ru',rus:'ru',russian:'ru',
    ar:'ar',ara:'ar',arabic:'ar',
    tr:'tr',tur:'tr',turkish:'tr',turkce:'tr',
    id:'id',ind:'id',indonesian:'id',bahasa:'id',
    th:'th',tha:'th',thai:'th',
    vi:'vi',vie:'vi',vietnamese:'vi',
    pl:'pl',pol:'pl',polish:'pl',
    nl:'nl',nld:'nl',dut:'nl',dutch:'nl',
    tl:'tl',fil:'tl',tgl:'tl',filipino:'tl',tagalog:'tl'
  };
  var LANG_NAMES = {
    en:'English',hi:'Hindi',bn:'Bangla',ta:'Tamil',te:'Telugu',ml:'Malayalam',
    kn:'Kannada',mr:'Marathi',pa:'Punjabi',ur:'Urdu',gu:'Gujarati',ja:'Japanese',
    ko:'Korean',zh:'Chinese',es:'Spanish',fr:'French',de:'German',it:'Italian',
    pt:'Portuguese',ru:'Russian',ar:'Arabic',tr:'Turkish',id:'Indonesian',
    th:'Thai',vi:'Vietnamese',pl:'Polish',nl:'Dutch',tl:'Filipino'
  };

  function normAudioLang(raw){
    if(!raw || typeof raw !== 'string') return '';
    var c = raw.trim().toLowerCase();
    if(!c || c === 'und' || c === 'unknown') return '';
    if(LANG_ALIASES[c]) return LANG_ALIASES[c];
    var base = c.split(/[-_\\s,\\/;|()]+/)[0];
    if(LANG_ALIASES[base]) return LANG_ALIASES[base];
    var keys = Object.keys(LANG_ALIASES);
    for(var i = 0; i < keys.length; i++){
      var k = keys[i];
      if(k.length >= 4 && c.indexOf(k) >= 0) return LANG_ALIASES[k];
    }
    return '';
  }

  function buildTrackInfo(t, i){
    var rawLang = String((t && (t.lang || t.language)) || '').trim();
    var rawName = String((t && (t.name || t.label || t.title)) || '').trim();
    var rawUrl = String((t && t.url) || '').trim();
    var code = normAudioLang(rawLang) || normAudioLang(rawName) || normAudioLang(rawUrl);
    var label = (code && LANG_NAMES[code]) ? LANG_NAMES[code] : (rawName || rawLang || ('Audio ' + (i + 1)));
    return { index: i, label: label, lang: code || rawLang, rawName: rawName };
  }

  function renderAudioMenu(){
    if(!audioMenu) return;
    audioMenu.innerHTML = '';
    if(audioTracksList.length < 2) return;
    var title = document.createElement('div');
    title.className = 'am-title';
    title.textContent = 'Audio Language';
    audioMenu.appendChild(title);
    audioTracksList.forEach(function(tr){
      var btn = document.createElement('button');
      btn.type = 'button';
      btn.className = 'am-item' + (tr.index === activeAudioIdx ? ' active' : '');
      var left = document.createElement('span');
      left.textContent = (tr.index === activeAudioIdx ? '✓ ' : '') + tr.label;
      btn.appendChild(left);
      if(tr.lang){
        var codeSpan = document.createElement('span');
        codeSpan.className = 'am-code';
        codeSpan.textContent = String(tr.lang).toUpperCase().slice(0, 3);
        btn.appendChild(codeSpan);
      }
      btn.addEventListener('click', function(e){
        e.stopPropagation();
        window.selectHlsAudioTrack(tr.index);
        audioMenu.classList.remove('open');
        showGesture('Audio: ' + tr.label);
        showHud(true);
      });
      audioMenu.appendChild(btn);
    });
  }

  function applyAudioTracks(rawTracks, getActiveIdx, switchFn){
    if(!Array.isArray(rawTracks) || rawTracks.length === 0) return;
    audioTracksList = rawTracks.map(buildTrackInfo);
    notify('hls_audio:' + JSON.stringify(audioTracksList.map(function(tr){
      return { index: tr.index, label: tr.label, lang: tr.lang };
    })));
    var curIdx = typeof getActiveIdx === 'function' ? getActiveIdx() : -1;
    var targetCode = normAudioLang(preferredAudioLang);
    if(!autoAudioApplied && targetCode && audioTracksList.length > 0){
      var match = audioTracksList.find(function(tr){
        return normAudioLang(tr.lang) === targetCode || normAudioLang(tr.label) === targetCode;
      });
      if(!match && (preferredAudioLang === 'original' || preferredAudioLang === 'orig')){
        match = audioTracksList.find(function(tr){
          return /orig/i.test(tr.rawName || '') || /orig/i.test(tr.label || '');
        });
      }
      if(match){
        autoAudioApplied = true;
        if(match.index !== curIdx){
          try{ switchFn(match.index); curIdx = match.index; }catch(e){}
        }
      }
    }
    if(curIdx >= 0){
      activeAudioIdx = curIdx;
      notify('hls_audio_sel:' + curIdx);
    } else if(audioTracksList.length > 0 && activeAudioIdx < 0){
      activeAudioIdx = 0;
    }
    syncQuickButtons();
    renderAudioMenu();
  }

  function syncQuickButtons(){
    if(speedBtn) speedBtn.textContent = (Math.abs(currentSpeed - Math.round(currentSpeed)) < 0.01 ? Math.round(currentSpeed) : currentSpeed) + 'x';
    if(fitBtn) fitBtn.textContent = currentFit === 'cover' ? 'Zoom' : (currentFit === 'fill' ? 'Fill' : 'Fit');
    if(audioBtn){
      if(audioTracksList.length > 1){
        audioBtn.classList.remove('hide');
        var act = audioTracksList.find(function(tr){ return tr.index === activeAudioIdx; });
        var code = act && act.lang ? String(act.lang).toUpperCase().slice(0, 3) : '';
        audioBtn.textContent = code ? ('Audio ' + code) : 'Audio';
      } else {
        audioBtn.classList.add('hide');
        if(audioMenu) audioMenu.classList.remove('open');
      }
    }
    if(qualBtn){
      if(levelsList.length > 0){
        qualBtn.classList.remove('hide');
        if(activeLevelIdx < 0) qualBtn.textContent = 'Auto';
        else {
          var found = levelsList.find(function(l){ return l.index === activeLevelIdx; });
          qualBtn.textContent = found && found.height > 0 ? (found.height + 'p') : 'Auto';
        }
      } else {
        qualBtn.classList.add('hide');
      }
    }
    var totalSubs = (Array.isArray(tracks) ? tracks.length : 0) + hlsSubCount;
    if(ccBtn){
      if(totalSubs > 0){
        ccBtn.classList.remove('hide');
        if(activeSubIdx >= 0) ccBtn.classList.add('accent');
        else ccBtn.classList.remove('accent');
        ccBtn.textContent = activeSubIdx >= 0 ? 'CC On' : 'CC';
      } else {
        ccBtn.classList.add('hide');
      }
    }
  }

  function fmt(s){
    if(!isFinite(s) || s < 0) return '00:00';
    var sec = Math.floor(s);
    var h = Math.floor(sec / 3600);
    var m = Math.floor((sec % 3600) / 60);
    var r = sec % 60;
    var mm = (m < 10 ? '0' : '') + m;
    var rr = (r < 10 ? '0' : '') + r;
    return h > 0 ? (h + ':' + mm + ':' + rr) : (mm + ':' + rr);
  }

  function updateHud(){
    var d = isFinite(video.duration) && video.duration > 0 ? video.duration : 0;
    var c = isFinite(video.currentTime) ? video.currentTime : 0;
    curTimeEl.textContent = fmt(c);
    durTimeEl.textContent = fmt(d);
    var pct = d > 0 ? Math.min(100, Math.max(0, (c / d) * 100)) : 0;
    progBar.style.width = pct + '%';
    thumb.style.left = pct + '%';
    try{
      if(d > 0 && video.buffered && video.buffered.length > 0){
        var bEnd = video.buffered.end(video.buffered.length - 1);
        bufBar.style.width = Math.min(100, (bEnd / d) * 100) + '%';
      }
    }catch(e){}
    playBtn.innerHTML = video.paused ? '&#9654;' : '&#10074;&#10074;';
    muteBtn.textContent = video.muted ? 'Muted' : 'Sound';
  }

  function showHud(autoHide){
    if(locked) return;
    hud.classList.add('open');
    wrap.classList.add('hud-open');
    clearTimeout(hudTimer);
    if(autoHide !== false && !video.paused){
      hudTimer = setTimeout(function(){
        hud.classList.remove('open');
        wrap.classList.remove('hud-open');
      }, 3500);
    }
  }

  function flashSeekToast(text, side){
    seekToast.textContent = text;
    seekToast.className = 'show ' + side;
    clearTimeout(toastTimer);
    toastTimer = setTimeout(function(){ seekToast.className = side; }, 650);
  }

  function parseVttTime(s){
    if(!s) return -1;
    var parts = s.trim().replace(',', '.').split(':');
    if(parts.length === 3){
      return parseFloat(parts[0])*3600 + parseFloat(parts[1])*60 + parseFloat(parts[2]);
    }
    if(parts.length === 2){
      return parseFloat(parts[0])*60 + parseFloat(parts[1]);
    }
    return -1;
  }

  function parseVtt(raw){
    var cues = [];
    if(!raw) return cues;
    var text = raw.replace(/^\\uFEFF/, '').replace(/\\r\\n/g, '\\n').replace(/\\r/g, '\\n');
    var blocks = text.split(/\\n{2,}/);
    for(var i = 0; i < blocks.length; i++){
      var lines = blocks[i].split('\\n');
      var timeIdx = -1;
      for(var j = 0; j < lines.length; j++){
        if(lines[j].indexOf('-->') >= 0){ timeIdx = j; break; }
      }
      if(timeIdx < 0) continue;
      var arrow = lines[timeIdx].split('-->');
      var start = parseVttTime(arrow[0]);
      var endPart = (arrow[1] || '').trim().split(/\\s+/)[0];
      var end = parseVttTime(endPart);
      if(start < 0 || end <= start) continue;
      var body = lines.slice(timeIdx + 1).join('\\n')
        .replace(/<[^>]+>/g, '')
        .replace(/\\{\\\\[^}]*\\}/g, '')
        .trim();
      if(body) cues.push({ start: start, end: end, text: body });
    }
    return cues;
  }

  function renderSubtitleCue(){
    if(!subTextEl) return;
    if(activeSubIdx < 0 || activeSubIdx >= tracks.length){
      subTextEl.textContent = '';
      return;
    }
    var cues = parsedCuesByTrack[activeSubIdx];
    if(!cues || cues.length === 0){
      subTextEl.textContent = '';
      return;
    }
    var now = video.currentTime || 0;
    var out = [];
    for(var i = 0; i < cues.length; i++){
      if(now >= cues[i].start && now <= cues[i].end){
        out.push(cues[i].text);
      } else if(cues[i].start > now + 1){
        break;
      }
    }
    subTextEl.textContent = out.join('\\n');
  }

  function loadSubtitleTrack(idx){
    if(idx < 0 || idx >= tracks.length) return;
    if(parsedCuesByTrack[idx]) { renderSubtitleCue(); return; }
    var t = tracks[idx];
    if(!t || !t.url) return;
    fetch(t.url, { credentials: 'omit' })
      .then(function(r){ return r.ok ? r.text() : ''; })
      .then(function(body){
        parsedCuesByTrack[idx] = parseVtt(body);
        if(activeSubIdx === idx) renderSubtitleCue();
      })
      .catch(function(){ parsedCuesByTrack[idx] = []; });
  }

  function attachSubtitles(){
    if(!Array.isArray(tracks) || tracks.length === 0) return;
    var defIdx = -1;
    tracks.forEach(function(t, idx){
      if(!t.url) return;
      if(t.default && defIdx < 0) defIdx = idx;
      loadSubtitleTrack(idx);
    });
    if(defIdx >= 0){
      activeSubIdx = defIdx;
      renderSubtitleCue();
    }
  }

  video.controls = false;
  try{ video.removeAttribute('controls'); }catch(e){}
  video.playbackRate = currentSpeed;
  attachSubtitles();
  syncQuickButtons();

  function applyStartSeek(){
    if(seekDone || startSec <= 0 || !isFinite(video.duration) || video.duration <= 0) return;
    seekDone = true;
    try{ video.currentTime = startSec; }catch(e){}
  }

  window.seekToVideo = function(sec){
    try{ video.currentTime = Math.max(0, Number(sec) || 0); video.play().catch(function(){}); updateHud(); renderSubtitleCue(); }catch(e){}
  };

  window.setPlaybackSpeed = function(rate){
    try{
      currentSpeed = Number(rate) || 1.0;
      video.playbackRate = currentSpeed;
      syncQuickButtons();
    }catch(e){}
  };

  window.setVideoFit = function(fit){
    try{
      currentFit = (fit === 'cover' || fit === 'fill') ? fit : 'contain';
      video.style.objectFit = currentFit;
      syncQuickButtons();
    }catch(e){}
  };

  window.setFullscreenMode = function(on){
    try{
      if(on) wrap.classList.add('fs-mode');
      else wrap.classList.remove('fs-mode');
    }catch(e){}
  };

  window.setSubtitleSize = function(px){
    try{
      var el = document.getElementById('xcomix-cue-style');
      var n = Number(px) || 16;
      if(el) el.textContent = 'video::cue{background:rgba(7,8,18,0.78);color:#fff;font-size:' + n + 'px} #subText{font-size:' + n + 'px}';
    }catch(e){}
  };

  window.setHlsLevel = function(idx){
    try{
      var n = Number(idx);
      activeLevelIdx = n;
      if(hls) hls.currentLevel = n;
      if(dashPlayer){
        dashPlayer.updateSettings({ streaming: { abr: { autoSwitchBitrate: { video: n < 0 } } } });
        if(n >= 0 && typeof dashPlayer.setQualityFor === 'function'){
          dashPlayer.setQualityFor('video', n);
        }
      }
      syncQuickButtons();
    }catch(e){}
  };

  window.selectSubtitleTrack = function(idx){
    try{
      var n = Number(idx);
      activeSubIdx = n;
      for(var i = 0; i < video.textTracks.length; i++){
        video.textTracks[i].mode = 'disabled';
      }
      if(n < 0){
        if(hls){ hls.subtitleTrack = -1; hls.subtitleDisplay = false; }
        if(dashPlayer && typeof dashPlayer.setTextTrack === 'function'){ dashPlayer.setTextTrack(-1); }
        if(subTextEl) subTextEl.textContent = '';
        syncQuickButtons();
        return;
      }
      if(n < tracks.length){
        if(hls){ hls.subtitleTrack = -1; hls.subtitleDisplay = false; }
        if(dashPlayer && typeof dashPlayer.setTextTrack === 'function'){ dashPlayer.setTextTrack(-1); }
        loadSubtitleTrack(n);
        renderSubtitleCue();
      } else if(hls && (n - tracks.length) < hlsSubCount){
        if(subTextEl) subTextEl.textContent = '';
        hls.subtitleTrack = n - tracks.length;
        hls.subtitleDisplay = true;
      } else if(dashPlayer && (n - tracks.length) < hlsSubCount && typeof dashPlayer.setTextTrack === 'function'){
        if(subTextEl) subTextEl.textContent = '';
        dashPlayer.setTextTrack(n - tracks.length);
      }
      syncQuickButtons();
    }catch(e){}
  };

  window.setPreferredAudioLang = function(lang){
    preferredAudioLang = String(lang || '').trim().toLowerCase();
    autoAudioApplied = false;
    var targetCode = normAudioLang(preferredAudioLang);
    if(!targetCode || audioTracksList.length === 0) return;
    var match = audioTracksList.find(function(tr){
      return normAudioLang(tr.lang) === targetCode || normAudioLang(tr.label) === targetCode;
    });
    if(match){
      autoAudioApplied = true;
      window.selectHlsAudioTrack(match.index);
    }
  };

  window.refreshAudioTracks = function(){
    try{
      if(hls && Array.isArray(hls.audioTracks) && hls.audioTracks.length > 0){
        applyAudioTracks(
          hls.audioTracks,
          function(){ return (typeof hls.audioTrack === 'number') ? hls.audioTrack : 0; },
          function(idx){ hls.audioTrack = idx; if('nextAudioTrack' in hls) hls.nextAudioTrack = idx; }
        );
      } else if(dashPlayer && typeof dashPlayer.getTracksFor === 'function'){
        var at = dashPlayer.getTracksFor('audio') || [];
        if(at.length > 0){
          var mapped = at.map(function(tr){
            var lbl = (tr && Array.isArray(tr.labels) && tr.labels.length > 0 && tr.labels[0].text) ? String(tr.labels[0].text) : '';
            return { lang: (tr && tr.lang) || '', name: lbl };
          });
          applyAudioTracks(
            mapped,
            function(){ var cur = dashPlayer.getCurrentTrackFor ? dashPlayer.getCurrentTrackFor('audio') : null; return cur ? at.indexOf(cur) : 0; },
            function(idx){ dashPlayer.setCurrentTrack(at[idx]); }
          );
        }
      } else if(video.audioTracks && video.audioTracks.length > 0){
        var nat = [];
        for(var ni = 0; ni < video.audioTracks.length; ni++){
          var nt = video.audioTracks[ni];
          nat.push({ lang: nt.language || '', name: nt.label || '' });
        }
        applyAudioTracks(
          nat,
          function(){ for(var k = 0; k < video.audioTracks.length; k++){ if(video.audioTracks[k].enabled) return k; } return 0; },
          function(idx){ for(var k = 0; k < video.audioTracks.length; k++){ video.audioTracks[k].enabled = (k === idx); } }
        );
      }
    }catch(e){}
  };

  window.selectHlsAudioTrack = function(idx){
    try{
      var n = Number(idx);
      if(hls && Array.isArray(hls.audioTracks) && n >= 0 && n < hls.audioTracks.length){
        hls.audioTrack = n;
        try{ if('nextAudioTrack' in hls) hls.nextAudioTrack = n; }catch(e){}
        activeAudioIdx = n;
        autoAudioApplied = true;
        // Brief seek nudge helps Android MSE flush old audio buffer cleanly.
        try{
          if(video.currentTime > 0.25 && !video.paused){
            var t = video.currentTime;
            video.currentTime = Math.max(0, t - 0.05);
          }
        }catch(e){}
        notify('hls_audio_sel:' + n);
        syncQuickButtons();
        renderAudioMenu();
      } else if(dashPlayer && typeof dashPlayer.getTracksFor === 'function'){
        var at = dashPlayer.getTracksFor('audio') || [];
        if(n >= 0 && n < at.length){
          dashPlayer.setCurrentTrack(at[n]);
          activeAudioIdx = n;
          autoAudioApplied = true;
          notify('hls_audio_sel:' + n);
          syncQuickButtons();
          renderAudioMenu();
        }
      } else if(video.audioTracks && video.audioTracks.length > 0 && n >= 0 && n < video.audioTracks.length){
        for(var i = 0; i < video.audioTracks.length; i++){
          video.audioTracks[i].enabled = (i === n);
        }
        activeAudioIdx = n;
        autoAudioApplied = true;
        notify('hls_audio_sel:' + n);
        syncQuickButtons();
        renderAudioMenu();
      }
    }catch(e){}
  };

  function emitDuration(){
    if(isFinite(video.duration) && video.duration > 0){
      notify('dur:' + Math.floor(video.duration));
      updateHud();
    }
  }

  function clearStartupStall(){
    if(startupStallTimer){
      clearTimeout(startupStallTimer);
      startupStallTimer = null;
    }
  }

  function armStartupStall(){
    clearStartupStall();
    startupStallTimer = setTimeout(function(){
      if(!playingFired && !autoplayBlocked && (video.currentTime || 0) < 0.25){
        spinner.classList.remove('on');
        notify('hls_error:stall_no_frame');
      }
    }, 6500);
  }

  function markPlaying(){
    if(playingFired) return;
    playingFired = true;
    autoplayBlocked = false;
    clearStartupStall();
    spinner.classList.remove('on');
    notify('playing');
  }

  function safeAutoPlay(){
    try{
      var p = video.play();
      if(p && typeof p.then === 'function'){
        p.then(function(){
          autoplayBlocked = false;
          if(video.muted && unmutePill) unmutePill.classList.add('show');
        }).catch(function(){
          // Retry muted once (strict autoplay policy fallback).
          try{
            video.muted = true;
            updateHud();
            var p2 = video.play();
            if(p2 && typeof p2.then === 'function'){
              p2.then(function(){
                autoplayBlocked = false;
                if(unmutePill) unmutePill.classList.add('show');
                notify('muted_auto:1');
              }).catch(function(){
                autoplayBlocked = true;
                clearStartupStall();
                spinner.classList.remove('on');
                showHud(false);
                notify('play_blocked');
              });
            }
          }catch(e2){
            autoplayBlocked = true;
            clearStartupStall();
            spinner.classList.remove('on');
            showHud(false);
            notify('play_blocked');
          }
        });
      }
    }catch(e){}
  }

  function markReady(){
    readyFired = true;
    notify('ready');
    showHud(true);
    syncQuickButtons();
    if(!playingFired) armStartupStall();
  }

  function destroyHls(){
    clearStartupStall();
    if(hls){
      try{ hls.destroy(); }catch(e){}
      hls = null;
    }
    if(dashPlayer){
      try{ dashPlayer.reset(); }catch(e){}
      dashPlayer = null;
    }
  }

  function startNativePlayback(){
    destroyHls();
    video.src = streamUrl;
    video.load();
    armStartupStall();
    safeAutoPlay();
  }

  if(unmutePill){
    unmutePill.addEventListener('click', function(e){
      e.stopPropagation();
      video.muted = false;
      unmutePill.classList.remove('show');
      updateHud();
      showHud(true);
    });
  }

  playBtn.addEventListener('click', function(e){
    e.stopPropagation();
    if(video.paused){
      autoplayBlocked = false;
      safeAutoPlay();
      showHud(true);
    } else {
      video.pause();
      showHud(false);
    }
    updateHud();
  });
  rewBtn.addEventListener('click', function(e){
    e.stopPropagation();
    window.seekToVideo((video.currentTime || 0) - 10);
    flashSeekToast('-10s', 'left');
    showHud(true);
  });
  fwdBtn.addEventListener('click', function(e){
    e.stopPropagation();
    window.seekToVideo((video.currentTime || 0) + 10);
    flashSeekToast('+10s', 'right');
    showHud(true);
  });
  muteBtn.addEventListener('click', function(e){
    e.stopPropagation();
    video.muted = !video.muted;
    if(!video.muted && unmutePill) unmutePill.classList.remove('show');
    updateHud();
    showHud(true);
  });
  lockBtn.addEventListener('click', function(e){
    e.stopPropagation();
    locked = true;
    hud.classList.remove('open');
    lockPill.classList.add('show');
  });
  lockPill.addEventListener('click', function(e){
    e.stopPropagation();
    locked = false;
    lockPill.classList.remove('show');
    showHud(true);
  });

  if(speedBtn){
    speedBtn.addEventListener('click', function(e){
      e.stopPropagation();
      var speeds = [0.75, 1.0, 1.25, 1.5, 2.0];
      var idx = speeds.findIndex(function(s){ return Math.abs(s - currentSpeed) < 0.02; });
      window.setPlaybackSpeed(speeds[(idx + 1) % speeds.length]);
      showGesture('Speed ' + speedBtn.textContent);
      showHud(true);
    });
  }
  if(fitBtn){
    fitBtn.addEventListener('click', function(e){
      e.stopPropagation();
      var fits = ['contain', 'cover', 'fill'];
      var idx = fits.indexOf(currentFit);
      window.setVideoFit(fits[(idx + 1) % fits.length]);
      showGesture(fitBtn.textContent);
      showHud(true);
    });
  }
  if(qualBtn){
    qualBtn.addEventListener('click', function(e){
      e.stopPropagation();
      if(!levelsList.length) return;
      var order = [-1].concat(levelsList.map(function(l){ return l.index; }));
      var idx = order.indexOf(activeLevelIdx);
      var next = order[(idx + 1) % order.length];
      window.setHlsLevel(next);
      showGesture('Quality: ' + qualBtn.textContent);
      showHud(true);
    });
  }
  if(audioBtn){
    audioBtn.addEventListener('click', function(e){
      e.stopPropagation();
      if(audioTracksList.length < 2 || !audioMenu) return;
      renderAudioMenu();
      audioMenu.classList.toggle('open');
      showHud(false);
    });
  }
  if(ccBtn){
    ccBtn.addEventListener('click', function(e){
      e.stopPropagation();
      var total = (Array.isArray(tracks) ? tracks.length : 0) + hlsSubCount;
      if(total <= 0) return;
      var next = activeSubIdx + 1 >= total ? -1 : activeSubIdx + 1;
      window.selectSubtitleTrack(next);
      var lbl = next < 0 ? 'Off' : (next < tracks.length ? (tracks[next].label || ('Sub ' + (next + 1))) : ('Embedded ' + (next - tracks.length + 1)));
      showGesture('Subtitles: ' + lbl);
      showHud(true);
    });
  }

  function scrubAt(clientX){
    var rect = scrubWrap.getBoundingClientRect();
    var pct = Math.min(1, Math.max(0, (clientX - rect.left) / Math.max(1, rect.width)));
    if(isFinite(video.duration) && video.duration > 0){
      var t = pct * video.duration;
      video.currentTime = t;
      if(scrubTip){
        scrubTip.textContent = fmt(t);
        scrubTip.style.left = Math.min(94, Math.max(6, pct * 100)) + '%';
        scrubTip.classList.add('show');
      }
      updateHud();
    }
  }
  scrubWrap.addEventListener('pointerdown', function(e){
    e.stopPropagation();
    dragging = true;
    scrubAt(e.clientX);
    showHud(false);
  });
  window.addEventListener('pointermove', function(e){
    if(dragging) scrubAt(e.clientX);
  });
  window.addEventListener('pointerup', function(){
    if(dragging){
      dragging = false;
      if(scrubTip) scrubTip.classList.remove('show');
      showHud(true);
    }
  });

  // Pro touch gestures: vertical swipe brightness (left) / volume (right),
  // horizontal swipe seek preview, and long-press 2x speed boost.
  var gStartX = 0, gStartY = 0, gMode = '', gStartVal = 0, gSeekTarget = 0, gMoved = false;
  var holdTimer = null, boosted = false, preBoostSpeed = 1.0;

  function endBoost(){
    clearTimeout(holdTimer);
    holdTimer = null;
    if(boosted){
      boosted = false;
      video.playbackRate = preBoostSpeed;
      if(boostPill) boostPill.classList.remove('show');
    }
  }

  wrap.addEventListener('touchstart', function(e){
    if(locked || !e.touches || e.touches.length !== 1) return;
    if(e.target.closest('button') || e.target.closest('#scrubWrap') || e.target.closest('#audioMenu')) return;
    var t = e.touches[0];
    gStartX = t.clientX;
    gStartY = t.clientY;
    gMode = '';
    gMoved = false;
    gSeekTarget = video.currentTime || 0;
    holdTimer = setTimeout(function(){
      if(!gMoved && !video.paused && !locked){
        boosted = true;
        preBoostSpeed = currentSpeed;
        video.playbackRate = Math.max(2.0, currentSpeed);
        if(boostPill) boostPill.classList.add('show');
      }
    }, 480);
  }, { passive: true });

  wrap.addEventListener('touchmove', function(e){
    if(locked || !e.touches || e.touches.length !== 1) return;
    if(gStartX === 0 && gStartY === 0) return;
    var t = e.touches[0];
    var dx = t.clientX - gStartX;
    var dy = t.clientY - gStartY;
    if(!gMode && (Math.abs(dx) > 16 || Math.abs(dy) > 16)){
      gMoved = true;
      endBoost();
      var rect = wrap.getBoundingClientRect();
      if(Math.abs(dx) > Math.abs(dy) * 1.15){
        gMode = 'seek';
        gStartVal = video.currentTime || 0;
      } else {
        gMode = (gStartX - rect.left) < rect.width * 0.5 ? 'bright' : 'vol';
        gStartVal = gMode === 'bright' ? brightness : (video.muted ? 0 : video.volume);
      }
    }
    if(gMode === 'seek' && isFinite(video.duration) && video.duration > 0){
      var rectW = Math.max(1, wrap.getBoundingClientRect().width);
      var delta = (dx / rectW) * Math.min(180, Math.max(60, video.duration * 0.25));
      gSeekTarget = Math.max(0, Math.min(video.duration, gStartVal + delta));
      var dSec = Math.round(gSeekTarget - gStartVal);
      showGesture(fmt(gSeekTarget) + ' (' + (dSec >= 0 ? '+' : '') + dSec + 's)');
    } else if(gMode === 'bright'){
      var hB = Math.max(1, wrap.getBoundingClientRect().height);
      brightness = Math.max(0.25, Math.min(1.0, gStartVal - (dy / hB)));
      if(dimmer) dimmer.style.opacity = String(1.0 - brightness);
      showGesture('Brightness ' + Math.round(brightness * 100) + '%');
    } else if(gMode === 'vol'){
      var hV = Math.max(1, wrap.getBoundingClientRect().height);
      var vol = Math.max(0, Math.min(1, gStartVal - (dy / hV)));
      video.volume = vol;
      video.muted = vol < 0.02;
      updateHud();
      showGesture('Volume ' + Math.round(vol * 100) + '%');
    }
  }, { passive: true });

  wrap.addEventListener('touchend', function(){
    var wasBoost = boosted;
    endBoost();
    if(gMode === 'seek'){
      try{ video.currentTime = gSeekTarget; updateHud(); renderSubtitleCue(); }catch(e){}
    }
    gStartX = 0; gStartY = 0; gMode = '';
    if(wasBoost) gMoved = true;
  }, { passive: true });

  wrap.addEventListener('touchcancel', function(){
    endBoost();
    gStartX = 0; gStartY = 0; gMode = '';
  }, { passive: true });

  wrap.addEventListener('click', function(e){
    if(locked) return;
    if(gMoved){ gMoved = false; return; }
    if(e.target.closest('button') || e.target.closest('#scrubWrap') || e.target.closest('#audioMenu')) return;
    if(audioMenu && audioMenu.classList.contains('open')){
      audioMenu.classList.remove('open');
      return;
    }
    var now = Date.now();
    var rect = wrap.getBoundingClientRect();
    var relX = (e.clientX - rect.left) / Math.max(1, rect.width);
    if(now - lastTapTime < 280){
      clearTimeout(singleTapTimer);
      lastTapTime = 0;
      if(relX < 0.38){
        window.seekToVideo((video.currentTime || 0) - 10);
        flashSeekToast('-10s', 'left');
      } else if(relX > 0.62){
        window.seekToVideo((video.currentTime || 0) + 10);
        flashSeekToast('+10s', 'right');
      } else {
        if(video.paused){ video.play().catch(function(){}); showGesture('Play'); }
        else { video.pause(); showGesture('Paused'); }
        updateHud();
      }
      return;
    }
    lastTapTime = now;
    singleTapTimer = setTimeout(function(){
      if(hud.classList.contains('open')){
        hud.classList.remove('open');
        wrap.classList.remove('hud-open');
      } else {
        showHud(true);
      }
    }, 240);
  });

  video.addEventListener('loadedmetadata', function(){
    video.playbackRate = currentSpeed;
    applyStartSeek();
    emitDuration();
    markReady();
    if(video.videoWidth > 0 && video.videoHeight > 0){
      notify('vsize:' + video.videoWidth + 'x' + video.videoHeight);
    }
    var defaultIdx = -1;
    for(var i = 0; i < tracks.length; i++){
      if(tracks[i].default){ defaultIdx = i; break; }
    }
    if(defaultIdx >= 0) window.selectSubtitleTrack(defaultIdx);
    try{
      if(!hls && !dashPlayer && video.audioTracks && video.audioTracks.length > 0){
        var natTracks = [];
        for(var ni = 0; ni < video.audioTracks.length; ni++){
          var nt = video.audioTracks[ni];
          natTracks.push({ lang: nt.language || '', name: nt.label || '' });
        }
        applyAudioTracks(
          natTracks,
          function(){
            for(var k = 0; k < video.audioTracks.length; k++){
              if(video.audioTracks[k].enabled) return k;
            }
            return 0;
          },
          function(idx){
            for(var k = 0; k < video.audioTracks.length; k++){
              video.audioTracks[k].enabled = (k === idx);
            }
          }
        );
      }
    }catch(e){}
    safeAutoPlay();
  });
  video.addEventListener('canplay', function(){
    markReady();
    if(audioTracksList.length === 0 && window.refreshAudioTracks){ window.refreshAudioTracks(); }
    if(video.paused){ spinner.classList.remove('on'); }
    else { safeAutoPlay(); }
  });
  video.addEventListener('waiting', function(){
    if(!video.paused && !autoplayBlocked) spinner.classList.add('on');
  });
  video.addEventListener('playing', function(){
    spinner.classList.remove('on');
    markPlaying();
    updateHud();
    showHud(true);
  });
  video.addEventListener('pause', function(){
    spinner.classList.remove('on');
    updateHud();
    showHud(false);
  });
  video.addEventListener('durationchange', emitDuration);
  video.addEventListener('timeupdate', function(){
    if(!playingFired && (video.currentTime || 0) > 0.25 && video.videoWidth > 0){
      markPlaying();
    } else if((video.currentTime || 0) > lastProgTime + 0.1){
      spinner.classList.remove('on');
    }
    updateHud();
    renderSubtitleCue();
  });
  video.addEventListener('seeked', renderSubtitleCue);
  video.addEventListener('ended', function(){ notify('ended'); });
  video.addEventListener('error', function(){
    if(!corsRetried && video.hasAttribute('crossorigin')){
      corsRetried = true;
      video.removeAttribute('crossorigin');
      startNativePlayback();
      return;
    }
    clearStartupStall();
    spinner.classList.remove('on');
    var err = video.error ? ('code ' + video.error.code) : 'playback error';
    notify('hls_error:' + err);
  });

  setInterval(renderSubtitleCue, 120);

  setInterval(function(){
    if(!video.paused && !video.ended && isFinite(video.currentTime)){
      var t = Math.floor(video.currentTime);
      if(t === lastProgTime){
        stallCount++;
        if(stallCount >= 7){
          stallCount = 0;
          try{
            if(hls){ hls.startLoad(); }
            else if(dashPlayer && typeof dashPlayer.play === 'function'){ dashPlayer.play(); }
          }catch(e){}
        }
      } else {
        stallCount = 0;
        lastProgTime = t;
        spinner.classList.remove('on');
      }
      notify('pos:' + t);
    }
  }, 1000);

  setTimeout(function(){
    if(!readyFired && !autoplayBlocked){
      notify('hls_error:timeout');
    }
  }, 9500);

  function startDashPlayback(){
    if(!(window.dashjs && dashjs.MediaPlayer)){
      notify('hls_error:dash unavailable');
      return;
    }
    try{
      destroyHls();
      dashPlayer = dashjs.MediaPlayer().create();
      dashPlayer.updateSettings({
        streaming: {
          buffer: { fastSwitchEnabled: true, stableBufferTime: 18 },
          retryAttempts: { MPD: 2, MediaSegment: 3 }
        }
      });
      dashPlayer.on(dashjs.MediaPlayer.events.STREAM_INITIALIZED, function(){
        try{
          var bitrates = dashPlayer.getBitrateInfoListFor ? (dashPlayer.getBitrateInfoListFor('video') || []) : [];
          if(bitrates.length > 0){
            levelsList = bitrates.map(function(b, i){
              return { index: i, height: b.height || 0, bitrate: b.bitrate || 0 };
            });
            notify('levels:' + JSON.stringify(levelsList));
          }
          var at = dashPlayer.getTracksFor ? (dashPlayer.getTracksFor('audio') || []) : [];
          if(at.length > 0){
            var mappedDash = at.map(function(tr){
              var lbl = '';
              if(tr && Array.isArray(tr.labels) && tr.labels.length > 0 && tr.labels[0].text){
                lbl = String(tr.labels[0].text);
              }
              return { lang: (tr && tr.lang) || '', name: lbl };
            });
            applyAudioTracks(
              mappedDash,
              function(){
                var cur = dashPlayer.getCurrentTrackFor ? dashPlayer.getCurrentTrackFor('audio') : null;
                return cur ? at.indexOf(cur) : 0;
              },
              function(idx){ dashPlayer.setCurrentTrack(at[idx]); }
            );
          }
          var tt = dashPlayer.getTracksFor ? (dashPlayer.getTracksFor('text') || []) : [];
          hlsSubCount = tt.length;
          if(tt.length > 0){
            notify('hls_subs:' + JSON.stringify(tt.map(function(tr, i){
              return { index: i, label: tr.lang || ('Embedded ' + (i + 1)), lang: tr.lang || '' };
            })));
          }
        }catch(e){}
        applyStartSeek();
        video.playbackRate = currentSpeed;
        markReady();
      });
      dashPlayer.on(dashjs.MediaPlayer.events.ERROR, function(ev){
        var msg = (ev && ev.error && (ev.error.message || ev.error.code)) || 'dash error';
        notify('hls_error:' + msg);
      });
      dashPlayer.initialize(video, streamUrl, true);
      if(startSec > 0) dashPlayer.seek(startSec);
    }catch(e){
      notify('hls_error:dash init failed');
    }
  }

  function startPlayback(){
    if(isDash){
      startDashPlayback();
      return;
    }
    if(isHls && window.Hls && Hls.isSupported()){
      hls = new Hls({
        enableWorker: false,
        enableSoftwareAES: true,
        lowLatencyMode: false,
        startPosition: (typeof startSec === 'number' && startSec > 0) ? startSec : -1,
        startFragPrefetch: true,
        maxBufferLength: 24,
        maxMaxBufferLength: 60,
        backBufferLength: 24,
        maxBufferHole: 0.5,
        manifestLoadingTimeOut: 5500,
        levelLoadingTimeOut: 5500,
        fragLoadingTimeOut: 7500,
        manifestLoadingMaxRetry: 2,
        levelLoadingMaxRetry: 2,
        fragLoadingMaxRetry: 2,
        nudgeMaxRetry: 4,
        xhrSetup: function(xhr){ xhr.withCredentials = false; }
      });
      hls.on(Hls.Events.MEDIA_ATTACHED, function(){
        hls.loadSource(streamUrl);
      });
      hls.on(Hls.Events.MANIFEST_PARSED, function(){
        applyStartSeek();
        video.playbackRate = currentSpeed;
        try{
          if(Array.isArray(hls.levels) && hls.levels.length > 0){
            var levels = hls.levels.map(function(l, i){
              return { index: i, height: l.height || 0, bitrate: l.bitrate || 0 };
            });
            levelsList = levels;
            notify('levels:' + JSON.stringify(levels));
            if(preferredHeight > 0){
              var bestIdx = -1;
              var bestDiff = 999999;
              for(var i = 0; i < hls.levels.length; i++){
                var h = hls.levels[i].height || 0;
                if(h <= 0) continue;
                var d = Math.abs(h - preferredHeight);
                if(d < bestDiff){ bestDiff = d; bestIdx = i; }
              }
              if(bestIdx >= 0){ hls.currentLevel = bestIdx; activeLevelIdx = bestIdx; }
            }
          }
          if(Array.isArray(hls.audioTracks) && hls.audioTracks.length > 0){
            applyAudioTracks(
              hls.audioTracks,
              function(){ return (typeof hls.audioTrack === 'number') ? hls.audioTrack : 0; },
              function(idx){ hls.audioTrack = idx; }
            );
          }
        }catch(e){}
        markReady();
        safeAutoPlay();
      });
      hls.on(Hls.Events.SUBTITLE_TRACKS_UPDATED, function(ev, data){
        try{
          var st = (data && Array.isArray(data.subtitleTracks)) ? data.subtitleTracks : (hls.subtitleTracks || []);
          hlsSubCount = st.length;
          if(st.length > 0){
            var list = st.map(function(t, i){
              return { index: i, label: t.name || t.lang || ('Embedded ' + (i + 1)), lang: t.lang || '' };
            });
            notify('hls_subs:' + JSON.stringify(list));
            if(activeSubIdx < 0 && tracks.length === 0){
              var en = st.findIndex(function(t){ return ((t.lang || t.name || '').toLowerCase().indexOf('en') >= 0); });
              var pick = en >= 0 ? en : 0;
              hls.subtitleTrack = pick;
              hls.subtitleDisplay = true;
              activeSubIdx = pick;
            }
          }
          syncQuickButtons();
        }catch(e){}
      });
      hls.on(Hls.Events.AUDIO_TRACKS_UPDATED, function(ev, data){
        try{
          var at = (data && Array.isArray(data.audioTracks)) ? data.audioTracks : (hls.audioTracks || []);
          if(at.length > 0){
            applyAudioTracks(
              at,
              function(){ return (typeof hls.audioTrack === 'number') ? hls.audioTrack : 0; },
              function(idx){ hls.audioTrack = idx; }
            );
          }
        }catch(e){}
      });
      hls.on(Hls.Events.AUDIO_TRACK_SWITCHED, function(ev, data){
        try{
          if(data && typeof data.id === 'number' && data.id >= 0){
            activeAudioIdx = data.id;
            notify('hls_audio_sel:' + data.id);
            syncQuickButtons();
            renderAudioMenu();
          }
        }catch(e){}
      });
      var audioSyncedOnLevel = false;
      hls.on(Hls.Events.LEVEL_LOADED, function(){
        try{
          if(!audioSyncedOnLevel && Array.isArray(hls.audioTracks) && hls.audioTracks.length > 0){
            audioSyncedOnLevel = true;
            applyAudioTracks(
              hls.audioTracks,
              function(){ return (typeof hls.audioTrack === 'number') ? hls.audioTrack : 0; },
              function(idx){ hls.audioTrack = idx; if('nextAudioTrack' in hls) hls.nextAudioTrack = idx; }
            );
          }
        }catch(e){}
      });
      var fatalRetries = 0;
      hls.on(Hls.Events.ERROR, function(ev, data){
        if(!data || !data.fatal) return;
        if(data.type === Hls.ErrorTypes.NETWORK_ERROR && fatalRetries < 2){
          fatalRetries++;
          hls.startLoad();
          return;
        }
        if(data.type === Hls.ErrorTypes.MEDIA_ERROR && fatalRetries < 2){
          fatalRetries++;
          hls.recoverMediaError();
          return;
        }
        if(!nativeFallbackTried && (video.canPlayType('application/vnd.apple.mpegurl') || data.details === 'manifestParsingError')){
          nativeFallbackTried = true;
          startNativePlayback();
          return;
        }
        spinner.classList.remove('on');
        notify('hls_error:' + (data.details || data.type || 'stream error'));
      });
      hls.attachMedia(video);
    } else if(!isHls || video.canPlayType('application/vnd.apple.mpegurl')) {
      startNativePlayback();
    } else {
      notify('hls_error:hls unavailable');
    }
  }

  function loadEngineScript(urls, idx, readyCheck){
    if(readyCheck()){
      startPlayback();
      return;
    }
    if(idx >= urls.length){
      startPlayback();
      return;
    }
    var sc = document.createElement('script');
    sc.src = urls[idx];
    sc.onload = function(){ startPlayback(); };
    sc.onerror = function(){ loadEngineScript(urls, idx + 1, readyCheck); };
    document.head.appendChild(sc);
  }

  if(isDash){
    loadEngineScript([
      'https://cdn.jsdelivr.net/npm/dashjs@4.7.4/dist/dash.all.min.js',
      'https://cdnjs.cloudflare.com/ajax/libs/dashjs/4.7.4/dash.all.min.js'
    ], 0, function(){ return !!(window.dashjs && dashjs.MediaPlayer); });
  } else {
    loadEngineScript([
      'https://cdn.jsdelivr.net/npm/hls.js@1/dist/hls.min.js',
      'https://cdnjs.cloudflare.com/ajax/libs/hls.js/1.5.17/hls.min.js'
    ], 0, function(){ return !isHls || (window.Hls && Hls.isSupported()); });
  }
})();
</script></body></html>''';
}

/// YouTube embed-blocked error codes.
bool isEmbedBlockedError(int code) => const {101, 150, 152}.contains(code);

class AnimePlayerScreen extends StatefulWidget {
  final AnimeTitle anime;
  final List<AnimeEpisode> episodes;
  final int startIndex;

  /// Preferred initial audio track ('sub' or 'dub') for stream episodes.
  final String preferredAudio;

  /// True when opened from the detail screen: Info pops back to
  /// it. False (Home/Library rails): Info pushes the detail page.
  final bool fromDetail;

  /// False in goldens/tests: renders the poster placeholder instead
  /// of a platform WebView.
  final bool embedEnabled;

  /// Test/golden injection: render the embed-blocked fallback for
  /// this error code without a WebView.
  final int? embedErrorOverride;

  /// When opened directly from Home "Latest episodes", load the full
  /// episode list in background so Next Episode & Preload work seamlessly.
  final bool loadFullEpisodes;

  const AnimePlayerScreen({
    super.key,
    required this.anime,
    required this.episodes,
    this.startIndex = 0,
    this.preferredAudio = 'sub',
    this.fromDetail = false,
    this.embedEnabled = true,
    this.embedErrorOverride,
    this.loadFullEpisodes = false,
  });

  @override
  State<AnimePlayerScreen> createState() => _AnimePlayerScreenState();
}

class _AnimePlayerScreenState extends State<AnimePlayerScreen> {
  late List<AnimeEpisode> _episodes;
  late int _index;
  late String _audio;
  WebViewController? _controller;
  int _lastSavedPosition = 0;
  int _currentSec = 0;
  int _durationSec = 0;
  int? _embedError;
  bool _fullscreen = false;

  // Streaming state (on-device extension racing)
  bool _resolvingStream = false;
  AnimeWatchPayload? _watchPayload;
  int _streamIndex = 0;
  int _subtitleIndex = -1;
  String? _selectedProvider;
  String? _streamError;
  final List<String> _failedProviders = [];
  final Set<String> _failedStreamUrls = {};
  int? _pendingResumeSec;
  bool _isEmbedActive = false;
  EmbedBridgeState _embedBridge = const EmbedBridgeState();
  final Set<String> _failedSmartEmbedUrls = {};
  final List<DetectedSubtitleTrack> _detectedEmbedSubs = [];
  final List<DetectedMediaStream> _detectedEmbedStreams = [];
  Timer? _smartUpgradeTimer;
  SmartBrowserController? _smartEmbedBrowser;
  String _smartEmbedInitialUrl = '';
  Map<String, String> _smartEmbedInitialHeaders = const {};
  List<String> _smartEmbedAllowedHosts = const [];
  int _smartEmbedViewKey = 0;
  int _smartEmbedGen = 0;
  String _activeSmartEmbedUrl = '';
  String _smartFallbackEmbedPage = '';
  Map<String, String> _smartFallbackEmbedHeaders = const {};
  bool _smartVideoPlaying = false;
  bool _smartCurtainRevealed = false;
  String _smartCurtainStage = 'Finding stream…';
  int _smartCurtainStep = 0;
  Timer? _smartCurtainTimer;
  final Set<String> _smartDirectRetriedUrls = {};
  List<({String label, String url, bool isDefault})> _activeSmartSubs = const [];
  bool _activeSmartIsHls = true;
  bool _activeSmartIsDash = false;

  // Fullscreen chrome & Up Next countdown
  bool _showFsChrome = true;
  Timer? _fsChromeTimer;
  Timer? _upNextTimer;
  int? _upNextCountdown;

  // Advanced player settings + HLS quality + preloading + auto-skip
  AnimePlayerSettings _settings = const AnimePlayerSettings();
  List<_HlsQualityLevel> _hlsLevels = const [];
  List<({int index, String label})> _hlsSubtitleTracks = const [];
  List<({int index, String label, String lang})> _hlsAudioTracks = const [];
  int _activeHlsLevel = -1;
  int _activeHlsAudio = -1;
  final Set<String> _autoSkippedKeys = {};
  String? _preloadedKey;

  // Episode search & pagination
  final TextEditingController _epSearchCtrl = TextEditingController();
  String _epQuery = '';
  bool _newestFirst = false;
  bool _hideFiller = false;
  int _epPage = 0;
  int _epPageSize = kEpisodePageSize;

  /// Videos that reported an embed error this session, so Next
  /// can skip straight to a playable one.
  final Set<String> _blockedIds = {};

  AnimeEpisode get _episode => _episodes[_index];

  List<IndexedEpisode> _filteredEpisodes() {
    final hasFiller = _episodes.length > 6 && _episodes.any((e) => e.filler);
    return filterAndOrderEpisodes(
      _episodes,
      query: _epQuery,
      seriesTitle: widget.anime.title,
      romaji: widget.anime.romaji,
      newestFirst: _newestFirst,
      hideFiller: hasFiller && _hideFiller,
    );
  }

  int _pageForCurrentEpisode() {
    if (_episodes.length <= 6) return 0;
    return pageIndexForOriginalEpisode(
      _filteredEpisodes(),
      _index,
      pageSize: _epPageSize,
    );
  }

  void _jumpToCurrentEpisode() {
    setState(() {
      _epSearchCtrl.clear();
      _epQuery = '';
      if (_hideFiller && _episode.filler) {
        _hideFiller = false;
      }
      _epPage = _pageForCurrentEpisode();
    });
  }

  AnimeStreamSource? get _activeStream {
    final streams = _watchPayload?.streams ?? const [];
    if (streams.isEmpty) return null;
    final i = _streamIndex.clamp(0, streams.length - 1);
    return streams[i];
  }

  @override
  void initState() {
    super.initState();
    _episodes = List<AnimeEpisode>.of(widget.episodes);
    _index = widget.startIndex.clamp(0, _episodes.length - 1);
    _epPage = _pageForCurrentEpisode();
    _audio = switch (widget.preferredAudio.toLowerCase()) {
      'dub' => 'dub',
      'hindi' => 'hindi',
      _ => 'sub',
    };
    if (_episode.audioTracks.isNotEmpty &&
        !_episode.audioTracks.contains(_audio)) {
      _audio = _episode.audioTracks.first;
    }
    _embedError = widget.embedErrorOverride;
    unawaited(WakelockPlus.enable().catchError((_) {}));
    unawaited(_initSettingsAndHydrate());
    _load();
    _record(0);
  }

  Future<void> _initSettingsAndHydrate() async {
    final loaded = await AnimePlayerSettings.load();
    if (!mounted) return;
    setState(() => _settings = loaded);
    _applyLivePlayerSettings();
    if (widget.loadFullEpisodes && widget.embedEnabled) {
      unawaited(_hydrateEpisodes());
    } else {
      _schedulePreloadNext();
    }
  }

  Future<void> _hydrateEpisodes() async {
    final res = await AnimeApi.instance.detailWithEpisodes(widget.anime);
    if (!mounted || res.title == null) return;
    final full =
        res.title!.streamingEpisodes.where((e) => e.isEpisode).toList();
    if (full.isEmpty) return;
    final currentEpNum = _episode.number;
    final matchedIdx = currentEpNum != null
        ? full.indexWhere((e) => e.number == currentEpNum)
        : 0;
    setState(() {
      _episodes = full;
      if (matchedIdx >= 0) _index = matchedIdx;
      _epPage = _pageForCurrentEpisode();
    });
    _schedulePreloadNext();
  }

  @override
  void dispose() {
    _fsChromeTimer?.cancel();
    _upNextTimer?.cancel();
    _smartUpgradeTimer?.cancel();
    _smartCurtainTimer?.cancel();
    _smartEmbedBrowser?.dispose();
    _smartEmbedBrowser = null;
    _epSearchCtrl.dispose();
    unawaited(WakelockPlus.disable().catchError((_) {}));
    if (_fullscreen) unawaited(_setFullscreen(false));
    super.dispose();
  }

  void _startSmartCurtain(String stage, {int step = 0}) {
    _smartCurtainTimer?.cancel();
    if (mounted) {
      setState(() {
        _smartVideoPlaying = false;
        _smartCurtainRevealed = false;
        _smartCurtainStage = stage;
        _smartCurtainStep = step;
      });
    }
    _smartCurtainTimer = Timer(const Duration(seconds: 16), () {
      if (!mounted) return;
      if (!_smartVideoPlaying && !_smartCurtainRevealed) {
        setState(() => _smartCurtainRevealed = true);
      }
    });
  }

  void _clearSmartCurtain() {
    _smartCurtainTimer?.cancel();
    if (mounted && (!_smartVideoPlaying || !_smartCurtainRevealed)) {
      setState(() {
        _smartVideoPlaying = true;
        _smartCurtainRevealed = true;
      });
    }
  }

  void _cancelUpNextCountdown() {
    _upNextTimer?.cancel();
    _upNextTimer = null;
    if (_upNextCountdown != null && mounted) {
      setState(() => _upNextCountdown = null);
    }
  }

  void _startUpNextCountdown(int nextIdx) {
    if (_upNextTimer != null) return;
    setState(() => _upNextCountdown = 5);
    _upNextTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      final left = (_upNextCountdown ?? 1) - 1;
      if (left <= 0) {
        t.cancel();
        _upNextTimer = null;
        setState(() => _upNextCountdown = null);
        _go(nextIdx);
      } else {
        setState(() => _upNextCountdown = left);
      }
    });
  }

  void _toggleFsChrome() {
    _fsChromeTimer?.cancel();
    setState(() => _showFsChrome = !_showFsChrome);
    if (_showFsChrome && _fullscreen) {
      _fsChromeTimer = Timer(const Duration(seconds: 4), () {
        if (mounted && _fullscreen) setState(() => _showFsChrome = false);
      });
    }
  }

  void _switchAudioTrack(String nextAudio) {
    if (_audio == nextAudio) return;
    _cancelUpNextCountdown();
    final keepSec = _currentSec;
    setState(() {
      _audio = nextAudio;
      _pendingResumeSec = keepSec > 3 ? keepSec : null;
      // When switching audio track, let the racer pick the fastest source
      // that truly supports the requested track instead of pinning a sub-only host.
      _selectedProvider = null;
    });
    unawaited(_loadBackendStream(
      preservePosition: true,
      bypassCache: false,
    ));
  }

  void _record(int positionSec) {
    unawaited(AnimeLibrary.instance.recordWatch(
      widget.anime,
      episodeNumber: _episode.number,
      youtubeId: _episode.watchedKey,
      audio: _audio,
      positionSec: positionSec,
    ));
  }

  void _load() {
    if (!widget.embedEnabled) return;
    if (_episode.isStreamEpisode) {
      unawaited(_loadBackendStream());
    } else {
      _loadYoutubeWebView();
    }
  }

  void _schedulePreloadNext() {
    if (!_settings.preloadNextEpisode || !widget.embedEnabled) return;
    final nextIdx = _nextPlayable;
    if (nextIdx == null) return;
    final nextEp = _episodes[nextIdx];
    if (!nextEp.isStreamEpisode) return;
    final alId = nextEp.anilistId.isNotEmpty
        ? nextEp.anilistId
        : (widget.anime.rawAnilistId ?? '');
    final epNum = nextEp.number ?? (nextIdx + 1);
    final nextAudio = nextEp.audioTracks.isEmpty ||
            nextEp.audioTracks.contains(_audio)
        ? _audio
        : nextEp.audioTracks.first;
    final key = '${widget.anime.id}:$epNum:$nextAudio:${_selectedProvider ?? ''}';
    if (_preloadedKey == key) return;
    _preloadedKey = key;
    unawaited(
      AnimeApi.instance.preloadWatch(
        anime: widget.anime,
        episode: nextEp,
        anilistId: alId,
        episodeNumber: epNum,
        audio: nextAudio,
        provider: _selectedProvider,
      ),
    );
  }

  int _savedStartSeconds() {
    final saved = AnimeLibrary.instance.historyFor(widget.anime.id);
    if (saved == null) return 0;
    final matchesEpisode = saved.youtubeId == _episode.watchedKey ||
        (_episode.youtubeId.isNotEmpty &&
            saved.youtubeId == _episode.youtubeId) ||
        (_episode.number != null && saved.episodeNumber == _episode.number);
    return (matchesEpisode && saved.positionSec > 10) ? saved.positionSec : 0;
  }

  Future<void> _loadBackendStream({
    int? keepStreamIndex,
    bool resetFailed = true,
    bool bypassCache = false,
    bool preservePosition = false,
  }) async {
    final ep = _episode;
    _cancelUpNextCountdown();
    if (resetFailed) {
      _failedProviders.clear();
      _failedStreamUrls.clear();
    }
    if (preservePosition && _currentSec > 3) {
      _pendingResumeSec = _currentSec;
    } else if (!preservePosition) {
      _pendingResumeSec = null;
    }
    if (ep.directStreamUrl.isNotEmpty && keepStreamIndex == null) {
      final proxied = await AnimeLocalProxy.instance.proxyUrl(ep.directStreamUrl);
      if (!mounted) return;
      unawaited(_mountHlsWebView(
        streamUrl: proxied,
        isHls: ep.directStreamUrl.toLowerCase().contains('.m3u8'),
        subtitles: const [],
      ));
      _schedulePreloadNext();
      return;
    }

    final anilistId = ep.anilistId.isNotEmpty
        ? ep.anilistId
        : (widget.anime.rawAnilistId ?? '');
    final epNum = ep.number ?? (_index + 1);

    setState(() {
      _resolvingStream = true;
      _streamError = null;
      if (!preservePosition) {
        _currentSec = 0;
        _durationSec = 0;
      }
      _hlsLevels = const [];
      _hlsSubtitleTracks = const [];
      _hlsAudioTracks = const [];
      _activeHlsLevel = -1;
      _activeHlsAudio = -1;
      if (keepStreamIndex == null) {
        _watchPayload = null;
        _streamIndex = 0;
      }
    });

    final res = await AnimeApi.instance.resolveWatch(
      anime: widget.anime,
      episode: ep,
      anilistId: anilistId,
      episodeNumber: epNum,
      audio: _audio,
      provider: _selectedProvider,
      excludeProviders: _selectedProvider == null ? _failedProviders : const [],
      bypassCache: bypassCache,
    );
    if (!mounted) return;

    if (res.payload == null || res.payload!.streams.isEmpty) {
      setState(() {
        _resolvingStream = false;
        _streamError = res.error ?? 'No playable stream returned.';
      });
      return;
    }

    final payload = res.payload!;
    final pickedStreamIdx =
        (keepStreamIndex ?? 0).clamp(0, payload.streams.length - 1);
    final subs = payload.subtitles;
    var defaultSub = subs.indexWhere((s) => s.isDefault);
    if (defaultSub < 0 && _audio == 'sub' && subs.isNotEmpty) {
      final enIdx = subs.indexWhere((s) {
        final l = s.lang.toLowerCase();
        final lbl = s.label.toLowerCase();
        return l.contains('english') ||
            l == 'en' ||
            lbl.contains('english') ||
            lbl.contains('eng');
      });
      defaultSub = enIdx >= 0 ? enIdx : 0;
    }

    setState(() {
      _watchPayload = payload;
      _streamIndex = pickedStreamIdx;
      _subtitleIndex = defaultSub;
      _resolvingStream = false;
      _streamError = null;
    });

    unawaited(_mountActiveStream());
    _schedulePreloadNext();
  }

  Future<void> _mountActiveStream() async {
    final stream = _activeStream;
    final payload = _watchPayload;
    if (stream == null || payload == null) return;

    if (stream.isEmbed) {
      _mountEmbedWebView(
        embedUrl: stream.bestUrl,
        headers: stream.headers,
      );
      return;
    }

    final proxiedStreamUrl = await AnimeLocalProxy.instance.proxyUrl(
      stream.bestUrl,
      headers: stream.headers,
    );
    if (!mounted) return;

    final formattedSubs = <({String label, String url, bool isDefault})>[];
    final streamHost = Uri.tryParse(stream.bestUrl)?.host.toLowerCase() ?? '';
    final refHeader = stream.headers['Referer'] ?? stream.headers['referer'];
    for (var i = 0; i < payload.subtitles.length; i++) {
      final s = payload.subtitles[i];
      final subHost = Uri.tryParse(s.bestUrl)?.host.toLowerCase() ?? '';
      final subHeaders = (subHost.isNotEmpty && subHost == streamHost)
          ? stream.headers
          : (refHeader != null && refHeader.isNotEmpty
              ? {'Referer': refHeader}
              : const <String, String>{});
      final subUrl = await AnimeLocalProxy.instance.proxyUrl(
        s.bestUrl,
        headers: subHeaders,
        convertSubtitleToVtt: true,
      );
      formattedSubs.add((
        label: s.label,
        url: subUrl,
        isDefault: i == _subtitleIndex,
      ));
    }
    if (!mounted) return;

    await _mountHlsWebView(
      streamUrl: proxiedStreamUrl,
      isHls: stream.isHls,
      subtitles: formattedSubs,
    );
  }

  bool _expectsFullEpisode() {
    final titleLower = '${widget.anime.title} ${_episode.title}'.toLowerCase();
    if (RegExp(r'\b(pv|trailer|teaser|preview|cm|op|ed|opening|ending)\b')
        .hasMatch(titleLower)) {
      return false;
    }
    return true;
  }

  void _handleStreamFailure(String detail, {bool notifySkipped = false}) {
    if (!mounted) return;
    final activeUrl = _activeStream?.bestUrl ?? '';
    if (activeUrl.isNotEmpty) {
      _failedStreamUrls.add(activeUrl);
    }
    final streams = _watchPayload?.streams ?? const [];
    // Jump to the next stream URL that hasn't already failed/been skipped.
    var nextIdx = -1;
    for (var i = _streamIndex + 1; i < streams.length; i++) {
      if (!_failedStreamUrls.contains(streams[i].bestUrl)) {
        nextIdx = i;
        break;
      }
    }
    if (nextIdx >= 0) {
      setState(() => _streamIndex = nextIdx);
      if (notifySkipped) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('$detail — trying next mirror'),
            duration: const Duration(seconds: 2),
          ),
        );
      }
      unawaited(_mountActiveStream());
      return;
    }
    final currentProvider = _watchPayload?.provider.trim() ?? '';
    if (_selectedProvider == null &&
        currentProvider.isNotEmpty &&
        !_failedProviders.contains(currentProvider) &&
        _failedProviders.length < 6) {
      _failedProviders.add(currentProvider);
      if (notifySkipped) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('$detail — switching to next server'),
            duration: const Duration(seconds: 2),
          ),
        );
      }
      unawaited(_loadBackendStream(resetFailed: false, preservePosition: true));
      return;
    }
    setState(() => _streamError = 'Playback error ($detail)');
  }

  static bool _isAdOrPopupHost(String host) {
    final h = host.toLowerCase();
    const blocked = [
      'doubleclick',
      'googlesyndication',
      'popads',
      'popcash',
      'propellerads',
      'adsterra',
      'exoclick',
      'juicyads',
      'trafficjunky',
      'onclickads',
      'ad-maven',
      'admaven',
      'monetag',
      'highperformanceformat',
      'outbrain',
      'taboola',
      'bet365',
      '1xbet',
      'melbet',
    ];
    return blocked.any((b) => h.contains(b));
  }

  void _onEmbedSubtitle(int gen, DetectedSubtitleTrack sub) {
    if (!mounted || gen != _smartEmbedGen || !_isEmbedActive) return;
    if (_detectedEmbedSubs.any((s) => s.url == sub.url)) return;
    if (_detectedEmbedSubs.length >= 20) return;
    _detectedEmbedSubs.add(sub);
  }

  void _onEmbedMediaCandidate(
    int gen,
    DetectedMediaStream detected, {
    required String embedUrl,
    required Map<String, String> headers,
  }) {
    if (!mounted || gen != _smartEmbedGen || !_isEmbedActive) return;
    if (_failedSmartEmbedUrls.contains(detected.url)) return;
    final idx = _detectedEmbedStreams.indexWhere((s) => s.url == detected.url);
    if (idx >= 0) {
      final old = _detectedEmbedStreams[idx];
      if ((detected.cookie.isNotEmpty && old.cookie.isEmpty) ||
          detected.score > old.score) {
        _detectedEmbedStreams[idx] = DetectedMediaStream(
          url: detected.url,
          isHls: detected.isHls || old.isHls,
          isDash: detected.isDash || old.isDash,
          referer:
              detected.referer.isNotEmpty ? detected.referer : old.referer,
          origin: detected.origin.isNotEmpty ? detected.origin : old.origin,
          userAgent: detected.userAgent.isNotEmpty
              ? detected.userAgent
              : old.userAgent,
          cookie: detected.cookie.isNotEmpty ? detected.cookie : old.cookie,
          sourceTag: detected.score >= old.score
              ? detected.sourceTag
              : old.sourceTag,
          score: detected.score > old.score ? detected.score : old.score,
        );
      }
    } else {
      _detectedEmbedStreams.add(detected);
    }
    _detectedEmbedStreams.sort((a, b) => b.score.compareTo(a.score));
    if (mounted) setState(() {});

    final best = _detectedEmbedStreams.first;
    _smartUpgradeTimer?.cancel();
    // Brief debounce so a Master HLS playlist & sibling subtitles arriving
    // right after an MP4/variant win immediately.
    final waitMs = (best.isHls && best.score >= 130) ? 350 : 750;
    _smartUpgradeTimer = Timer(Duration(milliseconds: waitMs), () {
      if (!mounted || gen != _smartEmbedGen || !_isEmbedActive) return;
      final winner = _detectedEmbedStreams.isNotEmpty
          ? _detectedEmbedStreams.first
          : best;
      unawaited(_upgradeEmbedToSmartPlayer(
        winner,
        fallbackEmbedUrl: embedUrl,
        fallbackHeaders: headers,
      ));
    });
  }


  void _handleEmbedJsMessage(
    int gen,
    String rawMsg, {
    required String embedUrl,
    required Map<String, String> headers,
  }) {
    if (!mounted || gen != _smartEmbedGen) return;
    final sub = DetectedSubtitleTrack.tryParse(rawMsg);
    if (sub != null) {
      _onEmbedSubtitle(gen, sub);
      return;
    }
    final detected = DetectedMediaStream.tryParse(rawMsg);
    if (detected != null && _isEmbedActive) {
      _onEmbedMediaCandidate(
        gen,
        detected,
        embedUrl: embedUrl,
        headers: headers,
      );
      return;
    }
    final next = EmbedBridgeState.applyMessage(_embedBridge, rawMsg);
    if (next.hasVideo != _embedBridge.hasVideo ||
        next.isPlaying != _embedBridge.isPlaying ||
        next.positionSec != _embedBridge.positionSec ||
        next.durationSec != _embedBridge.durationSec ||
        next.muted != _embedBridge.muted) {
      setState(() {
        _embedBridge = next;
        if (next.durationSec > 0) _durationSec = next.durationSec;
        if (next.positionSec > 0) _currentSec = next.positionSec;
      });
    }
    if (rawMsg == 'ended' && _settings.autoPlayNext && !_resolvingStream) {
      final nextEp = _nextPlayable;
      if (nextEp != null) _startUpNextCountdown(nextEp);
    }
  }

  void _mountEmbedWebView({
    required String embedUrl,
    Map<String, String> headers = const {},
  }) {
    if (!widget.embedEnabled) return;
    final uri = Uri.tryParse(embedUrl);
    if (uri == null || !uri.hasScheme) {
      _handleStreamFailure('invalid embed URL');
      return;
    }
    final initialHost = uri.host.toLowerCase();
    _smartEmbedGen++;
    final gen = _smartEmbedGen;
    _smartUpgradeTimer?.cancel();
    _detectedEmbedSubs.clear();
    _detectedEmbedStreams.clear();

    // On Android, use native SmartBrowserView so WebViewClient.shouldInterceptRequest
    // captures unencrypted streams & subtitles across nested cross-origin iframes.
    if (SmartBrowserView.isSupported) {
      final allowedHosts = <String>[
        if (initialHost.isNotEmpty) initialHost,
        'megacloud',
        'rabbitstream',
        'vidcloud',
        'streamwish',
        'filemoon',
        'kwik',
        'mp4upload',
        'vidplay',
        'mycloud',
        'cloudflare',
        'gstatic.com',
      ];
      final reusing = _smartEmbedBrowser != null && _isEmbedActive;
      final browser = _smartEmbedBrowser ?? SmartBrowserController();
      browser.onMedia = (detected) => _onEmbedMediaCandidate(
            gen,
            detected,
            embedUrl: embedUrl,
            headers: headers,
          );
      browser.onSubtitle = (sub) => _onEmbedSubtitle(gen, sub);
      browser.onJsMessage = (msg) => _handleEmbedJsMessage(
            gen,
            msg,
            embedUrl: embedUrl,
            headers: headers,
          );
      browser.onPageFinished = (_) {
        if (!mounted || gen != _smartEmbedGen) return;
        const js = '$kStripNativePlayerControlsJs\n$kSmartMediaSnifferJs';
        unawaited(browser.runJavaScript(js));
        for (final ms in const [700, 1600, 3000, 5000, 8000, 12000, 17000, 23000]) {
          Future<void>.delayed(Duration(milliseconds: ms), () {
            if (!mounted || gen != _smartEmbedGen || !_isEmbedActive) return;
            unawaited(browser.runJavaScript(js));
          });
        }
      };
      browser.onError = (desc, _, isMainFrame) {
        if (!isMainFrame || !mounted || gen != _smartEmbedGen) return;
        if (desc.toLowerCase().contains('err_aborted')) return;
        _handleStreamFailure(desc);
      };

      _smartEmbedBrowser = browser;
      if (reusing) {
        unawaited(browser.setSniffingEnabled(true));
        unawaited(browser.loadUrl(
          embedUrl,
          headers: headers,
          allowedHosts: allowedHosts,
        ));
      } else {
        _smartEmbedViewKey++;
        _smartEmbedInitialUrl = embedUrl;
        _smartEmbedInitialHeaders = Map<String, String>.from(headers);
        _smartEmbedAllowedHosts = allowedHosts;
      }

      setState(() {
        _controller = null;
        _isEmbedActive = true;
        _activeSmartEmbedUrl = '';
        _embedBridge = const EmbedBridgeState();
        _streamError = null;
      });
      return;
    }

    late final WebViewController controller;
    controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(Colors.black)
      ..setUserAgent(kAnimePlayerUserAgent)
      ..addJavaScriptChannel(
        'XcomixPlayer',
        onMessageReceived: (msg) {
          if (!mounted || !identical(_controller, controller)) return;
          _handleEmbedJsMessage(
            gen,
            msg.message,
            embedUrl: embedUrl,
            headers: headers,
          );
        },
      )
      ..setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: (req) {
            final u = Uri.tryParse(req.url);
            if (u == null || (u.scheme != 'http' && u.scheme != 'https')) {
              return NavigationDecision.prevent;
            }
            if (_isAdOrPopupHost(u.host)) {
              return NavigationDecision.prevent;
            }
            // Prevent top-level popup redirects to unrelated domains.
            if (req.isMainFrame &&
                initialHost.isNotEmpty &&
                u.host.toLowerCase() != initialHost &&
                !u.host.toLowerCase().endsWith('.$initialHost')) {
              return NavigationDecision.prevent;
            }
            return NavigationDecision.navigate;
          },
          onPageFinished: (_) {
            if (!mounted || !identical(_controller, controller)) return;
            unawaited(controller
                .runJavaScript(
                    '$kStripNativePlayerControlsJs\n$kSmartMediaSnifferJs')
                .catchError((_) {}));
            for (final ms in const [700, 1600, 3000, 5000, 8000, 12000, 17000, 23000]) {
              Future<void>.delayed(Duration(milliseconds: ms), () {
                if (!mounted || !identical(_controller, controller)) return;
                unawaited(controller
                    .runJavaScript(
                        '$kStripNativePlayerControlsJs\n$kSmartMediaSnifferJs')
                    .catchError((_) {}));
              });
            }
          },
          onWebResourceError: (err) {
            if (err.isForMainFrame == true) {
              _handleStreamFailure(err.description);
            }
          },
        ),
      )
      ..loadRequest(uri, headers: headers);

    final platform = controller.platform;
    if (platform is AndroidWebViewController) {
      unawaited(platform
          .setMediaPlaybackRequiresUserGesture(false)
          .catchError((_) {}));
    }
    setState(() {
      _controller = controller;
      _isEmbedActive = true;
      _activeSmartEmbedUrl = '';
      _embedBridge = const EmbedBridgeState();
      _streamError = null;
    });
  }

  Future<void> _upgradeEmbedToSmartPlayer(
    DetectedMediaStream media, {
    required String fallbackEmbedUrl,
    required Map<String, String> fallbackHeaders,
  }) async {
    if (!mounted || !_isEmbedActive) return;
    if (_failedSmartEmbedUrls.contains(media.url) ||
        _activeSmartEmbedUrl == media.url) {
      return;
    }
    _smartUpgradeTimer?.cancel();
    final gen = _smartEmbedGen;
    final ref = media.referer.isNotEmpty
        ? media.referer
        : (fallbackHeaders['Referer'] ?? fallbackEmbedUrl);
    String origin = media.origin;
    if (origin.isEmpty && ref.isNotEmpty) {
      final refUri = Uri.tryParse(ref);
      if (refUri != null && refUri.hasScheme && refUri.host.isNotEmpty) {
        origin =
            '${refUri.scheme}://${refUri.host}${refUri.hasPort ? ':${refUri.port}' : ''}';
      }
    }
    String cookie = media.cookie;
    if (cookie.isEmpty && _smartEmbedBrowser != null) {
      cookie = await _smartEmbedBrowser!.getCookie(media.url);
      if (!mounted || !_isEmbedActive || gen != _smartEmbedGen) return;
    }
    final ua =
        media.userAgent.isNotEmpty ? media.userAgent : kAnimePlayerUserAgent;
    final headers = <String, String>{
      'User-Agent': ua,
      if (ref.isNotEmpty) 'Referer': ref,
      if (origin.isNotEmpty) 'Origin': origin,
      if (cookie.isNotEmpty) 'Cookie': cookie,
    };
    try {
      final proxied = await AnimeLocalProxy.instance.proxyUrl(
        media.url,
        headers: headers,
      );
      if (!mounted || !_isEmbedActive || gen != _smartEmbedGen) return;

      // Carry over any captured subtitle tracks (SRT/ASS auto-converted to VTT).
      final proxiedSubs = <({String label, String url, bool isDefault})>[];
      int defaultSubIdx = -1;
      for (final sub in _detectedEmbedSubs) {
        final subRef = sub.referer.isNotEmpty ? sub.referer : ref;
        final subOrigin = sub.origin.isNotEmpty ? sub.origin : origin;
        final subCookie = sub.cookie.isNotEmpty ? sub.cookie : cookie;
        final subHeaders = <String, String>{
          'User-Agent': ua,
          if (subRef.isNotEmpty) 'Referer': subRef,
          if (subOrigin.isNotEmpty) 'Origin': subOrigin,
          if (subCookie.isNotEmpty) 'Cookie': subCookie,
        };
        final pSub = await AnimeLocalProxy.instance.proxyUrl(
          sub.url,
          headers: subHeaders,
          convertSubtitleToVtt: true,
        );
        final isEn = sub.label.toLowerCase().contains('en');
        if (defaultSubIdx < 0 && isEn) defaultSubIdx = proxiedSubs.length;
        proxiedSubs.add((label: sub.label, url: pSub, isDefault: false));
      }
      if (proxiedSubs.isNotEmpty) {
        final pick = defaultSubIdx >= 0 ? defaultSubIdx : 0;
        final s = proxiedSubs[pick];
        proxiedSubs[pick] = (label: s.label, url: s.url, isDefault: true);
      }

      if (!mounted || !_isEmbedActive || gen != _smartEmbedGen) return;
      _activeSmartEmbedUrl = media.url;
      _smartFallbackEmbedPage = fallbackEmbedUrl;
      _smartFallbackEmbedHeaders = Map<String, String>.from(fallbackHeaders);
      _activeSmartSubs = proxiedSubs;
      _activeSmartIsHls = media.isHls;
      _activeSmartIsDash = media.isDash;
      _startSmartCurtain(
        'Connecting ${media.formatLabel} stream…',
        step: 2,
      );
      await _mountHlsWebView(
        streamUrl: proxied,
        isHls: media.isHls,
        isDash: media.isDash,
        subtitles: proxiedSubs,
      );
    } catch (_) {
      _failedSmartEmbedUrls.add(media.url);
    }
  }

  void _tryNextSmartEmbedCandidateOrFallback({
    required String badUrl,
    required String stageNote,
  }) {
    _failedSmartEmbedUrls.add(badUrl);
    final fbUrl = _smartFallbackEmbedPage;
    final fbHeaders = _smartFallbackEmbedHeaders;
    // Try next unfailed detected stream on this embed before falling back.
    final next = _detectedEmbedStreams.cast<DetectedMediaStream?>().firstWhere(
          (s) => s != null && !_failedSmartEmbedUrls.contains(s.url),
          orElse: () => null,
        );
    if (next != null && fbUrl.isNotEmpty) {
      _startSmartCurtain(stageNote, step: 1);
      _isEmbedActive = true;
      unawaited(_upgradeEmbedToSmartPlayer(
        next,
        fallbackEmbedUrl: fbUrl,
        fallbackHeaders: fbHeaders,
      ));
      return;
    }
    _smartCurtainTimer?.cancel();
    _activeSmartEmbedUrl = '';
    _smartFallbackEmbedPage = '';
    _smartFallbackEmbedHeaders = const {};
    if (fbUrl.isNotEmpty) {
      _mountEmbedWebView(embedUrl: fbUrl, headers: fbHeaders);
      return;
    }
    _handleStreamFailure(stageNote);
  }

  void _runEmbedCmd(String cmd, [Object? arg]) {
    final argJs = arg == null ? 'null' : jsonEncode(arg);
    final js =
        'if(window.__xcomixCmd) window.__xcomixCmd(${jsonEncode(cmd)}, $argJs);';
    final browser = _smartEmbedBrowser;
    if (browser != null && _isEmbedActive) {
      unawaited(browser.runJavaScript(js));
      return;
    }
    final ctrl = _controller;
    if (ctrl == null) return;
    unawaited(ctrl.runJavaScript(js).catchError((_) {}));
  }

  void _applyLivePlayerSettings() {
    final ctrl = _controller;
    if (ctrl == null) return;
    unawaited(ctrl.runJavaScript(
      'if(window.setPlaybackSpeed) setPlaybackSpeed(${_settings.playbackSpeed});'
      'if(window.setVideoFit) setVideoFit(${jsonEncode(_settings.videoFit)});'
      'if(window.setSubtitleSize) setSubtitleSize(${_settings.subtitleSize});'
      'if(window.setFullscreenMode) setFullscreenMode($_fullscreen);',
    ).catchError((_) {}));
  }

  Future<void> _mountHlsWebView({
    required String streamUrl,
    required bool isHls,
    bool isDash = false,
    required List<({String label, String url, bool isDefault})> subtitles,
  }) async {
    if (!widget.embedEnabled) return;
    final startSec = _pendingResumeSec ?? _savedStartSeconds();
    _pendingResumeSec = null;
    final html = buildHlsPlayerHtml(
      streamUrl: streamUrl,
      isHls: isHls,
      isDash: isDash,
      startSec: startSec,
      subtitles: subtitles,
      initialSpeed: _settings.playbackSpeed,
      initialFit: _settings.videoFit,
      initialSubtitleSize: _settings.subtitleSize,
      preferredQualityHeight: _settings.preferredQuality,
    );
    final playerUrl = await AnimeLocalProxy.instance.registerPlayerHtml(html);
    if (!mounted) return;

    late final WebViewController controller;
    controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(Colors.black)
      ..setUserAgent(kAnimePlayerUserAgent)
      ..addJavaScriptChannel(
        'XcomixPlayer',
        onMessageReceived: (msg) {
          final text = msg.message;
          if (!mounted || !identical(_controller, controller)) return;
          if (text.startsWith('hls_error:')) {
            if (_activeSmartEmbedUrl.isNotEmpty) {
              final bad = _activeSmartEmbedUrl;
              // Retry direct stream URL once (bypasses proxy header issues)
              // before skipping to the next candidate or site player.
              if (_smartDirectRetriedUrls.add(bad)) {
                _startSmartCurtain('Retrying direct stream…', step: 2);
                unawaited(_mountHlsWebView(
                  streamUrl: bad,
                  isHls: _activeSmartIsHls,
                  isDash: _activeSmartIsDash,
                  subtitles: _activeSmartSubs,
                ));
                return;
              }
              _tryNextSmartEmbedCandidateOrFallback(
                badUrl: bad,
                stageNote: 'Stream failed — trying next source…',
              );
              return;
            }
            _handleStreamFailure(text.substring(10));
            return;
          }
          if (text == 'playing') {
            _clearSmartCurtain();
            return;
          }
          if (text == 'play_blocked') {
            _smartCurtainTimer?.cancel();
            if (mounted && !_smartCurtainRevealed) {
              setState(() => _smartCurtainRevealed = true);
            }
            return;
          }
          if (text == 'ended') {
            if (_settings.autoPlayNext && !_resolvingStream) {
              final next = _nextPlayable;
              if (next != null) _startUpNextCountdown(next);
            }
            return;
          }
          if (text.startsWith('dur:')) {
            final d = int.tryParse(text.substring(4)) ?? 0;
            // Some mirrors (e.g. AnimeHeaven) or pre-rolls return a short
            // <=60s logo/ad clip instead of the real episode. Auto-skip it!
            if (d > 0 && d <= 60 && _expectsFullEpisode()) {
              if (_activeSmartEmbedUrl.isNotEmpty) {
                _tryNextSmartEmbedCandidateOrFallback(
                  badUrl: _activeSmartEmbedUrl,
                  stageNote: 'Skipped ${d}s ad/logo — finding real video…',
                );
                return;
              }
              _handleStreamFailure(
                'Skipped ${d}s placeholder/ad clip',
                notifySkipped: true,
              );
              return;
            }
            if (d > 0 && d != _durationSec && mounted) {
              setState(() => _durationSec = d);
            }
            return;
          }
          if (text.startsWith('levels:')) {
            try {
              final raw = jsonDecode(text.substring(7)) as List;
              final parsed = [
                for (final item in raw.whereType<Map>())
                  _HlsQualityLevel(
                    index: (item['index'] as num?)?.toInt() ?? 0,
                    height: (item['height'] as num?)?.toInt() ?? 0,
                    bitrate: (item['bitrate'] as num?)?.toInt() ?? 0,
                  ),
              ].where((l) => l.height > 0 || l.bitrate > 0).toList();
              parsed.sort((a, b) => b.height.compareTo(a.height));
              if (mounted) {
                setState(() => _hlsLevels = parsed);
              }
            } catch (e) { debugPrint('ignored error: $e'); }
            return;
          }
          if (text.startsWith('hls_subs:')) {
            try {
              final raw = jsonDecode(text.substring(9)) as List;
              final parsed = <({int index, String label})>[];
              for (final item in raw.whereType<Map>()) {
                parsed.add((
                  index: (item['index'] as num?)?.toInt() ?? parsed.length,
                  label: '${item['label'] ?? 'Embedded'}',
                ));
              }
              if (mounted) {
                setState(() {
                  _hlsSubtitleTracks = parsed;
                  if (_subtitleIndex < 0 &&
                      (_watchPayload?.subtitles.isEmpty ?? true) &&
                      parsed.isNotEmpty) {
                    final en = parsed.indexWhere(
                        (t) => t.label.toLowerCase().contains('en'));
                    _subtitleIndex = en >= 0 ? en : 0;
                  }
                });
              }
            } catch (e) { debugPrint('ignored error: $e'); }
            return;
          }
          if (text.startsWith('hls_audio:')) {
            try {
              final raw = jsonDecode(text.substring(10)) as List;
              final parsed = <({int index, String label, String lang})>[];
              for (final item in raw.whereType<Map>()) {
                parsed.add((
                  index: (item['index'] as num?)?.toInt() ?? parsed.length,
                  label: '${item['label'] ?? 'Audio'}',
                  lang: '${item['lang'] ?? ''}',
                ));
              }
              if (mounted) {
                setState(() => _hlsAudioTracks = parsed);
              }
            } catch (e) { debugPrint('ignored error: $e'); }
            return;
          }
          if (text.startsWith('hls_audio_sel:')) {
            final idx = int.tryParse(text.substring(14));
            if (idx != null && idx != _activeHlsAudio && mounted) {
              setState(() => _activeHlsAudio = idx);
            }
            return;
          }
          if (text == 'ready') {
            _applyLivePlayerSettings();
            _schedulePreloadNext();
            if (!_smartVideoPlaying && mounted) {
              setState(() {
                _smartCurtainStage = 'Starting playback…';
                _smartCurtainStep = 2;
              });
            }
            return;
          }
          if (text.startsWith('pos:')) {
            final pos = int.tryParse(text.substring(4)) ?? 0;
            if (pos > 0 && !_smartVideoPlaying) {
              _clearSmartCurtain();
            }
            if (pos != _currentSec && mounted) {
              setState(() => _currentSec = pos);
            }
            if (_settings.autoSkipIntroOutro) {
              final skip = _activeSkip;
              if (skip != null) {
                final skipKey = '$_index:${skip.label}';
                if (_autoSkippedKeys.add(skipKey)) {
                  unawaited(_seekTo(skip.end));
                }
              }
            }
            if (pos > 0 && (pos - _lastSavedPosition).abs() >= 10) {
              _lastSavedPosition = pos;
              _record(pos);
            }
          }
        },
      );

    // Must be set BEFORE loadRequest so autoplay is never blocked on Android!
    final platform = controller.platform;
    if (platform is AndroidWebViewController) {
      try {
        await platform.setMediaPlaybackRequiresUserGesture(false);
      } catch (e) { debugPrint('ignored error: $e'); }
    }
    if (!mounted) return;
    unawaited(controller.loadRequest(Uri.parse(playerUrl)));
    _smartEmbedBrowser?.dispose();
    _smartEmbedBrowser = null;
    setState(() {
      _controller = controller;
      _streamError = null;
      _isEmbedActive = false;
      _embedBridge = const EmbedBridgeState();
    });
  }

  void _loadYoutubeWebView() {
    if (!widget.embedEnabled) return;
    final startSec = _savedStartSeconds();
    final controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(Colors.black)
      ..setUserAgent(kAnimePlayerUserAgent)
      ..addJavaScriptChannel(
        'XcomixPlayer',
        onMessageReceived: (msg) {
          final text = msg.message;
          if (text.startsWith('error:')) {
            final code = int.tryParse(text.substring(6)) ?? 0;
            if (!mounted) return;
            setState(() {
              _embedError = code;
              _blockedIds.add(_episode.watchedKey);
            });
            return;
          }
          final pos = int.tryParse(text.replaceFirst('pos:', '')) ?? 0;
          if (pos > 0 && (pos - _lastSavedPosition).abs() >= 10) {
            _lastSavedPosition = pos;
            _record(pos);
          }
        },
      )
      ..loadHtmlString(buildYoutubeEmbedHtml(_episode.youtubeId, startSec),
          baseUrl: kAnimePlayerOrigin);
    final platform = controller.platform;
    if (platform is AndroidWebViewController) {
      unawaited(platform
          .setMediaPlaybackRequiresUserGesture(false)
          .catchError((_) {}));
    }
    _smartEmbedBrowser?.dispose();
    _smartEmbedBrowser = null;
    setState(() {
      _controller = controller;
      _isEmbedActive = false;
      _embedBridge = const EmbedBridgeState();
    });
  }

  Future<void> _openOnYouTube() async {
    final ytId = _episode.youtubeId.isNotEmpty
        ? _episode.youtubeId
        : widget.anime.trailerYoutubeId;
    if (ytId.isEmpty) return;
    final uri = Uri.parse('https://www.youtube.com/watch?v=$ytId');
    var ok = false;
    try {
      ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (e) { debugPrint('ignored error: $e'); }
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not open YouTube.')));
    }
  }

  Future<void> _shareEpisode() async {
    final url = _episode.youtubeId.isNotEmpty
        ? 'https://www.youtube.com/watch?v=${_episode.youtubeId}'
        : 'https://anilist.co/anime/${widget.anime.rawAnilistId ?? ''}';
    try {
      await Clipboard.setData(ClipboardData(text: url));
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not copy the link.')));
      return;
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('Link copied')));
  }

  void _openInfo() {
    if (widget.fromDetail && Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    } else {
      Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => AnimeDetailScreen(anime: widget.anime)));
    }
  }

  Future<void> _setFullscreen(bool on) async {
    if (mounted) setState(() => _fullscreen = on);
    unawaited(_controller
            ?.runJavaScript(
                'if(window.setFullscreenMode) setFullscreenMode($on);')
            .catchError((_) {}) ??
        Future<void>.value());
    try {
      if (on) {
        await SystemChrome.setPreferredOrientations(const [
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]);
        await SystemChrome.setEnabledSystemUIMode(
            SystemUiMode.immersiveSticky);
      } else {
        await SystemChrome.setPreferredOrientations(DeviceOrientation.values);
        await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      }
    } catch (e) { debugPrint('ignored error: $e'); }
  }

  void _go(int index) {
    if (index < 0 || index >= _episodes.length) return;
    final target = _episodes[index];
    var nextAudio = _audio;
    if (target.audioTracks.isNotEmpty &&
        !target.audioTracks.contains(nextAudio)) {
      nextAudio = target.audioTracks.first;
    }
    setState(() {
      _index = index;
      _epPage = _pageForCurrentEpisode();
      _audio = nextAudio;
      _embedError = null;
      _streamError = null;
      _selectedProvider = null;
      _failedProviders.clear();
      _currentSec = 0;
      _durationSec = 0;
      _hlsLevels = const [];
      _hlsSubtitleTracks = const [];
      _hlsAudioTracks = const [];
      _activeHlsLevel = -1;
      _activeHlsAudio = -1;
      _autoSkippedKeys.removeWhere((k) => k.startsWith('$index:'));
    });
    _lastSavedPosition = 0;
    _load();
    _record(0);
    _schedulePreloadNext();
  }

  /// Next index that is not known embed-blocked, or null.
  int? get _nextPlayable {
    for (var i = _index + 1; i < _episodes.length; i++) {
      if (!_blockedIds.contains(_episodes[i].watchedKey)) return i;
    }
    return null;
  }

  bool get _showUpNextOverlay {
    if (!_settings.autoPlayNext || _nextPlayable == null) return false;
    if (_durationSec <= 0 || _currentSec <= 0) return false;
    final rem = _durationSec - _currentSec;
    return rem >= 0 && rem <= 15;
  }

  String _genericServerLabel() {
    final streams = _watchPayload?.streams ?? const [];
    if (streams.isNotEmpty) {
      return 'Option ${_streamIndex.clamp(0, streams.length - 1) + 1}';
    }
    final providers = _episode.providers;
    final activeProv = _selectedProvider ?? _watchPayload?.provider ?? '';
    if (providers.isNotEmpty && activeProv.isNotEmpty) {
      final pIdx = providers.indexOf(activeProv);
      if (pIdx >= 0) return 'Option ${pIdx + 1}';
    }
    return 'Option 1';
  }

  String get _attribution {
    if (_episode.isStreamEpisode) {
      return '${_audio.toUpperCase()} · ${_genericServerLabel()}';
    }
    final kind = switch (_episode.effectiveKind) {
      kVideoHighlight => 'Official highlight',
      kVideoTrailer => 'Official trailer',
      kVideoPreview => 'Official preview',
      _ => 'Official episode',
    };
    return _episode.site.contains('Muse')
        ? '$kind · Muse Asia on YouTube'
        : '$kind on YouTube';
  }

  AnimeSkipRange? get _activeSkip {
    final p = _watchPayload;
    if (p == null) return null;
    if (p.intro != null && p.intro!.contains(_currentSec)) return p.intro;
    if (p.outro != null && p.outro!.contains(_currentSec)) return p.outro;
    return null;
  }

  Future<void> _seekTo(int seconds) async {
    try {
      await _controller?.runJavaScript('if(window.seekToVideo) seekToVideo($seconds);');
    } catch (e) { debugPrint('ignored error: $e'); }
  }

  void _updateSettings(AnimePlayerSettings next) {
    setState(() => _settings = next);
    unawaited(next.save());
    _applyLivePlayerSettings();
    if (next.preloadNextEpisode) {
      _schedulePreloadNext();
    }
  }

  Future<void> _openPlayerSettings() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: XcomixTheme.background2,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          void apply(AnimePlayerSettings next) {
            _updateSettings(next);
            setSheetState(() {});
          }

          final subs = _watchPayload?.subtitles ?? const [];
          final hasDub = _episode.supportsDub;
          final hasHindi = _episode.supportsHindi;
          final availableTracks = <String>[
            'sub',
            if (hasDub) 'dub',
            if (hasHindi) 'hindi',
          ];
          final hasServers = (_watchPayload?.streams.isNotEmpty ?? false) ||
              _episode.providers.isNotEmpty;

          Widget label(String text) => Padding(
                padding: const EdgeInsets.only(top: 14, bottom: 8),
                child: Text(
                  text,
                  style: const TextStyle(
                    color: XcomixTheme.dimText,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1.2,
                  ),
                ),
              );

          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 18),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(ctx).height * 0.85,
                ),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Center(
                        child: Container(
                          width: 40,
                          height: 4,
                          decoration: BoxDecoration(
                            color: Colors.white.withOpacity(0.2),
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      const Text('Player Settings',
                          style: XcomixTheme.titleMedium),

                      label('PLAYBACK SPEED'),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final spd in const [
                            0.5,
                            0.75,
                            1.0,
                            1.25,
                            1.5,
                            2.0
                          ])
                            ChoiceChip(
                              label: Text('${spd == 1.0 ? '1' : spd}x'),
                              selected: (_settings.playbackSpeed - spd).abs() <
                                  0.01,
                              selectedColor: XcomixTheme.violet.withOpacity(0.24),
                              onSelected: (_) => apply(
                                  _settings.copyWith(playbackSpeed: spd)),
                            ),
                        ],
                      ),

                      if (_episode.isStreamEpisode) ...[
                        label('QUALITY'),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            ChoiceChip(
                              label: const Text('Auto'),
                              selected: _activeHlsLevel < 0 &&
                                  _settings.preferredQuality <= 0,
                              selectedColor: XcomixTheme.violet.withOpacity(0.24),
                              onSelected: (_) {
                                setState(() => _activeHlsLevel = -1);
                                unawaited(_controller?.runJavaScript(
                                        'if(window.setHlsLevel) setHlsLevel(-1);') ??
                                    Future<void>.value());
                                apply(_settings.copyWith(preferredQuality: -1));
                              },
                            ),
                            for (final lvl in _hlsLevels)
                              ChoiceChip(
                                label: Text(lvl.label),
                                selected: _activeHlsLevel == lvl.index ||
                                    (_activeHlsLevel < 0 &&
                                        lvl.height > 0 &&
                                        lvl.height ==
                                            _settings.preferredQuality),
                                selectedColor:
                                    XcomixTheme.violet.withOpacity(0.24),
                                onSelected: (_) {
                                  setState(() => _activeHlsLevel = lvl.index);
                                  unawaited(_controller?.runJavaScript(
                                          'if(window.setHlsLevel) setHlsLevel(${lvl.index});') ??
                                      Future<void>.value());
                                  if (lvl.height > 0) {
                                    apply(_settings.copyWith(
                                        preferredQuality: lvl.height));
                                  } else {
                                    setSheetState(() {});
                                  }
                                },
                              ),
                          ],
                        ),
                      ],

                      label('VIDEO FIT'),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final opt in const [
                            ('contain', 'Fit'),
                            ('cover', 'Zoom / Fill'),
                            ('fill', 'Stretch'),
                          ])
                            ChoiceChip(
                              label: Text(opt.$2),
                              selected: _settings.videoFit == opt.$1,
                              selectedColor: XcomixTheme.violet.withOpacity(0.24),
                              onSelected: (_) =>
                                  apply(_settings.copyWith(videoFit: opt.$1)),
                            ),
                        ],
                      ),

                      if (availableTracks.length > 1) ...[
                        label('AUDIO TRACK'),
                        Wrap(
                          spacing: 8,
                          children: [
                            for (final track in availableTracks)
                              ChoiceChip(
                                label: Text(track.toUpperCase()),
                                selected: _audio == track,
                                selectedColor:
                                    XcomixTheme.violet.withOpacity(0.24),
                                onSelected: (_) {
                                  if (_audio == track) return;
                                  Navigator.pop(ctx);
                                  _switchAudioTrack(track);
                                },
                              ),
                          ],
                        ),
                      ],
                      if (_hlsAudioTracks.length > 1) ...[
                        label('STREAM AUDIO'),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final tr in _hlsAudioTracks)
                              ChoiceChip(
                                label: Text(tr.label),
                                selected: _activeHlsAudio == tr.index,
                                selectedColor:
                                    XcomixTheme.violet.withOpacity(0.24),
                                onSelected: (_) {
                                  setState(() => _activeHlsAudio = tr.index);
                                  setSheetState(() {});
                                  unawaited(_controller?.runJavaScript(
                                          'if(window.selectHlsAudioTrack) selectHlsAudioTrack(${tr.index});') ??
                                      Future<void>.value());
                                },
                              ),
                          ],
                        ),
                      ],

                      if (subs.isNotEmpty) ...[
                        label('SUBTITLE SIZE'),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final sz in const [
                              (14, 'Small'),
                              (16, 'Medium'),
                              (18, 'Large'),
                              (22, 'XL'),
                            ])
                              ChoiceChip(
                                label: Text(sz.$2),
                                selected: _settings.subtitleSize == sz.$1,
                                selectedColor:
                                    XcomixTheme.violet.withOpacity(0.24),
                                onSelected: (_) => apply(
                                    _settings.copyWith(subtitleSize: sz.$1)),
                              ),
                          ],
                        ),
                      ],

                      if (hasServers || subs.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        if (subs.isNotEmpty)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: const Icon(Icons.subtitles_outlined,
                                color: XcomixTheme.violet),
                            title: const Text('Subtitle track',
                                style: TextStyle(
                                    color: XcomixTheme.text,
                                    fontWeight: FontWeight.w600)),
                            subtitle: Text(
                              _subtitleIndex >= 0 &&
                                      _subtitleIndex < subs.length
                                  ? subs[_subtitleIndex].label
                                  : 'Off',
                              style:
                                  const TextStyle(color: XcomixTheme.dimText),
                            ),
                            trailing: const Icon(Icons.chevron_right,
                                color: XcomixTheme.dimText),
                            onTap: () {
                              Navigator.pop(ctx);
                              unawaited(_pickSubtitles());
                            },
                          ),
                        if (hasServers)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: const Icon(Icons.dns_outlined,
                                color: XcomixTheme.violet),
                            title: const Text('Watch options',
                                style: TextStyle(
                                    color: XcomixTheme.text,
                                    fontWeight: FontWeight.w600)),
                            subtitle: Text(
                              _genericServerLabel(),
                              style:
                                  const TextStyle(color: XcomixTheme.dimText),
                            ),
                            trailing: const Icon(Icons.chevron_right,
                                color: XcomixTheme.dimText),
                            onTap: () {
                              Navigator.pop(ctx);
                              unawaited(_pickServer());
                            },
                          ),
                      ],

                      label('AUTOMATION'),
                      SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        activeColor: XcomixTheme.violet,
                        title: const Text('Auto-play next episode',
                            style: TextStyle(
                                color: XcomixTheme.text,
                                fontWeight: FontWeight.w600)),
                        subtitle: const Text(
                            'Automatically advance when an episode finishes',
                            style: TextStyle(
                                color: XcomixTheme.dimText, fontSize: 12)),
                        value: _settings.autoPlayNext,
                        onChanged: (v) =>
                            apply(_settings.copyWith(autoPlayNext: v)),
                      ),
                      SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        activeColor: XcomixTheme.violet,
                        title: const Text('Auto-skip intro & outro',
                            style: TextStyle(
                                color: XcomixTheme.text,
                                fontWeight: FontWeight.w600)),
                        subtitle: const Text(
                            'Jump past opening and ending sequences automatically',
                            style: TextStyle(
                                color: XcomixTheme.dimText, fontSize: 12)),
                        value: _settings.autoSkipIntroOutro,
                        onChanged: (v) =>
                            apply(_settings.copyWith(autoSkipIntroOutro: v)),
                      ),
                      SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        activeColor: XcomixTheme.violet,
                        title: const Text('Preload next episode',
                            style: TextStyle(
                                color: XcomixTheme.text,
                                fontWeight: FontWeight.w600)),
                        subtitle: const Text(
                            'Prepare the next episode in the background for instant playback',
                            style: TextStyle(
                                color: XcomixTheme.dimText, fontSize: 12)),
                        value: _settings.preloadNextEpisode,
                        onChanged: (v) =>
                            apply(_settings.copyWith(preloadNextEpisode: v)),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _pickServer() async {
    final payload = _watchPayload;
    final streams = payload?.streams ?? const [];
    final providers = _episode.providers;
    if (streams.isEmpty && providers.isEmpty) return;

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: XcomixTheme.background2,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Watch options', style: XcomixTheme.titleMedium),
                if (streams.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  for (var i = 0; i < streams.length; i++)
                    ListTile(
                      leading: Icon(
                        Icons.play_circle_outline,
                        color: i == _streamIndex
                            ? XcomixTheme.violet
                            : XcomixTheme.dimText,
                      ),
                      title: Text('Option ${i + 1}',
                          style: const TextStyle(color: XcomixTheme.text)),
                      trailing: i == _streamIndex
                          ? const Icon(Icons.check, color: XcomixTheme.violet)
                          : null,
                      onTap: () {
                        Navigator.pop(ctx);
                        setState(() => _streamIndex = i);
                        _mountActiveStream();
                      },
                    ),
                ],
                if (providers.length > 1) ...[
                  const SizedBox(height: 10),
                  const Text('Switch option',
                      style: TextStyle(
                          color: XcomixTheme.dimText,
                          fontSize: 12,
                          fontWeight: FontWeight.w800)),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (var pIdx = 0; pIdx < providers.length; pIdx++)
                        ChoiceChip(
                          label: Text('Option ${pIdx + 1}'),
                          selected: (_selectedProvider ??
                                  _watchPayload?.provider) ==
                              providers[pIdx],
                          selectedColor: XcomixTheme.violet.withOpacity(0.25),
                          onSelected: (_) {
                            Navigator.pop(ctx);
                            setState(() => _selectedProvider = providers[pIdx]);
                            unawaited(_loadBackendStream());
                          },
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _pickSubtitles() async {
    final extSubs = _watchPayload?.subtitles ?? const [];
    final hlsSubs = _hlsSubtitleTracks;
    final allLabels = <String>[
      for (final s in extSubs) s.label,
      for (final s in hlsSubs) '${s.label} (HLS)',
    ];
    if (allLabels.isEmpty) return;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: XcomixTheme.background2,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Subtitles', style: XcomixTheme.titleMedium),
              const SizedBox(height: 8),
              ListTile(
                title: const Text('Off',
                    style: TextStyle(color: XcomixTheme.text)),
                trailing: _subtitleIndex < 0
                    ? const Icon(Icons.check, color: XcomixTheme.violet)
                    : null,
                onTap: () async {
                  Navigator.pop(ctx);
                  setState(() => _subtitleIndex = -1);
                  await _controller?.runJavaScript(
                      'if(window.selectSubtitleTrack) selectSubtitleTrack(-1);');
                },
              ),
              for (var i = 0; i < allLabels.length; i++)
                ListTile(
                  title: Text(allLabels[i],
                      style: const TextStyle(color: XcomixTheme.text)),
                  trailing: _subtitleIndex == i
                      ? const Icon(Icons.check, color: XcomixTheme.violet)
                      : null,
                  onTap: () async {
                    Navigator.pop(ctx);
                    setState(() => _subtitleIndex = i);
                    await _controller?.runJavaScript(
                        'if(window.selectSubtitleTrack) selectSubtitleTrack($i);');
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _actionButton({
    Key? key,
    required IconData icon,
    required String label,
    required VoidCallback? onPressed,
  }) {
    return Expanded(
      child: OutlinedButton.icon(
        key: key,
        onPressed: onPressed,
        icon: Icon(icon, size: 17),
        label: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(label, maxLines: 1, softWrap: false),
        ),
        style: OutlinedButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 12),
          textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
        ),
      ),
    );
  }

  Widget _playerArea() {
    final ep = _episode;
    final skip = _activeSkip;
    final showUpNext = _showUpNextOverlay;
    final nextIdx = _nextPlayable;
    return Stack(
      fit: StackFit.expand,
      children: [
        Container(
          color: Colors.black,
          child: (widget.embedEnabled &&
                  _streamError == null &&
                  (_controller != null ||
                      (_isEmbedActive &&
                          _smartEmbedBrowser != null &&
                          _smartEmbedInitialUrl.isNotEmpty)))
              ? (_isEmbedActive &&
                      _smartEmbedBrowser != null &&
                      _smartEmbedInitialUrl.isNotEmpty
                  ? SmartBrowserView(
                      key: ValueKey('anime-sb-$_smartEmbedViewKey'),
                      controller: _smartEmbedBrowser!,
                      initialUrl: _smartEmbedInitialUrl,
                      initialHeaders: _smartEmbedInitialHeaders,
                      allowedHosts: _smartEmbedAllowedHosts,
                      userAgent: kAnimePlayerUserAgent,
                      sniffingEnabled: true,
                    )
                  : WebViewWidget(controller: _controller!))
              : Stack(
                  fit: StackFit.expand,
                  children: [
                    AnimeCover(
                        url: ep.thumbnail.isNotEmpty
                            ? ep.thumbnail
                            : widget.anime.bannerUrl.isNotEmpty
                                ? widget.anime.bannerUrl
                                : widget.anime.coverUrl,
                        title: ''),
                    if (!_resolvingStream && _streamError == null)
                      const Center(
                        child: Icon(Icons.play_circle_fill,
                            size: 64, color: Colors.white),
                      ),
                  ],
                ),
        ),
        if (_resolvingStream)
          Container(
            color: const Color(0xCC070812),
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const CircularProgressIndicator(color: XcomixTheme.violet),
                  const SizedBox(height: 12),
                  Text(
                    _audio == 'dub'
                        ? 'Finding dub stream…'
                        : _audio == 'hindi'
                            ? 'Finding Hindi stream…'
                            : 'Finding best stream…',
                    style: const TextStyle(
                      color: XcomixTheme.text,
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
          ),
        if (!_resolvingStream &&
            _streamError == null &&
            _embedError == null &&
            _activeSmartEmbedUrl.isNotEmpty &&
            !_smartVideoPlaying &&
            !_smartCurtainRevealed)
          SmartLoadingCurtain(
            visible: true,
            title: widget.anime.title,
            serverName: _genericServerLabel(),
            stageLabel: _smartCurtainStage,
            activeStep: _smartCurtainStep,
            backdropUrl: ep.thumbnail.isNotEmpty
                ? ep.thumbnail
                : (widget.anime.bannerUrl.isNotEmpty
                    ? widget.anime.bannerUrl
                    : widget.anime.coverUrl),
            onNextServer: () => _handleStreamFailure('Switched server'),
          ),
        if (skip != null && !_resolvingStream && _streamError == null)
          Positioned(
            right: 12,
            bottom: 48,
            child: FilledButton.icon(
              onPressed: () => unawaited(_seekTo(skip.end)),
              icon: const Icon(Icons.fast_forward, size: 16),
              label: Text(skip.label),
              style: FilledButton.styleFrom(
                backgroundColor: XcomixTheme.violet.withOpacity(0.92),
                foregroundColor: const Color(0xFF0B0D1A),
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                textStyle:
                    const TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
              ),
            ),
          ),
        if (_upNextCountdown != null &&
            nextIdx != null &&
            !_resolvingStream &&
            _streamError == null)
          Positioned(
            right: 12,
            bottom: 50,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: const Color(0xE80A1020),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: XcomixTheme.violet.withOpacity(0.65)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'Next in ${_upNextCountdown}s',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(width: 8),
                  TextButton(
                    onPressed: _cancelUpNextCountdown,
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      foregroundColor: XcomixTheme.dimText,
                    ),
                    child: const Text('Cancel', style: TextStyle(fontSize: 11.5)),
                  ),
                  const SizedBox(width: 4),
                  FilledButton(
                    onPressed: () {
                      _cancelUpNextCountdown();
                      _go(nextIdx);
                    },
                    style: FilledButton.styleFrom(
                      backgroundColor: XcomixTheme.violet,
                      foregroundColor: const Color(0xFF0B0D1A),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 4),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: const Text('Play',
                        style: TextStyle(
                            fontSize: 11.5, fontWeight: FontWeight.w800)),
                  ),
                ],
              ),
            ),
          )
        else if (showUpNext &&
            nextIdx != null &&
            skip == null &&
            !_resolvingStream &&
            _streamError == null)
          Positioned(
            right: 12,
            bottom: 48,
            child: FilledButton.icon(
              onPressed: () => _go(nextIdx),
              icon: const Icon(Icons.skip_next, size: 16),
              label: Text('Up Next · ${_episodes[nextIdx].label}'),
              style: FilledButton.styleFrom(
                backgroundColor: XcomixTheme.violet.withOpacity(0.94),
                foregroundColor: const Color(0xFF0B0D1A),
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                textStyle:
                    const TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
              ),
            ),
          ),
        if (_embedError != null) _embedErrorOverlay(),
        if (_streamError != null) _streamErrorOverlay(),
        if (_isEmbedActive &&
            (_controller != null || _smartEmbedBrowser != null) &&
            _streamError == null &&
            _embedError == null &&
            !_resolvingStream)
          XcomixPlayerOverlay(
            title: widget.anime.title,
            subtitle: [
              ep.label,
              _audio.toUpperCase(),
              _genericServerLabel(),
            ].join(' · '),
            fullscreen: _fullscreen,
            hasVideoBridge: _embedBridge.hasVideo,
            isPlaying: _embedBridge.isPlaying,
            positionSec: _embedBridge.positionSec,
            durationSec: _embedBridge.durationSec,
            muted: _embedBridge.muted,
            playbackSpeed: _settings.playbackSpeed,
            videoFit: _settings.videoFit,
            canPrev: _index > 0,
            canNext: _index < _episodes.length - 1,
            audioBadge:
                ep.isStreamEpisode && (ep.supportsDub || ep.supportsHindi)
                    ? _audio
                    : null,
            onTogglePlay: () => _runEmbedCmd('toggle'),
            onSeek: (sec) => _runEmbedCmd('seek', sec),
            onSeekBy: (delta) => _runEmbedCmd('seekBy', delta),
            onToggleMute: () => _runEmbedCmd('toggleMute'),
            onSpeedChanged: (s) {
              setState(() => _settings = _settings.copyWith(playbackSpeed: s));
              _runEmbedCmd('speed', s);
            },
            onFitChanged: (f) {
              setState(() => _settings = _settings.copyWith(videoFit: f));
              _runEmbedCmd('fit', f);
            },
            onPrev: _index > 0 ? () => _go(_index - 1) : null,
            onNext: _index < _episodes.length - 1 ? () => _go(_index + 1) : null,
            onCycleAudio: ep.isStreamEpisode &&
                    (ep.supportsDub || ep.supportsHindi)
                ? () {
                    final options = <String>[
                      'sub',
                      if (ep.supportsDub) 'dub',
                      if (ep.supportsHindi) 'hindi',
                    ];
                    final curIdx = options.indexOf(_audio);
                    _switchAudioTrack(options[(curIdx + 1) % options.length]);
                  }
                : null,
            onPickServer: ep.isStreamEpisode ? _pickServer : null,
            onReload: () => unawaited(_mountActiveStream()),
            onOpenSettings: _openPlayerSettings,
            onToggleFullscreen: () => unawaited(_setFullscreen(!_fullscreen)),
          ),
        if (!_isEmbedActive && _fullscreen && _showFsChrome)
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            child: Container(
              padding: const EdgeInsets.fromLTRB(8, 6, 8, 12),
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0xDC070812), Colors.transparent],
                ),
              ),
              child: Row(
                children: [
                  IconButton(
                    tooltip: 'Exit fullscreen',
                    onPressed: () => unawaited(_setFullscreen(false)),
                    icon: const Icon(Icons.arrow_back_rounded,
                        color: Colors.white),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          widget.anime.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 14,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        Text(
                          [
                            ep.label,
                            _audio.toUpperCase(),
                            _genericServerLabel(),
                          ].join(' · '),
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
                  ),
                  if (_index > 0)
                    IconButton(
                      tooltip: 'Previous episode',
                      onPressed: () => _go(_index - 1),
                      icon: const Icon(Icons.skip_previous_rounded,
                          color: Colors.white, size: 22),
                    ),
                  if (_index < _episodes.length - 1)
                    IconButton(
                      tooltip: 'Next episode',
                      onPressed: () => _go(_index + 1),
                      icon: const Icon(Icons.skip_next_rounded,
                          color: Colors.white, size: 22),
                    ),
                  if (ep.isStreamEpisode) ...[
                    if (ep.supportsDub || ep.supportsHindi)
                      TextButton(
                        onPressed: () {
                          final options = <String>[
                            'sub',
                            if (ep.supportsDub) 'dub',
                            if (ep.supportsHindi) 'hindi',
                          ];
                          final curIdx = options.indexOf(_audio);
                          final nextAudio =
                              options[(curIdx + 1) % options.length];
                          _switchAudioTrack(nextAudio);
                        },
                        style: TextButton.styleFrom(
                          foregroundColor: XcomixTheme.violet,
                          backgroundColor: Colors.black.withOpacity(0.55),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 9, vertical: 5),
                          minimumSize: Size.zero,
                        ),
                        child: Text(
                          _audio.toUpperCase(),
                          style: const TextStyle(
                              fontSize: 11, fontWeight: FontWeight.w900),
                        ),
                      ),
                    IconButton(
                      tooltip: 'Switch server',
                      onPressed: _pickServer,
                      icon: const Icon(Icons.dns_outlined,
                          color: Colors.white, size: 20),
                    ),
                  ],
                  IconButton(
                    tooltip: 'Player settings',
                    onPressed: _openPlayerSettings,
                    icon: const Icon(Icons.tune, color: Colors.white, size: 20),
                  ),
                  IconButton(
                    tooltip: 'Hide bar',
                    onPressed: _toggleFsChrome,
                    icon: const Icon(Icons.visibility_off_outlined,
                        color: Colors.white, size: 19),
                  ),
                ],
              ),
            ),
          ),
        if (!_isEmbedActive && _fullscreen && !_showFsChrome)
          Positioned(
            right: 8,
            top: 8,
            child: IconButton(
              tooltip: 'Show overlay',
              onPressed: _toggleFsChrome,
              icon: const Icon(Icons.tune_rounded,
                  color: Colors.white, size: 19),
              style: IconButton.styleFrom(
                backgroundColor: Colors.black.withOpacity(0.42),
              ),
            ),
          ),
        if (!_isEmbedActive)
          Positioned(
            right: 6,
            bottom: 4,
            child: IconButton(
              key: const Key('anime-player-fullscreen-button'),
              tooltip: _fullscreen ? 'Exit fullscreen' : 'Fullscreen',
              onPressed: () => unawaited(_setFullscreen(!_fullscreen)),
              icon: Icon(
                  _fullscreen ? Icons.fullscreen_exit : Icons.fullscreen,
                  color: Colors.white),
              style: IconButton.styleFrom(
                backgroundColor: Colors.black.withOpacity(0.42),
                minimumSize: const Size(36, 36),
                padding: const EdgeInsets.all(6),
              ),
            ),
          ),
      ],
    );
  }

  Widget _streamErrorOverlay() {
    final next = _nextPlayable;
    return Container(
      color: const Color(0xF2070812),
      padding: const EdgeInsets.all(16),
      child: Center(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.error_outline,
                size: 32,
                color: XcomixTheme.violet,
              ),
              const SizedBox(height: 10),
              const Text(
                'Could not play this episode',
                textAlign: TextAlign.center,
                style: TextStyle(
                    color: XcomixTheme.text,
                    fontSize: 15.5,
                    fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 6),
              Text(
                _streamError ?? 'Try again or switch server.',
                textAlign: TextAlign.center,
                style: const TextStyle(
                    color: XcomixTheme.dimText, fontSize: 12.5, height: 1.4),
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  FilledButton.icon(
                    onPressed: () =>
                        unawaited(_loadBackendStream(bypassCache: true, preservePosition: true)),
                    icon: const Icon(Icons.refresh_rounded, size: 16),
                    label: const Text('Retry'),
                    style: FilledButton.styleFrom(
                      backgroundColor: XcomixTheme.violet,
                      foregroundColor: const Color(0xFF0B0D1A),
                    ),
                  ),
                  if (_audio == 'dub' || _audio == 'hindi')
                    OutlinedButton.icon(
                      onPressed: () => _switchAudioTrack('sub'),
                      icon: const Icon(Icons.subtitles_outlined, size: 16),
                      label: const Text('Switch to SUB'),
                    ),
                  if (_selectedProvider != null)
                    OutlinedButton.icon(
                      onPressed: () {
                        setState(() => _selectedProvider = null);
                        unawaited(_loadBackendStream(bypassCache: true, preservePosition: true));
                      },
                      icon: const Icon(Icons.auto_awesome, size: 16),
                      label: const Text('Auto server'),
                    ),
                  if (_episode.providers.length > 1)
                    OutlinedButton.icon(
                      onPressed: _pickServer,
                      icon: const Icon(Icons.dns_outlined, size: 16),
                      label: const Text('Switch server'),
                    ),
                  if (next != null)
                    OutlinedButton.icon(
                      onPressed: () => _go(next),
                      icon: const Icon(Icons.skip_next, size: 16),
                      label: Text('Next: ${_episodes[next].label}'),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _embedErrorOverlay() {
    final next = _nextPlayable;
    return Container(
      key: const Key('anime-player-embed-error'),
      color: const Color(0xF2070812),
      padding: const EdgeInsets.all(16),
      child: Center(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.tv_off_outlined,
                  size: 34, color: XcomixTheme.dimText),
              const SizedBox(height: 12),
              const Text('This video cannot play inside the app',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      color: XcomixTheme.text,
                      fontSize: 16,
                      fontWeight: FontWeight.w800)),
              const SizedBox(height: 6),
              const Text(
                'The official channel does not allow in-app playback '
                'for this video. You can watch it on YouTube instead.',
                textAlign: TextAlign.center,
                style: TextStyle(
                    color: XcomixTheme.dimText, fontSize: 13, height: 1.4),
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                alignment: WrapAlignment.center,
                children: [
                  FilledButton.icon(
                    key: const Key('anime-player-watch-on-youtube'),
                    onPressed: _openOnYouTube,
                    icon: const Icon(Icons.open_in_new, size: 17),
                    label: const Text('Watch on YouTube'),
                    style: FilledButton.styleFrom(
                      backgroundColor: XcomixTheme.violet,
                      foregroundColor: const Color(0xFF0B0D1A),
                      textStyle: const TextStyle(fontWeight: FontWeight.w800),
                    ),
                  ),
                  if (next != null)
                    OutlinedButton.icon(
                      key: const Key('anime-player-next-playable'),
                      onPressed: () => _go(next),
                      icon: const Icon(Icons.skip_next, size: 17),
                      label: Text('Next: ${_episodes[next].label}'),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _episodeCard(int i) {
    final ep = _episodes[i];
    final playing = i == _index;
    final watched =
        !playing && AnimeLibrary.instance.hasWatchedVideo(ep.watchedKey);
    final descriptive = ep.descriptiveTitle(
        seriesTitle: widget.anime.title, romaji: widget.anime.romaji);
    final thumb =
        ep.thumbnail.isNotEmpty ? ep.thumbnail : widget.anime.coverUrl;
    final statusLabel = watched
        ? 'Watched'
        : (ep.isStreamEpisode
            ? (ep.audioTracks.isNotEmpty
                ? ep.audioTracks.map((a) => a.toUpperCase()).join(' / ')
                : (ep.site.isNotEmpty ? ep.site : 'Stream'))
            : (ep.site.contains('Muse') ? 'Muse Asia on YouTube' : 'YouTube'));
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: InkWell(
        key: ValueKey('anime-player-episode-$i'),
        onTap: playing ? null : () => _go(i),
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: playing
                ? XcomixTheme.violet.withOpacity(0.10)
                : Colors.white.withOpacity(0.04),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: playing
                  ? XcomixTheme.violet.withOpacity(0.7)
                  : XcomixTheme.glassBorder,
              width: playing ? 1.4 : 1,
            ),
          ),
          child: Row(
            children: [
              SizedBox(
                width: 92,
                child: AspectRatio(
                  aspectRatio: 16 / 9,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(9),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        AnimeCover(url: thumb, title: widget.anime.title),
                        Center(
                          child: Icon(
                            playing
                                ? Icons.equalizer
                                : Icons.play_circle_fill,
                            size: 26,
                            color: playing ? XcomixTheme.violet : Colors.white,
                          ),
                        ),
                        if (watched)
                          const Positioned(
                            right: 4,
                            top: 4,
                            child: Icon(Icons.check_circle,
                                size: 16, color: XcomixTheme.violet),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(ep.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  color: playing
                                      ? XcomixTheme.violet
                                      : XcomixTheme.text,
                                  fontSize: 14,
                                  fontWeight: FontWeight.w800)),
                        ),
                        if (playing) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: XcomixTheme.violet.withOpacity(0.16),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: const Text('NOW PLAYING',
                                style: TextStyle(
                                    color: XcomixTheme.violet,
                                    fontSize: 9,
                                    fontWeight: FontWeight.w900,
                                    letterSpacing: 0.8)),
                          ),
                        ],
                      ],
                    ),
                    if (descriptive.isNotEmpty &&
                        descriptive != ep.label) ...[
                      const SizedBox(height: 2),
                      Text(descriptive,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              color: Color(0xFFC9CEDE), fontSize: 12.5)),
                    ],
                    const SizedBox(height: 3),
                    Text(
                      statusLabel,
                      style: const TextStyle(
                          color: XcomixTheme.dimText, fontSize: 12),
                    ),
                  ],
                ),
              ),
              if (!playing)
                const Icon(Icons.chevron_right, color: XcomixTheme.dimText),
            ],
          ),
        ),
      ),
    );
  }

  Widget _streamControlsRow() {
    if (!_episode.isStreamEpisode) return const SizedBox.shrink();
    final extSubs = _watchPayload?.subtitles ?? const [];
    final allSubLabels = <String>[
      for (final s in extSubs) s.label,
      for (final s in _hlsSubtitleTracks) s.label,
    ];
    final hasSubs = allSubLabels.isNotEmpty;
    final hasServers = (_watchPayload?.streams.isNotEmpty ?? false) ||
        _episode.providers.isNotEmpty;
    final activeQualityLabel = _activeHlsLevel >= 0
        ? _hlsLevels
                .where((l) => l.index == _activeHlsLevel)
                .map((l) => l.label)
                .firstOrNull ??
            'Auto'
        : (_settings.preferredQuality > 0
            ? '${_settings.preferredQuality}p'
            : 'Auto');

    Widget gap() => const SizedBox(width: 8);

    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            // Show audio chips ONLY for verified available tracks on this episode.
            if (_episode.supportsDub || _episode.supportsHindi) ...[
              ChoiceChip(
                label: const Text('SUB'),
                selected: _audio == 'sub',
                selectedColor: XcomixTheme.violet.withOpacity(0.24),
                onSelected: (_) => _switchAudioTrack('sub'),
              ),
              gap(),
            ],
            if (_episode.supportsDub) ...[
              ChoiceChip(
                label: const Text('DUB'),
                selected: _audio == 'dub',
                selectedColor: XcomixTheme.violet.withOpacity(0.24),
                onSelected: (_) => _switchAudioTrack('dub'),
              ),
              gap(),
            ],
            if (_episode.supportsHindi) ...[
              ChoiceChip(
                label: const Text('HINDI'),
                selected: _audio == 'hindi',
                selectedColor: XcomixTheme.violet.withOpacity(0.24),
                onSelected: (_) => _switchAudioTrack('hindi'),
              ),
              gap(),
            ],
            if (hasServers) ...[
              ActionChip(
                avatar: const Icon(Icons.dns_outlined, size: 15),
                label: Text(_genericServerLabel()),
                onPressed: _pickServer,
              ),
              gap(),
            ],
            ActionChip(
              avatar: const Icon(Icons.high_quality_outlined, size: 15),
              label: Text(activeQualityLabel),
              onPressed: _openPlayerSettings,
            ),
            gap(),
            if (hasSubs) ...[
              ActionChip(
                avatar: const Icon(Icons.subtitles_outlined, size: 15),
                label: Text(
                  _subtitleIndex >= 0 && _subtitleIndex < allSubLabels.length
                      ? allSubLabels[_subtitleIndex]
                      : 'Subs Off',
                ),
                onPressed: _pickSubtitles,
              ),
              gap(),
            ],
            if (_hlsAudioTracks.length > 1) ...[
              ActionChip(
                avatar: const Icon(Icons.graphic_eq_rounded, size: 15),
                label: Text(
                  _activeHlsAudio >= 0 &&
                          _activeHlsAudio < _hlsAudioTracks.length
                      ? _hlsAudioTracks[_activeHlsAudio].label
                      : 'Audio',
                ),
                onPressed: _openPlayerSettings,
              ),
              gap(),
            ],
            ActionChip(
              avatar: const Icon(Icons.speed_rounded, size: 15),
              label: Text(
                '${_settings.playbackSpeed == 1.0 ? '1' : _settings.playbackSpeed}x',
              ),
              onPressed: _openPlayerSettings,
            ),
            gap(),
            ActionChip(
              avatar: const Icon(Icons.refresh_rounded, size: 15),
              label: const Text('Retry'),
              onPressed: () {
                setState(() => _selectedProvider = null);
                unawaited(_loadBackendStream(
                  bypassCache: true,
                  preservePosition: true,
                ));
              },
            ),
            gap(),
            ActionChip(
              key: const Key('anime-player-settings-chip'),
              avatar: const Icon(Icons.tune, size: 15),
              label: const Text('Settings'),
              onPressed: _openPlayerSettings,
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ep = _episode;
    final descriptive = ep.descriptiveTitle(
        seriesTitle: widget.anime.title, romaji: widget.anime.romaji);
    if (_fullscreen) {
      return Scaffold(
        backgroundColor: Colors.black,
        body: SafeArea(child: _playerArea()),
      );
    }
    return Scaffold(
      backgroundColor: XcomixTheme.background,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        title: Text(widget.anime.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: XcomixTheme.titleMedium),
        actions: [
          IconButton(
            key: const Key('anime-player-settings-button'),
            tooltip: 'Player settings',
            icon: const Icon(Icons.tune),
            onPressed: _openPlayerSettings,
          ),
        ],
      ),
      body: AuroraBackground(
        child: Column(
          children: [
            // Pinned 16:9 player stays visible while scrolling episodes & comments.
            AspectRatio(aspectRatio: 16 / 9, child: _playerArea()),
            Expanded(
              child: ListView(
                padding:
                    const EdgeInsets.only(bottom: 24 + kFloatingNavClearance),
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                  Text(widget.anime.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          color: XcomixTheme.text,
                          fontSize: 19,
                          fontWeight: FontWeight.w800,
                          height: 1.2)),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 9, vertical: 3),
                        decoration: BoxDecoration(
                          color: XcomixTheme.violet.withOpacity(0.14),
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                              color: XcomixTheme.violet.withOpacity(0.5)),
                        ),
                        child: Text(ep.label,
                            style: const TextStyle(
                                color: XcomixTheme.violet,
                                fontSize: 12,
                                fontWeight: FontWeight.w800)),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(_attribution,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                color: XcomixTheme.dimText,
                                fontSize: 12,
                                fontWeight: FontWeight.w600)),
                      ),
                    ],
                  ),
                  if (descriptive.isNotEmpty && descriptive != ep.label) ...[
                    const SizedBox(height: 8),
                    Text(descriptive,
                        style: const TextStyle(
                            color: Color(0xFFC9CEDE), fontSize: 13.5)),
                  ],
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      _actionButton(
                        icon: Icons.skip_previous,
                        label: 'Prev',
                        onPressed: _index > 0 ? () => _go(_index - 1) : null,
                      ),
                      const SizedBox(width: 8),
                      _actionButton(
                        icon: Icons.skip_next,
                        label: 'Next',
                        onPressed: _index < _episodes.length - 1
                            ? () => _go(_index + 1)
                            : null,
                      ),
                      const SizedBox(width: 8),
                      _actionButton(
                        icon: Icons.info_outline,
                        label: 'Info',
                        onPressed: _openInfo,
                      ),
                      const SizedBox(width: 8),
                      _actionButton(
                        key: const Key('anime-player-share-button'),
                        icon: Icons.share_outlined,
                        label: 'Share',
                        onPressed: _shareEpisode,
                      ),
                    ],
                  ),
                  _streamControlsRow(),
                ],
              ),
            ),
            if (_episodes.length > 1 && _episodes.length <= 6) ...[
              animeSectionHeader(
                  ep.isEpisode ? 'Episodes' : 'Highlights & trailers'),
              for (var i = 0; i < _episodes.length; i++)
                _episodeCard(i),
            ] else if (_episodes.length > 6) ...[
              Builder(
                builder: (_) {
                  final hasFiller = _episodes.any((e) => e.filler);
                  final filtered = _filteredEpisodes();
                  final paged = paginateEpisodeList(
                    filtered,
                    page: _epPage,
                    pageSize: _epPageSize,
                  );
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      animeSectionHeader(
                        ep.isEpisode
                            ? 'Episodes (${_episodes.length})'
                            : 'Highlights & trailers (${_episodes.length})',
                      ),
                      AnimeEpisodeControlsBar(
                        controller: _epSearchCtrl,
                        query: _epQuery,
                        onQueryChanged: (val) => setState(() {
                          _epQuery = val;
                          _epPage = 0;
                        }),
                        onClearQuery: () => setState(() {
                          _epSearchCtrl.clear();
                          _epQuery = '';
                          _epPage = _pageForCurrentEpisode();
                        }),
                        newestFirst: _newestFirst,
                        onToggleSort: () => setState(() {
                          _newestFirst = !_newestFirst;
                          _epPage = _pageForCurrentEpisode();
                        }),
                        hasFiller: hasFiller,
                        hideFiller: _hideFiller,
                        onToggleFiller: () => setState(() {
                          _hideFiller = !_hideFiller;
                          _epPage = _pageForCurrentEpisode();
                        }),
                        onJumpToCurrent: _jumpToCurrentEpisode,
                        filteredCount: filtered.length,
                        totalCount: _episodes.length,
                        horizontalPadding: 16,
                      ),
                      if (paged.totalPages > 1)
                        AnimeEpisodePaginationBar(
                          filtered: filtered,
                          currentPage: paged.page,
                          totalPages: paged.totalPages,
                          pageSize: _epPageSize,
                          onPageChanged: (p) => setState(() => _epPage = p),
                          onPageSizeChanged: (sz) => setState(() {
                            _epPageSize = sz;
                            _epPage = pageIndexForOriginalEpisode(
                              filtered,
                              _index,
                              pageSize: sz,
                            );
                          }),
                          horizontalPadding: 16,
                        ),
                      if (paged.items.isEmpty)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                          child: Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(16),
                            decoration: BoxDecoration(
                              color: Colors.white.withOpacity(0.04),
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(color: XcomixTheme.glassBorder),
                            ),
                            child: Column(
                              children: [
                                const Text(
                                  'No matching episodes',
                                  style: TextStyle(
                                    color: XcomixTheme.text,
                                    fontSize: 14,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                                const SizedBox(height: 8),
                                OutlinedButton(
                                  onPressed: _jumpToCurrentEpisode,
                                  child: const Text('Show all episodes'),
                                ),
                              ],
                            ),
                          ),
                        )
                      else ...[
                        for (final item in paged.items)
                          _episodeCard(item.originalIndex),
                        if (paged.totalPages > 1)
                          AnimeEpisodePaginationFooter(
                            currentPage: paged.page,
                            totalPages: paged.totalPages,
                            onPageChanged: (p) => setState(() => _epPage = p),
                            horizontalPadding: 16,
                          ),
                      ],
                    ],
                  );
                },
              ),
            ],
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 24, 16, 0),
              child: CommentsWidget(
                key: ValueKey(
                    'anime-ep-comments-${animeCommentKey(widget.anime)}-${animeEpisodeCommentKey(ep)}'),
                mangaId: animeCommentKey(widget.anime),
                chapterId: animeEpisodeCommentKey(ep),
                chapterLabel: ep.label,
                scopeLabel: ep.isEpisode
                    ? 'EPISODE COMMENTS'
                    : '${videoKindLabel(ep.effectiveKind).toUpperCase()} COMMENTS',
                emptyHint: ep.isEpisode
                    ? 'Be the first to share your thoughts on this episode.'
                    : 'Be the first to share your thoughts.',
                composerHint: ep.isEpisode
                    ? 'Write a comment on this episode…'
                    : 'Write a comment…',
              ),
            ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
