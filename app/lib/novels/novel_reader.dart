// Novel text reader (v1.9.0, controls fixed v1.9.1) — its own
// system, not the manga page reader: clean typography, persisted
// font/line/paragraph spacing, dark/sepia/light/true-black themes,
// brightness overlay, tap-zone paging, exact mid-chapter resume,
// auto-scroll, chapter drawer, prev/next with an end-of-chapter
// card, and an explicit Novel info action. No dead ends.
//
// v1.9.1 root causes fixed:
//  * Chapter order is normalized HERE (ascending by chapter number,
//    deduped by id) regardless of caller order — detail displays
//    newest-first, downloads/library hand over their own order, and
//    prev/next used to invert or disable wrongly.
//  * The full-screen translucent tap-zone overlay that sat OVER the
//    body is gone. One GestureDetector now wraps the body, so real
//    buttons (end card, error card) win the tap arena, scrolling
//    wins over taps, and only clean taps page/toggle chrome.
//    Paragraphs are plain Text (SelectableText's own tap recognizer
//    swallowed center taps on the text).
//  * openedFromDetail is honored: Novel info pops back to the
//    detail page it came from, or pushes DetailScreen when the
//    reader was opened from Library/Downloads/History.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../fx.dart';
import '../models.dart';
import '../reading_stats.dart';
import '../screens/detail.dart';
import '../store.dart';
import '../theme.dart';
import 'novel_downloads.dart';

enum NovelReaderTheme { dark, sepia, light, black }

enum NovelFontFamily { sans, serif, mono }

enum NovelMarginPreset { compact, normal, wide }

extension on NovelReaderTheme {
  Color get bg => switch (this) {
        NovelReaderTheme.dark => const Color(0xFF0B0E1A),
        NovelReaderTheme.sepia => const Color(0xFFF3E7CF),
        NovelReaderTheme.light => const Color(0xFFFAFAF7),
        NovelReaderTheme.black => Colors.black,
      };
  Color get fg => switch (this) {
        NovelReaderTheme.dark => const Color(0xFFE8EAF6),
        NovelReaderTheme.sepia => const Color(0xFF2A2118),
        NovelReaderTheme.light => const Color(0xFF1C1E26),
        NovelReaderTheme.black => const Color(0xFFD8DAE6),
      };
  Color get dim => fg.withOpacity(0.55);
  String get label => switch (this) {
        NovelReaderTheme.dark => 'Dark',
        NovelReaderTheme.sepia => 'Sepia',
        NovelReaderTheme.light => 'Light',
        NovelReaderTheme.black => 'Black',
      };
}

extension on NovelFontFamily {
  String get label => switch (this) {
        NovelFontFamily.sans => 'Sans',
        NovelFontFamily.serif => 'Serif',
        NovelFontFamily.mono => 'Mono',
      };
  String? get cssFamily => switch (this) {
        NovelFontFamily.sans => null,
        NovelFontFamily.serif => 'serif',
        NovelFontFamily.mono => 'monospace',
      };
}

extension on NovelMarginPreset {
  String get label => switch (this) {
        NovelMarginPreset.compact => 'Compact',
        NovelMarginPreset.normal => 'Normal',
        NovelMarginPreset.wide => 'Wide',
      };
  double get horizontalPadding => switch (this) {
        NovelMarginPreset.compact => 14.0,
        NovelMarginPreset.normal => 22.0,
        NovelMarginPreset.wide => 34.0,
      };
}

class NovelReaderSettings {
  double fontSize;
  double lineHeight;
  double paragraphSpacing;
  NovelReaderTheme theme;
  double brightness; // 0..0.7 black overlay
  double autoScrollSpeed; // px per second
  NovelFontFamily fontFamily;
  NovelMarginPreset margin;
  bool justify;
  int warmth; // 0=Off, 1=Soft, 2=Warm, 3=Amber

  NovelReaderSettings({
    this.fontSize = 18,
    this.lineHeight = 1.7,
    this.paragraphSpacing = 14,
    this.theme = NovelReaderTheme.dark,
    this.brightness = 0,
    this.autoScrollSpeed = 42,
    this.fontFamily = NovelFontFamily.sans,
    this.margin = NovelMarginPreset.normal,
    this.justify = false,
    this.warmth = 0,
  });

  static const _prefix = 'xcomix_novel_reader_';

  double get warmthOpacity => switch (warmth.clamp(0, 3)) {
        1 => 0.07,
        2 => 0.14,
        3 => 0.22,
        _ => 0.0,
      };

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    fontSize = p.getDouble('${_prefix}font') ?? fontSize;
    lineHeight = p.getDouble('${_prefix}line') ?? lineHeight;
    paragraphSpacing = p.getDouble('${_prefix}para') ?? paragraphSpacing;
    brightness = p.getDouble('${_prefix}bright') ?? brightness;
    autoScrollSpeed = p.getDouble('${_prefix}speed') ?? autoScrollSpeed;
    final t = p.getString('${_prefix}theme');
    theme = NovelReaderTheme.values.firstWhere(
      (e) => e.name == t,
      orElse: () => NovelReaderTheme.dark,
    );
    final ff = p.getString('${_prefix}family');
    fontFamily = NovelFontFamily.values.firstWhere(
      (e) => e.name == ff,
      orElse: () => NovelFontFamily.sans,
    );
    final m = p.getString('${_prefix}margin');
    margin = NovelMarginPreset.values.firstWhere(
      (e) => e.name == m,
      orElse: () => NovelMarginPreset.normal,
    );
    justify = p.getBool('${_prefix}justify') ?? justify;
    warmth = (p.getInt('${_prefix}warmth') ?? warmth).clamp(0, 3);
  }

  Future<void> save() async {
    final p = await SharedPreferences.getInstance();
    await p.setDouble('${_prefix}font', fontSize);
    await p.setDouble('${_prefix}line', lineHeight);
    await p.setDouble('${_prefix}para', paragraphSpacing);
    await p.setDouble('${_prefix}bright', brightness);
    await p.setDouble('${_prefix}speed', autoScrollSpeed);
    await p.setString('${_prefix}theme', theme.name);
    await p.setString('${_prefix}family', fontFamily.name);
    await p.setString('${_prefix}margin', margin.name);
    await p.setBool('${_prefix}justify', justify);
    await p.setInt('${_prefix}warmth', warmth.clamp(0, 3));
  }
}

/// Numeric chapter order key: the parsed number field first
/// ("12", "12.5"), then a "Chapter N" title. Null when neither
/// carries a number (prologues/extras with bare titles).
double? novelChapterSortNumber(Chapter chapter) {
  final direct = double.tryParse(chapter.number.trim());
  if (direct != null) return direct;
  final inNumber = RegExp(r'(\d+(?:\.\d+)?)').firstMatch(chapter.number);
  if (inNumber != null) return double.tryParse(inNumber.group(1)!);
  final inTitle = RegExp(r'chapter\s*(\d+(?:\.\d+)?)', caseSensitive: false)
      .firstMatch(chapter.title);
  return inTitle == null ? null : double.tryParse(inTitle.group(1)!);
}

/// The reader's chapter list, always ascending (chapter 1 first)
/// and deduped by id, whatever order the caller handed over.
/// [ensure] (the chapter being read) is inserted when missing, so
/// prev/next and the drawer always contain the current chapter.
List<Chapter> normalizeNovelChapters(
  Iterable<Chapter> chapters, {
  Chapter? ensure,
}) {
  final seen = <String>{};
  final list = <Chapter>[];
  for (final c in chapters) {
    if (c.id.isEmpty || !seen.add(c.id)) continue;
    list.add(c);
  }
  if (ensure != null && ensure.id.isNotEmpty && seen.add(ensure.id)) {
    list.add(ensure);
  }
  final numbers = [for (final c in list) novelChapterSortNumber(c)];
  final numbered = numbers.whereType<double>().toList();
  if (numbered.length < 2 || numbered.length * 2 < list.length) {
    // Mostly unnumbered: trust the caller's order, unless the
    // numbered subsequence is clearly newest-first.
    var descending = numbered.length >= 2;
    for (var i = 1; i < numbered.length && descending; i++) {
      if (numbered[i] >= numbered[i - 1]) descending = false;
    }
    return descending ? list.reversed.toList() : list;
  }
  final indexed = list.asMap().entries.toList()
    ..sort((a, b) {
      final na = numbers[a.key];
      final nb = numbers[b.key];
      if (na != null && nb != null) {
        final cmp = na.compareTo(nb);
        if (cmp != 0) return cmp;
      } else if (na != null) {
        return -1; // numbered chapters before unnumbered extras
      } else if (nb != null) {
        return 1;
      }
      return a.key.compareTo(b.key); // stable for equal numbers
    });
  return [for (final e in indexed) e.value];
}

class NovelReaderScreen extends StatefulWidget {
  final Manga manga;
  final Chapter chapter;
  final List<Chapter> allChapters;

  /// True when pushed from the novel's detail page: Novel info
  /// then pops back to that page instead of pushing a duplicate.
  final bool openedFromDetail;

  const NovelReaderScreen({
    super.key,
    required this.manga,
    required this.chapter,
    required this.allChapters,
    this.openedFromDetail = false,
  });

  @override
  State<NovelReaderScreen> createState() => _NovelReaderScreenState();
}

class _NovelReaderScreenState extends State<NovelReaderScreen>
    with WidgetsBindingObserver {
  late final AppStore _store;
  late Chapter _chapter;
  late List<Chapter> _chapters;
  List<String>? _paragraphs;
  int _wordCount = 0;
  Object? _error;
  bool _loading = true;
  bool _chrome = true;
  bool _recorded = false;
  bool _autoScrolling = false;
  Timer? _autoTimer;
  DateTime? _autoLastTick;
  Timer? _saveTimer;
  Timer? _statsTimer;
  DateTime? _statsSessionStart;
  String _statsAccountKey = 'guest';
  double _progress = 0;

  final _scroll = ScrollController();
  final _settings = NovelReaderSettings();

  int get _index => _chapters.indexWhere((c) => c.id == _chapter.id);
  Chapter? get _prev => _index > 0 ? _chapters[_index - 1] : null;
  Chapter? get _next => _index >= 0 && _index + 1 < _chapters.length
      ? _chapters[_index + 1]
      : null;

  @override
  void initState() {
    super.initState();
    _store = context.read<AppStore>();
    _statsAccountKey =
        ReadingStatsStore.accountKey(_store.user, _store.loggedIn);
    _chapter = widget.chapter;
    _chapters =
        normalizeNovelChapters(widget.allChapters, ensure: widget.chapter);
    _scroll.addListener(_onScroll);
    WidgetsBinding.instance.addObserver(this);
    _statsSessionStart = DateTime.now();
    _statsTimer = Timer.periodic(
        const Duration(seconds: 15), (_) => _flushReadingStats());
    unawaited(WakelockPlus.enable().catchError((_) {}));
    _init();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden) {
      _stopAutoScroll();
      _savePosition();
      _flushReadingStats();
    } else if (state == AppLifecycleState.resumed) {
      _statsSessionStart = DateTime.now();
      _applySystemUiMode();
    }
  }

  void _applySystemUiMode() {
    unawaited(SystemChrome.setEnabledSystemUIMode(
      _chrome ? SystemUiMode.edgeToEdge : SystemUiMode.immersiveSticky,
    ).catchError((_) {}));
  }

  void _flushReadingStats({String? chapterId}) {
    final start = _statsSessionStart;
    final now = DateTime.now();
    _statsSessionStart = now;
    final seconds = start == null ? 0 : now.difference(start).inSeconds;
    if (seconds < 5 && chapterId == null) return;
    unawaited(ReadingStatsStore.record(
      _statsAccountKey,
      seconds: seconds >= 5 ? seconds : 0,
      chapterId: chapterId,
      now: now,
    ));
  }

  Future<void> _init() async {
    // Opened from History/Library with a single chapter: fetch the
    // full list in the background so prev/next + drawer work.
    if (_chapters.length <= 1) {
      unawaited(() async {
        try {
          final d = await _store.catalog
              .detail(widget.manga)
              .timeout(const Duration(seconds: 90));
          if (mounted && d.chapters.isNotEmpty) {
            setState(() => _chapters =
                normalizeNovelChapters(d.chapters, ensure: _chapter));
          }
        } catch (e) { debugPrint('ignored error: $e'); }
      }());
    }
    await _settings.load();
    if (mounted) setState(() {});
    await _load(_chapter, restore: true);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _autoTimer?.cancel();
    _saveTimer?.cancel();
    _statsTimer?.cancel();
    _savePosition();
    _flushReadingStats();
    _scroll.dispose();
    unawaited(
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge)
            .catchError((_) {}));
    unawaited(WakelockPlus.disable().catchError((_) {}));
    super.dispose();
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final max = _scroll.position.maxScrollExtent;
    final p = max <= 0 ? 1.0 : (_scroll.offset / max).clamp(0.0, 1.0);
    if ((p - _progress).abs() > 0.002 && mounted) {
      setState(() => _progress = p);
    }
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 600), _savePosition);
  }

  void _savePosition() {
    // Only a rendered chapter has a position worth saving; saving
    // from the loading/error state would wipe the resume point.
    if (!_scroll.hasClients || _paragraphs == null) return;
    final max = _scroll.position.maxScrollExtent;
    final fraction = max <= 0 ? 0.0 : (_scroll.offset / max).clamp(0.0, 1.0);
    // Fraction (not pixels) so resume survives font-size changes.
    unawaited(_store.savePosition(_chapter.id, fraction, mode: 'novel'));
  }

  Future<void> _load(Chapter chapter, {bool restore = false}) async {
    _stopAutoScroll();
    setState(() {
      _chapter = chapter;
      _loading = true;
      _error = null;
      _paragraphs = null;
      _progress = 0;
      _recorded = false;
    });
    try {
      final downloaded =
          await NovelDownloads.instance.paragraphsFor(chapter.id);
      final paras = downloaded ??
          await _store.catalog
              .chapterText(widget.manga, chapter)
              .timeout(const Duration(seconds: 90));
      if (paras.isEmpty) {
        throw StateError('Chapter text unavailable');
      }
      if (!mounted || _chapter.id != chapter.id) return;
      final words = paras.fold<int>(
        0,
        (sum, p) =>
            sum + p.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length,
      );
      setState(() {
        _paragraphs = paras;
        _wordCount = words;
        _loading = false;
      });
      _recordOpened(chapter);
      final fraction =
          restore ? (_store.getPosition(chapter.id, mode: 'novel') ?? 0) : 0.0;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scroll.hasClients) return;
        final max = _scroll.position.maxScrollExtent;
        if (fraction > 0.001 && fraction < 0.999 && max > 0) {
          _scroll.jumpTo(max * fraction);
        } else {
          _scroll.jumpTo(0);
        }
        _onScroll();
      });
    } catch (e) {
      if (!mounted || _chapter.id != chapter.id) return;
      setState(() {
        _loading = false;
        _error = e;
      });
    }
  }

  void _recordOpened(Chapter chapter) {
    if (_recorded) return;
    _recorded = true;
    unawaited(_store.recordContinue(widget.manga, chapter.id));
    unawaited(
        _store.setChapterRead(widget.manga, chapter, true, syncHistory: false));
    _store.viewEvents
        .recordChapter(widget.manga.id, chapter.id, title: widget.manga.title);
    _flushReadingStats(chapterId: chapter.id);
    if (_store.loggedIn) {
      unawaited(_store.api
          .pushHistory(widget.manga.id, chapter.id,
              title: widget.manga.title,
              slug: widget.manga.slug,
              coverUrl: widget.manga.coverUrl,
              isAdult: false,
              sourceUrl: widget.manga.sourceUrl)
          .catchError((_) {}));
    }
  }

  void _goChapter(Chapter? chapter) {
    if (chapter == null || chapter.id == _chapter.id) return;
    _savePosition();
    _load(chapter, restore: true);
  }

  void _goBack() {
    _savePosition();
    Navigator.of(context).maybePop();
  }

  /// Novel info: pop back to the detail page this reader came
  /// from, or push it fresh when opened from Library, Downloads
  /// or History. From that pushed detail, chapters open with
  /// openedFromDetail, so info pops again — no stacking loop.
  void _openInfo() {
    _savePosition();
    if (widget.openedFromDetail) {
      Navigator.of(context).maybePop();
      return;
    }
    final offlineDetail =
        NovelDownloads.instance.offlineDetailFor(widget.manga.id);
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => DetailScreen(
        manga: widget.manga,
        initialDetail: _store.offline ? offlineDetail : null,
      ),
    ));
  }

  void _pageBy(double direction) {
    if (!_scroll.hasClients || _paragraphs == null) return;
    _stopAutoScroll();
    final target =
        (_scroll.offset + direction * _scroll.position.viewportDimension * 0.88)
            .clamp(0.0, _scroll.position.maxScrollExtent);
    _scroll.animateTo(target,
        duration: const Duration(milliseconds: 320),
        curve: Curves.easeOutCubic);
  }

  /// Clean body taps only: left third pages back, right third
  /// pages forward, center toggles the chrome. Drags scroll (the
  /// scrollable wins the arena) and real buttons win over this.
  void _onBodyTap(Offset position, double width) {
    if (width <= 0) return;
    final x = position.dx / width;
    if (x < 0.3) {
      _pageBy(-1);
    } else if (x > 0.7) {
      _pageBy(1);
    } else {
      setState(() => _chrome = !_chrome);
      _applySystemUiMode();
    }
  }

  void _toggleAutoScroll() {
    if (_autoScrolling) {
      _stopAutoScroll();
      return;
    }
    // Nothing to scroll (loading, error, short chapter, already
    // at the end): stay honestly off instead of arming a timer
    // that starts moving the next chapter on its own.
    if (_paragraphs == null || !_scroll.hasClients) return;
    final max = _scroll.position.maxScrollExtent;
    if (max <= 0 || _scroll.offset >= max - 1) return;
    setState(() => _autoScrolling = true);
    _autoLastTick = DateTime.now();
    _autoTimer = Timer.periodic(const Duration(milliseconds: 16), (_) {
      if (!_scroll.hasClients) {
        _stopAutoScroll();
        return;
      }
      final now = DateTime.now();
      final last = _autoLastTick ?? now;
      _autoLastTick = now;
      final dt = now.difference(last).inMicroseconds / 1000000.0;
      if (dt <= 0) return;
      final clampedDt = dt > 0.25 ? 0.25 : dt;
      final max = _scroll.position.maxScrollExtent;
      // Speed is read every tick, so the settings slider applies
      // live while auto-scrolling.
      final next = _scroll.offset + _settings.autoScrollSpeed * clampedDt;
      if (next >= max) {
        _scroll.jumpTo(max);
        _stopAutoScroll();
      } else {
        _scroll.jumpTo(next);
      }
    });
  }

  void _stopAutoScroll() {
    _autoTimer?.cancel();
    _autoTimer = null;
    _autoLastTick = null;
    if (_autoScrolling && mounted) {
      setState(() => _autoScrolling = false);
    } else {
      _autoScrolling = false;
    }
  }

  void _seekToFraction(double fraction) {
    if (!_scroll.hasClients || _paragraphs == null) return;
    _stopAutoScroll();
    final f = fraction.clamp(0.0, 1.0);
    final max = _scroll.position.maxScrollExtent;
    if (max <= 0) return;
    _scroll.jumpTo(max * f);
  }

  String _readingMetaLabel() {
    final idx = _index >= 0 ? _index + 1 : 1;
    final mins = (_wordCount / 220).ceil().clamp(1, 999);
    final parts = <String>[
      if (_wordCount > 0) '~$mins min read',
      if (_wordCount > 0) '$_wordCount words',
      'Ch. $idx / ${_chapters.length}',
    ];
    return parts.join('  ·  ');
  }

  @override
  Widget build(BuildContext context) {
    final theme = _settings.theme;
    return Scaffold(
      backgroundColor: theme.bg,
      body: Stack(
        children: [
          Positioned.fill(
            child: LayoutBuilder(
              builder: (context, constraints) => GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTapUp: (details) =>
                    _onBodyTap(details.localPosition, constraints.maxWidth),
                child: _body(theme),
              ),
            ),
          ),
          if (_settings.warmthOpacity > 0)
            Positioned.fill(
              child: IgnorePointer(
                child: Container(
                    color: const Color(0xFFD96C33)
                        .withOpacity(_settings.warmthOpacity)),
              ),
            ),
          if (_settings.brightness > 0)
            Positioned.fill(
              child: IgnorePointer(
                child: Container(
                    color: Colors.black.withOpacity(_settings.brightness)),
              ),
            ),
          if (_chrome) _topBar(theme),
          if (_chrome) _bottomBar(theme),
        ],
      ),
    );
  }

  Widget _body(NovelReaderTheme theme) {
    if (_loading) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(color: XcomixTheme.violet),
            const SizedBox(height: 16),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32),
              child: Text(_chapter.title,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: theme.dim, fontSize: 14)),
            ),
            const SizedBox(height: 8),
            TextButton(
              key: const Key('novel-reader-loading-back'),
              onPressed: _goBack,
              style: TextButton.styleFrom(
                  minimumSize: const Size(88, 48), foregroundColor: theme.fg),
              child: const Text('Back'),
            ),
          ],
        ),
      );
    }
    if (_error != null || _paragraphs == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Icon(Icons.cloud_off_outlined, size: 44, color: theme.dim),
              const SizedBox(height: 16),
              Text(
                userFacingError(_error ?? '') ??
                    'This chapter could not be loaded.',
                textAlign: TextAlign.center,
                style: TextStyle(color: theme.fg, fontSize: 16, height: 1.4),
              ),
              const SizedBox(height: 20),
              FilledButton(
                key: const Key('novel-reader-error-retry'),
                onPressed: () => _load(_chapter, restore: true),
                style: FilledButton.styleFrom(minimumSize: const Size(0, 52)),
                child: const Text('Retry'),
              ),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                key: const Key('novel-reader-error-info'),
                onPressed: _openInfo,
                style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 52),
                    foregroundColor: theme.fg,
                    side: BorderSide(color: theme.dim)),
                icon: const Icon(Icons.info_outline),
                label: const Text('Novel info'),
              ),
              TextButton(
                key: const Key('novel-reader-error-back'),
                onPressed: _goBack,
                style: TextButton.styleFrom(
                    minimumSize: const Size(0, 48), foregroundColor: theme.fg),
                child: const Text('Back'),
              ),
            ],
          ),
        ),
      );
    }
    final paras = _paragraphs!;
    final padH = _settings.margin.horizontalPadding;
    final family = _settings.fontFamily.cssFamily;
    return NotificationListener<ScrollStartNotification>(
      onNotification: (n) {
        // A real finger drag takes over from auto-scroll.
        if (n.dragDetails != null) _stopAutoScroll();
        return false;
      },
      child: ListView.builder(
        controller: _scroll,
        padding: EdgeInsets.fromLTRB(padH, 96, padH, 148),
        itemCount: paras.length + 2,
        itemBuilder: (context, i) {
          if (i == 0) {
            return Padding(
              padding: const EdgeInsets.only(bottom: 28),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(widget.manga.title,
                      style: TextStyle(
                          color: theme.dim,
                          fontSize: 13,
                          fontFamily: family,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.6)),
                  const SizedBox(height: 8),
                  Text(_chapter.title,
                      style: TextStyle(
                          color: theme.fg,
                          fontSize: 25,
                          fontFamily: family,
                          fontWeight: FontWeight.w800,
                          height: 1.25)),
                  const SizedBox(height: 10),
                  Text(
                    _readingMetaLabel(),
                    style: TextStyle(
                      color: theme.dim,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Divider(height: 1, color: theme.dim.withOpacity(0.25)),
                ],
              ),
            );
          }
          if (i == paras.length + 1) return _endCard(theme);
          return Padding(
            padding: EdgeInsets.only(bottom: _settings.paragraphSpacing),
            // Plain Text on purpose: SelectableText's tap recognizer
            // swallowed the tap zones over the words.
            child: Text(
              paras[i - 1],
              textAlign:
                  _settings.justify ? TextAlign.justify : TextAlign.start,
              style: TextStyle(
                color: theme.fg,
                fontSize: _settings.fontSize,
                height: _settings.lineHeight,
                fontFamily: family,
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _endCard(NovelReaderTheme theme) {
    final prev = _prev;
    final next = _next;
    return Padding(
      padding: const EdgeInsets.only(top: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Divider(color: theme.dim.withOpacity(0.4)),
          const SizedBox(height: 20),
          Text('End of ${_chapter.title}',
              textAlign: TextAlign.center,
              style: TextStyle(color: theme.dim, fontSize: 14)),
          const SizedBox(height: 16),
          if (next != null)
            FilledButton.icon(
              key: const Key('novel-reader-end-next'),
              onPressed: () => _goChapter(next),
              style: FilledButton.styleFrom(minimumSize: const Size(0, 54)),
              icon: const Icon(Icons.arrow_forward),
              label: Text('Next: ${next.title}',
                  maxLines: 1, overflow: TextOverflow.ellipsis),
            )
          else
            Text('You are at the latest chapter.',
                textAlign: TextAlign.center,
                style: TextStyle(color: theme.dim, fontSize: 14)),
          if (prev != null) ...[
            const SizedBox(height: 10),
            OutlinedButton.icon(
              key: const Key('novel-reader-end-prev'),
              onPressed: () => _goChapter(prev),
              style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 52),
                  foregroundColor: theme.fg,
                  side: BorderSide(color: theme.dim)),
              icon: const Icon(Icons.arrow_back),
              label: Text('Previous: ${prev.title}',
                  maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
          ],
          const SizedBox(height: 6),
          TextButton.icon(
            key: const Key('novel-reader-end-info'),
            onPressed: _openInfo,
            style: TextButton.styleFrom(
                minimumSize: const Size(0, 52), foregroundColor: theme.fg),
            icon: const Icon(Icons.info_outline),
            label: const Text('Novel info'),
          ),
        ],
      ),
    );
  }

  Widget _topBar(NovelReaderTheme theme) {
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: Container(
        decoration: BoxDecoration(
          color: theme.bg.withOpacity(0.96),
          border:
              Border(bottom: BorderSide(color: theme.dim.withOpacity(0.25))),
        ),
        padding: EdgeInsets.only(
            top: MediaQuery.paddingOf(context).top + 4,
            left: 4,
            right: 4,
            bottom: 4),
        child: Row(
          children: [
            IconButton(
              key: const Key('novel-reader-back'),
              tooltip: 'Back',
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              icon: Icon(Icons.arrow_back, color: theme.fg),
              onPressed: _goBack,
            ),
            Expanded(
              child: InkWell(
                onTap: _openInfo,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(widget.manga.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              color: theme.fg,
                              fontSize: 15,
                              fontWeight: FontWeight.w800)),
                      Text(_chapter.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: theme.dim, fontSize: 12)),
                    ],
                  ),
                ),
              ),
            ),
            IconButton(
              key: const Key('novel-reader-info'),
              tooltip: 'Novel info',
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              icon: Icon(Icons.info_outline, color: theme.fg),
              onPressed: _openInfo,
            ),
            IconButton(
              key: const Key('novel-reader-chapters'),
              tooltip: 'Chapters',
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              icon: Icon(Icons.format_list_bulleted, color: theme.fg),
              onPressed: _showChapterDrawer,
            ),
            IconButton(
              key: const Key('novel-reader-settings'),
              tooltip: 'Reading settings',
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              icon: Icon(Icons.text_fields, color: theme.fg),
              onPressed: _showSettings,
            ),
          ],
        ),
      ),
    );
  }

  Widget _bottomBar(NovelReaderTheme theme) {
    final number = _chapter.number.trim();
    final chapterLabel = number.isNotEmpty
        ? 'Ch. $number'
        : '${_index + 1} of ${_chapters.length}';
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: Container(
        decoration: BoxDecoration(
          color: theme.bg.withOpacity(0.96),
          border: Border(top: BorderSide(color: theme.dim.withOpacity(0.25))),
        ),
        padding: EdgeInsets.only(
            left: 8,
            right: 8,
            top: 6,
            bottom: MediaQuery.paddingOf(context).bottom + 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            LayoutBuilder(
              builder: (_, constraints) {
                final w = constraints.maxWidth;
                final knobX = (_progress * w).clamp(5.0, w - 5.0);
                return GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapDown: (d) => _seekToFraction(d.localPosition.dx / w),
                  onHorizontalDragUpdate: (d) =>
                      _seekToFraction(d.localPosition.dx / w),
                  child: SizedBox(
                    height: 20,
                    child: Stack(
                      alignment: Alignment.centerLeft,
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(2),
                          child: LinearProgressIndicator(
                            value: _progress,
                            minHeight: 4,
                            semanticsLabel: 'Reading progress',
                            backgroundColor: theme.dim.withOpacity(0.25),
                            color: XcomixTheme.violet,
                          ),
                        ),
                        Positioned(
                          left: knobX - 5,
                          child: Container(
                            width: 10,
                            height: 10,
                            decoration: BoxDecoration(
                              color: XcomixTheme.violet,
                              shape: BoxShape.circle,
                              border: Border.all(color: theme.bg, width: 1.5),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
            const SizedBox(height: 2),
            Row(
              children: [
                _barButton(
                  theme,
                  key: const Key('novel-reader-prev'),
                  tooltip: 'Previous chapter',
                  icon: Icons.skip_previous,
                  label: 'Prev',
                  onPressed: _prev == null ? null : () => _goChapter(_prev),
                ),
                _barButton(
                  theme,
                  key: const Key('novel-reader-auto'),
                  tooltip: _autoScrolling ? 'Pause auto-scroll' : 'Auto-scroll',
                  icon: _autoScrolling ? Icons.pause_circle : Icons.play_circle,
                  label: _autoScrolling ? 'Pause' : 'Auto',
                  onPressed: _toggleAutoScroll,
                ),
                Expanded(
                  child: Text(
                    '${(_progress * 100).round()}%  ·  $chapterLabel',
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: theme.dim, fontSize: 13),
                  ),
                ),
                _barButton(
                  theme,
                  key: const Key('novel-reader-next'),
                  tooltip: 'Next chapter',
                  icon: Icons.skip_next,
                  label: 'Next',
                  iconAfterLabel: true,
                  onPressed: _next == null ? null : () => _goChapter(_next),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _barButton(
    NovelReaderTheme theme, {
    required Key key,
    required String tooltip,
    required IconData icon,
    required String label,
    required VoidCallback? onPressed,
    bool iconAfterLabel = false,
  }) {
    final style = TextButton.styleFrom(
      minimumSize: const Size(68, 52),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      foregroundColor: theme.fg,
      disabledForegroundColor: theme.dim.withOpacity(0.5),
    );
    final button = iconAfterLabel
        ? TextButton(
            key: key,
            onPressed: onPressed,
            style: style,
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Text(label),
              const SizedBox(width: 4),
              Icon(icon),
            ]),
          )
        : TextButton.icon(
            key: key,
            onPressed: onPressed,
            style: style,
            icon: Icon(icon),
            label: Text(label),
          );
    return Tooltip(message: tooltip, child: button);
  }

  void _showChapterDrawer() {
    final theme = _settings.theme;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: theme.bg,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => _ChapterDrawer(
        theme: theme,
        chapters: _chapters,
        currentId: _chapter.id,
        mangaTitle: widget.manga.title,
        onSelect: (chapter) {
          Navigator.of(sheetContext).pop();
          _goChapter(chapter);
        },
        onInfo: () {
          Navigator.of(sheetContext).pop();
          _openInfo();
        },
      ),
    );
  }

  void _showSettings() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => _ReaderSettingsSheet(
        settings: _settings,
        // Every change rebuilds the reader behind the sheet,
        // preserves reading fraction across reflow, and persists.
        onChanged: () {
          double? fraction;
          if (_scroll.hasClients && _paragraphs != null) {
            final max = _scroll.position.maxScrollExtent;
            if (max > 0) fraction = (_scroll.offset / max).clamp(0.0, 1.0);
          }
          if (mounted) setState(() {});
          if (fraction != null) {
            final f = fraction;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted || !_scroll.hasClients) return;
              final max = _scroll.position.maxScrollExtent;
              if (max > 0) _scroll.jumpTo((max * f).clamp(0.0, max));
            });
          }
          unawaited(_settings.save());
        },
      ),
    );
  }
}

/// Chapter list sheet: ascending order (chapter 1 first, matching
/// prev/next), opened scrolled to the current chapter, with a
/// labeled Novel info row and an explicit close button.
class _ChapterDrawer extends StatefulWidget {
  final NovelReaderTheme theme;
  final List<Chapter> chapters;
  final String currentId;
  final String mangaTitle;
  final ValueChanged<Chapter> onSelect;
  final VoidCallback onInfo;

  const _ChapterDrawer({
    required this.theme,
    required this.chapters,
    required this.currentId,
    required this.mangaTitle,
    required this.onSelect,
    required this.onInfo,
  });

  @override
  State<_ChapterDrawer> createState() => _ChapterDrawerState();
}

class _ChapterDrawerState extends State<_ChapterDrawer> {
  static const _tileHeight = 56.0;
  late final ScrollController _controller;
  final TextEditingController _search = TextEditingController();
  String _query = '';
  bool _descending = false; // Default MUST remain ascending.

  @override
  void initState() {
    super.initState();
    final current = widget.chapters.indexWhere((c) => c.id == widget.currentId);
    _controller = ScrollController(
        initialScrollOffset: current > 8 ? (current - 4) * _tileHeight : 0);
  }

  @override
  void dispose() {
    _search.dispose();
    _controller.dispose();
    super.dispose();
  }

  List<Chapter> _filtered() {
    final base = _descending
        ? widget.chapters.reversed.toList()
        : widget.chapters;
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return base;
    return base
        .where((c) =>
            c.title.toLowerCase().contains(q) ||
            c.number.toLowerCase().contains(q))
        .toList();
  }

  void _jumpToCurrent(List<Chapter> list) {
    final idx = list.indexWhere((c) => c.id == widget.currentId);
    if (idx < 0 || !_controller.hasClients) return;
    final target = ((idx - 3).clamp(0, list.length) * _tileHeight)
        .clamp(0.0, _controller.position.maxScrollExtent);
    _controller.animateTo(target,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic);
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final visible = _filtered();
    return SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.78,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 8, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text('Chapters',
                      style: TextStyle(
                          color: theme.fg,
                          fontSize: 18,
                          fontWeight: FontWeight.w800)),
                ),
                Text('${visible.length}/${widget.chapters.length}',
                    style: TextStyle(color: theme.dim, fontSize: 12.5)),
                IconButton(
                  tooltip: 'Jump to current chapter',
                  constraints:
                      const BoxConstraints(minWidth: 44, minHeight: 44),
                  icon: Icon(Icons.my_location, color: theme.fg, size: 19),
                  onPressed: () => _jumpToCurrent(visible),
                ),
                IconButton(
                  tooltip: _descending ? 'Sort oldest first' : 'Sort newest first',
                  constraints:
                      const BoxConstraints(minWidth: 44, minHeight: 44),
                  icon: Icon(
                    _descending ? Icons.south : Icons.north,
                    color: theme.fg,
                    size: 19,
                  ),
                  onPressed: () => setState(() => _descending = !_descending),
                ),
                IconButton(
                  key: const Key('novel-reader-drawer-close'),
                  tooltip: 'Close chapters',
                  constraints:
                      const BoxConstraints(minWidth: 48, minHeight: 48),
                  icon: Icon(Icons.close, color: theme.fg),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
            child: TextField(
              controller: _search,
              onChanged: (v) => setState(() => _query = v),
              style: TextStyle(color: theme.fg, fontSize: 13.5),
              decoration: InputDecoration(
                isDense: true,
                hintText: 'Search chapters…',
                hintStyle: TextStyle(color: theme.dim),
                prefixIcon: Icon(Icons.search, size: 18, color: theme.dim),
                suffixIcon: _query.isNotEmpty
                    ? IconButton(
                        icon: Icon(Icons.clear, size: 17, color: theme.dim),
                        onPressed: () {
                          _search.clear();
                          setState(() => _query = '');
                        },
                      )
                    : null,
                filled: true,
                fillColor: theme.fg.withOpacity(0.06),
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide(color: theme.dim.withOpacity(0.2)),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide(color: theme.dim.withOpacity(0.2)),
                ),
              ),
            ),
          ),
          ListTile(
            key: const Key('novel-reader-drawer-info'),
            minTileHeight: 52,
            leading: Icon(Icons.info_outline, color: theme.fg),
            title: Text('Novel info',
                style: TextStyle(color: theme.fg, fontWeight: FontWeight.w700)),
            subtitle: Text(widget.mangaTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: theme.dim, fontSize: 12)),
            onTap: widget.onInfo,
          ),
          Divider(height: 1, color: theme.dim.withOpacity(0.3)),
          Expanded(
            child: visible.isEmpty
                ? Center(
                    child: Text(
                      'No chapters match "$_query".',
                      style: TextStyle(color: theme.dim, fontSize: 13.5),
                    ),
                  )
                : ListView.builder(
                    controller: _controller,
                    itemExtent: _tileHeight,
                    itemCount: visible.length,
                    itemBuilder: (_, i) {
                      final c = visible[i];
                      final selected = c.id == widget.currentId;
                      return ListTile(
                        key: ValueKey('novel-drawer-${c.id}'),
                        minTileHeight: _tileHeight,
                        selected: selected,
                        selectedTileColor: XcomixTheme.violet.withOpacity(0.14),
                        leading: selected
                            ? const Icon(Icons.play_arrow,
                                color: XcomixTheme.violet, size: 20)
                            : null,
                        title: Text(c.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                color: selected ? XcomixTheme.violet : theme.fg,
                                fontWeight: selected
                                    ? FontWeight.w800
                                    : FontWeight.w500)),
                        trailing: NovelDownloads.instance.isDownloaded(c.id)
                            ? Icon(Icons.download_done,
                                size: 18, color: theme.dim)
                            : null,
                        onTap: () {
                          if (selected) {
                            Navigator.of(context).pop();
                          } else {
                            widget.onSelect(c);
                          }
                        },
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

/// Reading settings sheet. Owns its rebuilds and reports every
/// change up so the reader re-renders and persists immediately.
class _ReaderSettingsSheet extends StatefulWidget {
  final NovelReaderSettings settings;
  final VoidCallback onChanged;

  const _ReaderSettingsSheet({
    required this.settings,
    required this.onChanged,
  });

  @override
  State<_ReaderSettingsSheet> createState() => _ReaderSettingsSheetState();
}

class _ReaderSettingsSheetState extends State<_ReaderSettingsSheet> {
  NovelReaderSettings get _settings => widget.settings;

  void _update(void Function() change) {
    setState(change);
    widget.onChanged();
  }

  Widget _slider(
    String label,
    String keyName,
    double value,
    double min,
    double max,
    ValueChanged<double> onChanged, {
    String Function(double)? format,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          SizedBox(
              width: 118,
              child: Text(label,
                  style:
                      const TextStyle(color: XcomixTheme.text, fontSize: 14))),
          Expanded(
            child: Slider(
              key: Key(keyName),
              value: value.clamp(min, max),
              min: min,
              max: max,
              onChanged: (v) => _update(() => onChanged(v)),
            ),
          ),
          SizedBox(
            width: 44,
            child: Text(format?.call(value) ?? value.toStringAsFixed(1),
                textAlign: TextAlign.end,
                style:
                    const TextStyle(color: XcomixTheme.dimText, fontSize: 13)),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text('Reading settings',
                        style: TextStyle(
                            color: XcomixTheme.text,
                            fontSize: 18,
                            fontWeight: FontWeight.w800)),
                  ),
                  IconButton(
                    key: const Key('novel-reader-settings-close'),
                    tooltip: 'Close settings',
                    constraints:
                        const BoxConstraints(minWidth: 48, minHeight: 48),
                    icon: const Icon(Icons.close, color: XcomixTheme.text),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                children: [
                  for (final t in NovelReaderTheme.values)
                    ChoiceChip(
                      key: Key('novel-theme-${t.name}'),
                      label: Text(t.label),
                      selected: _settings.theme == t,
                      onSelected: (_) => _update(() => _settings.theme = t),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              _slider('Font size', 'novel-setting-font', _settings.fontSize, 14,
                  28, (v) => _settings.fontSize = v,
                  format: (v) => v.round().toString()),
              _slider(
                  'Line spacing',
                  'novel-setting-line',
                  _settings.lineHeight,
                  1.3,
                  2.4,
                  (v) => _settings.lineHeight = v),
              _slider(
                  'Paragraph gap',
                  'novel-setting-para',
                  _settings.paragraphSpacing,
                  4,
                  32,
                  (v) => _settings.paragraphSpacing = v,
                  format: (v) => v.round().toString()),
              _slider(
                  'Brightness',
                  'novel-setting-bright',
                  1 - _settings.brightness / 0.7,
                  0,
                  1,
                  (v) => _settings.brightness = (1 - v) * 0.7,
                  format: (v) => '${(v * 100).round()}%'),
              _slider(
                  'Auto-scroll',
                  'novel-setting-speed',
                  _settings.autoScrollSpeed,
                  12,
                  120,
                  (v) => _settings.autoScrollSpeed = v,
                  format: (v) => v.round().toString()),
              const SizedBox(height: 12),
              const Text('Font style',
                  style: TextStyle(
                      color: XcomixTheme.dimText,
                      fontSize: 12,
                      fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                children: [
                  for (final f in NovelFontFamily.values)
                    ChoiceChip(
                      label: Text(f.label),
                      selected: _settings.fontFamily == f,
                      onSelected: (_) =>
                          _update(() => _settings.fontFamily = f),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              const Text('Margins & alignment',
                  style: TextStyle(
                      color: XcomixTheme.dimText,
                      fontSize: 12,
                      fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final m in NovelMarginPreset.values)
                    ChoiceChip(
                      label: Text(m.label),
                      selected: _settings.margin == m,
                      onSelected: (_) => _update(() => _settings.margin = m),
                    ),
                  ChoiceChip(
                    label: const Text('Left'),
                    selected: !_settings.justify,
                    onSelected: (_) => _update(() => _settings.justify = false),
                  ),
                  ChoiceChip(
                    label: const Text('Justify'),
                    selected: _settings.justify,
                    onSelected: (_) => _update(() => _settings.justify = true),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              const Text('Eye comfort warmth',
                  style: TextStyle(
                      color: XcomixTheme.dimText,
                      fontSize: 12,
                      fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                children: [
                  for (final entry in const [
                    (0, 'Off'),
                    (1, 'Soft'),
                    (2, 'Warm'),
                    (3, 'Amber'),
                  ])
                    ChoiceChip(
                      label: Text(entry.$2),
                      selected: _settings.warmth == entry.$1,
                      onSelected: (_) =>
                          _update(() => _settings.warmth = entry.$1),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
