// Webnovel sources (v1.9.0). Five user-named sites, probed live
// 2026-12-14 from the VM:
//   1. freewebnovel.net  — 200 on everything, full catalog + chapter
//      text + one-call AJAX chapter list. PRIMARY.
//   2. freewebnovel.org  — 200 lists/detail, chapter URLs redirect to
//      the challenged .com; same slugs as .net, so chapter text and
//      the full chapter list are served via the .net mirror.
//   3. freewebnovel.com  — Cloudflare challenge from the VM (403).
//      Parser implemented on the same template family; it fails
//      silently into fallback wherever the challenge applies.
//   4. novelfull.net     — same template family, also Cloudflare
//      challenged from the VM; parser implemented, silent fallback.
//   5. novelweb.in       — open JSON API, small catalog; English,
//      non-18+ entries only (novels have NO 18+ mode, user order).
//
// Source names/keys are internal only — never user-facing.
import 'dart:convert';
import 'package:flutter/foundation.dart';

import '../html.dart';
import '../models.dart';
import '../sources/common.dart';
import '../sources/manga_source.dart';

/// Chapter-text capability, kept OFF SourceClient so the 60+ test
/// fakes implementing SourceClient do not break (same reason
/// chapterPagesStreaming lives on HttpMangaSource).
abstract interface class NovelTextSource {
  /// Clean paragraphs for one chapter.
  Future<List<String>> chapterParagraphs(String chapterUrl, String mangaUrl);

  /// Detail URL for [slug] on this source (cross-source fallback).
  String detailUrlForSlug(String slug);
}

/// Explicit-adult genre labels excluded from every novel surface:
/// novels are Safe-only (no 18+ mode), so adult-genre titles never
/// enter lists/search/genre index.
const kNovelAdultGenres = {
  'adult',
  'smut',
  'ecchi',
  'incest',
  'hentai',
  'erotic',
  'erotica',
};

bool novelGenresAreAdult(Iterable<String> genres) =>
    genres.any((g) => kNovelAdultGenres.contains(g.trim().toLowerCase()));

/// Clean novel genre taxonomy (junk dupes from the sites' navs —
/// Supernatur/Traged/Magical/Martial/School/General — dropped, and
/// adult genres excluded by design).
const kNovelGenres = [
  'Action',
  'Adventure',
  'Comedy',
  'Drama',
  'Eastern',
  'Fan-fiction',
  'Fantasy',
  'Game',
  'Gender Bender',
  'Harem',
  'Historical',
  'Horror',
  'Isekai',
  'Josei',
  'LGBT+',
  'Magic',
  'Martial Arts',
  'Mature',
  'Mecha',
  'Military',
  'Mystery',
  'Other',
  'Psychological',
  'Reincarnation',
  'Romance',
  'School Life',
  'Sci-fi',
  'Seinen',
  'Shoujo',
  'Shounen',
  'Slice of Life',
  'Sports',
  'Supernatural',
  'System',
  'Tragedy',
  'Urban',
  'Wuxia',
  'Xianxia',
  'Xuanhuan',
  'Yaoi',
  'Yuri',
];

List<Genre> novelGenreList(String sourceKey) => [
      for (final name in kNovelGenres)
        Genre(
          id: '$sourceKey--$name',
          name: name,
          slug: name,
          partition: 'safe',
          isAdult: false,
        ),
    ];

/// Chapter number from a novel chapter URL/title:
/// `/slug/chapter-12-title.html`, `/slug/12-title.html`,
/// `Chapter 12: Title`, `Chapter 12.5`.
String novelChapterNumber(String raw) {
  final m = RegExp(r'chapter[- ](\d+(?:\.\d+)?)', caseSensitive: false)
          .firstMatch(raw) ??
      RegExp(r'/(\d+(?:\.\d+)?)[-.]').firstMatch(raw);
  return m?.group(1) ?? '';
}

String _normText(String p) => p.trim().replaceAll(RegExp(r'\s+'), ' ');

/// Exact boilerplate lines (headings, buttons, nav) that are never
/// story/synopsis text.
const _exactJunkLines = {
  'see all',
  'hide',
  'show more',
  'show less',
  'read more',
  'summary',
  'description',
  'synopsis',
  'add to library',
  'add to bookmark',
  'bookmark',
  'bookmark this novel',
  'chapter list',
  'latest chapters',
  'latest chapter',
  'related novels',
  'related novel',
  'novel comments',
  'comments',
  'comment',
  'you may also like',
  'recommended novels',
  'recommendations',
  'recommended',
  'share',
  'share this',
  'rate this novel',
  'rate',
  'advertisement',
  'advertisements',
  'ads',
  'ad',
  'sponsored',
  'sponsored content',
  'prev chapter',
  'previous chapter',
  'next chapter',
  'table of contents',
  'report chapter',
  'report this chapter',
  'first chapter',
  'last chapter',
  'home',
  'latest',
  'popular',
  'completed',
  'genres',
  'genre',
  'search',
  'login',
  'register',
  'sign in',
  'sign up',
  'read now',
  'continue reading',
  'start reading',
  'author note',
  "author's note",
  'announcement',
  'notice',
  'update',
  'important notice',
  'translator note',
  'editor note',
  'copyright',
  'all rights reserved',
  'dmca',
  'join our discord',
  'support us',
  'please support us',
  'thanks for reading',
  'thank you for reading',
  'end of chapter',
};

/// Headings after which everything is trailing page furniture
/// (related/comments/recommendations), never story.
const _trailingHeadings = {
  'related novels',
  'related novel',
  'you may also like',
  'novel comments',
  'comments',
  'recommended novels',
  'recommendations',
  'recommended',
  'latest chapters',
  'chapter list',
};

String _bareLine(String p) => _normText(p)
    .toLowerCase()
    .replaceAll(RegExp(r'[\s\.\:\!\|\-–—]+$'), '')
    .trim();

bool _isTrailingHeading(String p) {
  final bare = _bareLine(p);
  return _trailingHeadings.contains(bare) ||
      bare.startsWith('related novels') ||
      bare.startsWith('you may also like') ||
      bare.startsWith('novel comments');
}

/// Strip in-text junk lines some catalogs embed in chapter bodies
/// and synopses: ads, site boilerplate, update/announcement
/// notices, translator credits, rating/share/library furniture.
/// Conservative by design: patterns are anchored, exact, or carry
/// meta words, so narrative paragraphs that merely mention e.g.
/// an announcement are kept.
bool _isJunkParagraph(String p) {
  final text = _normText(p);
  if (text.isEmpty) return true;
  final s = text.toLowerCase();
  if (_exactJunkLines.contains(_bareLine(text))) return true;
  // Rating / votes furniture.
  if (RegExp(r'^\d+(?:\.\d+)?\s*/\s*(?:5|10)\b').hasMatch(s)) return true;
  if (s.contains('votes') && text.length < 90 && RegExp(r'\d').hasMatch(s)) {
    return true;
  }
  if (RegExp(r'^(rate this|your rating|rating\s*[:\-])').hasMatch(s) &&
      text.length < 160) {
    return true;
  }
  // Translator / editor credits and notes.
  if (RegExp(
          r"^(translator|editor|proofreader|translated by|edited by|proofread by|tl|pr|ed)\s*[:\-]")
      .hasMatch(s)) {
    if (text.length < 220) return true;
  }
  if (RegExp(r"^(author'?s note|author note|translator'?s note|"
          r"editor'?s note)\b")
      .hasMatch(s)) {
    return true;
  }
  // Announcement / notice / update headers: anchored header plus
  // meta words (or a short line), so narrative mentions survive.
  if (RegExp(r'^(announcement|important notice|notice|update|'
          r'hiatus|schedule update|release update|delay notice)\b'
          r'\s*[:\-–—]?\s*')
      .hasMatch(s)) {
    if (text.length < 160 ||
        RegExp(r'\b(chapter|update|release|schedule|patreon|hiatus|'
                r'delay|readers|everyone|sorry|tomorrow|next week)\b')
            .hasMatch(s)) {
      return true;
    }
  }
  if (RegExp(r'^(new chapter|chapter \d+ (?:is )?(?:out|updated|'
              r'released|available))\b')
          .hasMatch(s) &&
      text.length < 220) {
    return true;
  }
  // Site / source boilerplate. Source names are internal only and
  // must never reach the reader.
  if (s.contains('freewebnovel') ||
      s.contains('novelfull') ||
      s.contains('novelweb.in')) {
    return true;
  }
  if (RegExp(r'\bwww\.[a-z0-9\-]+\.(?:com|net|org|in)\b').hasMatch(s) &&
      RegExp(r'\b(read|visit|support|chapter|novel|update)\b').hasMatch(s)) {
    return true;
  }
  const boilerplate = [
    'will be updated first on this website',
    'come back and continue reading tomorrow',
    'read the latest chapter at',
    'read latest chapters at',
    'read this novel at',
    'read this chapter at',
    'read online at',
    'visit our website',
    'visit us at',
    'this novel is updated',
    'novel is updated',
    'chapters are updated',
    'new chapter is updated',
    'updated first on',
    'fastest update',
    'latest update at',
    'more chapters at',
    'read more chapters',
    'bookmark this',
    'add to library',
    'rate this novel',
    'share this novel',
    'share on facebook',
    'share on twitter',
    'ads by google',
    'if you find any errors',
    'broken chapter',
    'chapter is broken',
    'report chapter',
    'report this chapter',
  ];
  for (final phrase in boilerplate) {
    if (s.contains(phrase)) return true;
  }
  if ((s.contains('read online free') || s.contains('read free online')) &&
      text.length < 280) {
    return true;
  }
  if (RegExp(r"^you(?:'re| are) reading\b").hasMatch(s) &&
      RegExp(r'\b(chapter|novel|online|at)\b').hasMatch(s) &&
      text.length < 220) {
    return true;
  }
  // Support / community plugs.
  if ((s.contains('patreon') ||
          s.contains('ko-fi') ||
          s.contains('kofi') ||
          s.contains('discord')) &&
      text.length < 320 &&
      RegExp(r'\b(support|join|chapter|advance|early|donat|please|'
              r'http|www|gg|com)\b')
          .hasMatch(s)) {
    return true;
  }
  if (RegExp(r'^please (support|rate|share|bookmark|vote|comment|'
              r'like|subscribe|donate)\b')
          .hasMatch(s) &&
      text.length < 260) {
    return true;
  }
  if (RegExp(r'^(thanks|thank you) for (reading|supporting)\b').hasMatch(s) &&
      text.length < 200) {
    return true;
  }
  // Ads (anchored/short only: a story may mention an advertisement).
  if (RegExp(r'^\[?ad(?:vertisement)?\]?\b\s*[:\-]?\s*').hasMatch(s) &&
      (text.length < 90 || s.startsWith('advertisement'))) {
    return true;
  }
  if (RegExp(r'^sponsored\b').hasMatch(s) && text.length < 220) {
    return true;
  }
  if (s.contains('click here') &&
      text.length < 200 &&
      RegExp(r'\b(read|chapter|support|next)\b').hasMatch(s)) {
    return true;
  }
  // Chapter navigation / library / share furniture.
  if (RegExp(r'^(prev|previous|next|first|last)\s+chapter\b').hasMatch(s) &&
      text.length < 140) {
    return true;
  }
  if (RegExp(r'^(chapter list|back to (chapter list|novel|home|'
          r'table of contents))\b')
      .hasMatch(s)) {
    return true;
  }
  if (RegExp(r'^share\b').hasMatch(s) && text.length < 140) return true;
  // Copyright notices.
  if ((s.contains('copyright') &&
          (s.contains('rights reserved') || s.contains('©'))) ||
      s.startsWith('©')) {
    return true;
  }
  return false;
}

/// Remove script/style/ad-frame/form/button/nav furniture blocks.
String _stripNonContent(String html) => html.replaceAll(
      RegExp(
          r'<(script|style|noscript|iframe|ins|form|select|button|nav|'
          r'footer|header|aside)\b[^>]*>[\s\S]*?</\1>',
          caseSensitive: false),
      ' ',
    );

/// Inner HTML of the element whose opening tag contains [marker],
/// via balanced same-tag scanning, so trailing page sections
/// outside the container never leak in. Null when [marker] is not
/// inside an opening tag (e.g. a CSS rule) or no close exists.
String? _balancedContainer(String html, int markerIndex) {
  final tagStart = html.lastIndexOf('<', markerIndex);
  if (tagStart < 0) return null;
  if (html.substring(tagStart, markerIndex).contains('>')) return null;
  final tagEnd = html.indexOf('>', markerIndex);
  if (tagEnd < 0) return null;
  final tagMatch = RegExp(r'<\s*([a-zA-Z][a-zA-Z0-9]*)')
      .firstMatch(html.substring(tagStart, tagEnd + 1));
  if (tagMatch == null) return null;
  final tag = tagMatch.group(1)!.toLowerCase();
  if (tag == 'br' || tag == 'img' || tag == 'hr' || tag == 'meta') {
    return null;
  }
  var depth = 1;
  for (final m
      in RegExp('<\\s*(/?)\\s*$tag\\b[^>]*?(/?)>', caseSensitive: false)
          .allMatches(html, tagEnd + 1)) {
    if (m.group(1) == '/') {
      depth--;
      if (depth == 0) return html.substring(tagEnd + 1, m.start);
    } else if (m.group(2) != '/') {
      depth++;
    }
  }
  return null;
}

/// Container HTML for the first element carrying [marker].
String? _containerForMarker(String html, String marker) {
  var from = 0;
  while (true) {
    final i = html.indexOf(marker, from);
    if (i < 0) return null;
    final container = _balancedContainer(html, i);
    if (container != null) return container;
    from = i + marker.length;
  }
}

/// Cut trailing related/comments/recommendation/nav sections.
/// Strong markers (related/comments/…) cut wherever they appear
/// after some content; weak markers (share/rating/see-all/prev-
/// next) only cut once a real paragraph precedes them, so share
/// buttons above the story do not truncate it. In-body ads are
/// NOT cut here (story continues after them); the junk filter
/// drops their paragraphs.
String _cutAtTrailingSections(String body) {
  final candidates = <({int start, bool strong})>[];
  void collect(RegExp re, bool strong) {
    for (final m in re.allMatches(body)) {
      candidates.add((start: m.start, strong: strong));
    }
  }

  collect(
      RegExp(
          "<[^>]+(?:class|id)\\s*=\\s*[\"'][^\"']*(related|recommend|comment|disqus|chapter-list|latest-chapter)[^\"']*[\"']",
          caseSensitive: false),
      true);
  collect(
      RegExp(
          "<[^>]+(?:class|id)\\s*=\\s*[\"'][^\"']*(share|rating|see-all|show-more|chapter-nav|nav-chapter|prev-next|pagination|add-to-library)[^\"']*[\"']",
          caseSensitive: false),
      false);
  collect(
      RegExp(
          r'>\s*(related novels?|you may also like|novel comments?|comments?|recommended(?: novels?)?|recommendations?|latest chapters?|chapter list)\s*<',
          caseSensitive: false),
      true);
  collect(
      RegExp(
          r'>\s*(see all|hide|show more|add to library|rate this novel|prev(?:ious)? chapter|next chapter|share(?: this)?)\s*<',
          caseSensitive: false),
      false);
  collect(RegExp(r'<footer\b', caseSensitive: false), true);
  candidates.sort((a, b) => a.start.compareTo(b.start));
  String truncate(int start) {
    var cut = body.substring(0, start);
    // A see-all/share marker inside a paragraph must not lose the
    // paragraph text before it: close the dangling <p>.
    final opens = RegExp(r'<p\b', caseSensitive: false).allMatches(cut).length;
    final closes = RegExp(r'</p>', caseSensitive: false).allMatches(cut).length;
    if (opens > closes) cut = '$cut</p>';
    return cut;
  }

  for (final c in candidates) {
    if (c.strong) {
      if (c.start > 40) return truncate(c.start);
    } else if (body.substring(0, c.start).toLowerCase().contains('</p>')) {
      return truncate(c.start);
    }
  }
  return body;
}

String _cleanSynopsisParagraph(String p) {
  var t = _normText(p);
  t = t.replaceAll(
      RegExp(r'^(SUMMARY|DESCRIPTION|SYNOPSIS)\s*[:\-–—]?\s+'), '');
  t = t.replaceAll(
      RegExp(r'^(summary|description|synopsis)\s*[:\-–—]\s*',
          caseSensitive: false),
      '');
  t = t.replaceAll(
      RegExp(r'\s*\b(see all|show more|read more|hide)\.?$',
          caseSensitive: false),
      '');
  // Drop boilerplate sentences naming a source / "read online free".
  t = t.replaceAll(
      RegExp(
          r'[^.!?]*\b(?:freewebnovel|novelfull|novelweb)(?:\.[a-z]{2,})?\b[^.!?]*[.!?]?',
          caseSensitive: false),
      ' ');
  t = t.replaceAll(
      RegExp(r'[^.!?]*\bread\b[^.!?]*\bonline free\b[^.!?]*[.!?]?',
          caseSensitive: false),
      ' ');
  return _normText(t);
}

bool _isSynopsisJunk(String p) {
  if (_isJunkParagraph(p)) return true;
  final s = _normText(p).toLowerCase();
  // Metadata lines that ride along in description containers.
  if (RegExp(r'^(author|status|genres?|rating|views?|chapters?|'
          r'updated|publisher|translator|artist|type|source|tags?|'
          r'language)\s*[:\-]')
      .hasMatch(s)) {
    if (p.length < 180) return true;
  }
  if (RegExp(r'^\d[\d,]*\s+(chapters?|views?|votes?)$').hasMatch(s)) {
    return true;
  }
  return _cleanSynopsisParagraph(p).isEmpty;
}

/// Clean paragraphs from an HTML chunk. Junk <br>-segments inside
/// an otherwise real paragraph (a trailing "See all", an ad line)
/// are dropped without losing the paragraph; a trailing-section
/// heading stops extraction entirely.
List<String> _extractParagraphs(String chunk, {bool synopsis = false}) {
  bool junk(String t) => synopsis ? _isSynopsisJunk(t) : _isJunkParagraph(t);
  final out = <String>[];
  void addText(String text) {
    var t = _normText(text);
    if (synopsis) t = _cleanSynopsisParagraph(t);
    if (t.isEmpty || junk(t)) return;
    if (out.isNotEmpty && out.last == t) return;
    out.add(t);
  }

  for (final m in RegExp(r'<p[^>]*>([\s\S]*?)</p>', caseSensitive: false)
      .allMatches(chunk)) {
    final inner = m.group(1)!;
    final whole = stripTags(
        inner.replaceAll(RegExp(r'<br[^>]*>', caseSensitive: false), ' '));
    if (whole.isEmpty) continue;
    if (_isTrailingHeading(whole)) {
      if (out.isNotEmpty) break;
      continue;
    }
    if (junk(whole)) continue;
    final kept = inner
        .split(RegExp(r'<br[^>]*>', caseSensitive: false))
        .map(stripTags)
        .where(
            (seg) => seg.isNotEmpty && !junk(seg) && !_isTrailingHeading(seg))
        .toList();
    addText(kept.join(' '));
  }
  if (out.isNotEmpty) return out;
  // No <p> structure: fall back to block/line text.
  final text = chunk
      .replaceAll(
          RegExp(r'</(?:div|li|h[1-6])\s*>', caseSensitive: false), '\n')
      .replaceAll(RegExp(r'<br[^>]*>', caseSensitive: false), '\n');
  for (final line in text.split('\n')) {
    final t = stripTags(line);
    if (t.isEmpty) continue;
    if (_isTrailingHeading(t)) {
      if (out.isNotEmpty) break;
      continue;
    }
    addText(t);
  }
  return out;
}

/// Synopsis from a detail page: bounded to the description
/// container (never a fixed-size window past it), cut at
/// see-all/chapter-list/comments/related furniture, junk lines
/// stripped. Exported for tests.
String parseNovelSynopsis(String html) {
  for (final marker in [
    'm-desc',
    'id="description"',
    "id='description'",
    'class="description"',
    'class="synopsis"',
    'm-summary',
    'class="desc"',
  ]) {
    final container = _containerForMarker(html, marker);
    if (container == null) continue;
    final paras = _extractParagraphs(
        _cutAtTrailingSections(_stripNonContent(container)),
        synopsis: true);
    if (paras.isNotEmpty) return paras.join('\n\n');
  }
  final meta = metaContent(html, 'og:description');
  return cleanNovelSynopsisText(
      meta.isNotEmpty ? meta : metaContent(html, 'description'));
}

/// Clean a raw description string (novelweb JSON): HTML or plain
/// text, junk/metadata/boilerplate lines stripped.
String cleanNovelSynopsisText(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return '';
  if (RegExp(r'<(p|div|br|span|li)\b', caseSensitive: false).hasMatch(text)) {
    return _extractParagraphs(_cutAtTrailingSections(_stripNonContent(text)),
            synopsis: true)
        .join('\n\n');
  }
  var chunks = text
      .split(RegExp(r'\r?\n\s*\r?\n'))
      .map((c) => decodeEntities(c).trim())
      .where((c) => c.isNotEmpty)
      .toList();
  if (chunks.length == 1 && chunks.first.contains('\n')) {
    chunks = chunks.first
        .split(RegExp(r'\r?\n'))
        .map((c) => c.trim())
        .where((c) => c.isNotEmpty)
        .toList();
  }
  final out = <String>[];
  for (final chunk in chunks) {
    if (_isTrailingHeading(chunk)) {
      if (out.isNotEmpty) break;
      continue;
    }
    // Short lines are judged as-is; a long paragraph is cleaned
    // sentence-wise below instead of dropped for one boilerplate
    // sentence riding at its end.
    if (chunk.length < 300 && _isSynopsisJunk(chunk)) continue;
    final t = _cleanSynopsisParagraph(chunk.replaceAll(RegExp(r'\s+'), ' '));
    if (t.isEmpty || _isSynopsisJunk(t)) continue;
    if (out.isNotEmpty && out.last == t) continue;
    out.add(t);
  }
  return out.join('\n\n');
}

/// Paragraphs from a chapter page body container. Exported for tests.
List<String> parseNovelParagraphs(String html) {
  String? body;
  for (final marker in [
    'id="chapter-content"',
    "id='chapter-content'",
    'class="chapter-c"',
    'm-read',
    'id="chapter-body"',
    'class="chapter-content"',
  ]) {
    body = _containerForMarker(html, marker);
    if (body != null) break;
  }
  final chunk = _cutAtTrailingSections(_stripNonContent(body ?? html));
  final out = _extractParagraphs(chunk);
  // Drop a leading paragraph that merely repeats the chapter title.
  if (out.length > 1 &&
      RegExp(r'^chapter\s+\d+', caseSensitive: false).hasMatch(out.first) &&
      out.first.length < 120) {
    out.removeAt(0);
  }
  return out;
}

/// Plain-text / HTML chapter content normaliser (novelweb JSON).
List<String> normalizeNovelContent(String content) {
  if (RegExp(r'<(p|div|br|span|li)\b', caseSensitive: false)
      .hasMatch(content)) {
    return parseNovelParagraphs(content);
  }
  var chunks = content
      .split(RegExp(r'\r?\n\s*\r?\n'))
      .map((p) => decodeEntities(p).replaceAll(RegExp(r'\s+'), ' ').trim())
      .where((p) => p.isNotEmpty)
      .toList();
  if (chunks.length == 1 && content.contains('\n')) {
    chunks = content
        .split(RegExp(r'\r?\n'))
        .map((p) => decodeEntities(p).replaceAll(RegExp(r'\s+'), ' ').trim())
        .where((p) => p.isNotEmpty)
        .toList();
  }
  final out = <String>[];
  for (final chunk in chunks) {
    if (_isTrailingHeading(chunk)) {
      if (out.isNotEmpty) break;
      continue;
    }
    if (_isJunkParagraph(chunk)) continue;
    if (out.isNotEmpty && out.last == chunk) continue;
    out.add(chunk);
  }
  if (out.length > 1 &&
      RegExp(r'^chapter\s+\d+', caseSensitive: false).hasMatch(out.first) &&
      out.first.length < 120) {
    out.removeAt(0);
  }
  return out;
}

/// List cards from the shared fwn template family. Exported for tests.
/// [origin] resolves relative hrefs/covers.
List<ListItem> parseFwnCards(String html, String origin) {
  final out = <ListItem>[];
  final seen = <String>{};
  final chunks = html.split('class="li-row"');
  for (final chunk in chunks.skip(1)) {
    final card = chunk.length > 4000 ? chunk.substring(0, 4000) : chunk;
    final tit = RegExp(
      r'''<h3[^>]*class="tit"[^>]*>\s*<a[^>]+href=["']([^"']+)["'][^>]*>([\s\S]*?)</a>''',
      caseSensitive: false,
    ).firstMatch(card);
    if (tit == null) continue;
    final url = resolveUrl(origin, tit.group(1)!);
    final title = cleanTitle(stripTags(tit.group(2)!));
    if (title.isEmpty || url.isEmpty || !seen.add(url)) continue;
    var cover = '';
    final img = RegExp(r'<img[^>]*>', caseSensitive: false).firstMatch(card);
    if (img != null) {
      cover = resolveUrl(origin, imgUrlFromTag(img.group(0)!) ?? '');
    }
    final genres = <String>[];
    for (final g in RegExp(
      r'''<a[^>]+href=["'][^"']*/(?:genre|genres-novel)/([^"']+)["'][^>]*>([\s\S]*?)</a>''',
      caseSensitive: false,
    ).allMatches(card)) {
      final name = normalizeGenreName(stripTags(g.group(2)!));
      if (name.isNotEmpty && !genres.contains(name)) genres.add(name);
    }
    if (novelGenresAreAdult(genres)) continue;
    final full =
        RegExp(r'class="s2"[^>]*>\s*Full', caseSensitive: false).hasMatch(card);
    final chap =
        RegExp(r'(\d[\d,]*)\s+Chapters', caseSensitive: false).firstMatch(card);
    out.add(ListItem(
      url: url,
      title: title,
      coverUrl: cover,
      status: full ? 'Completed' : 'Ongoing',
      genres: genres,
      latestChapter: chap?.group(1)?.replaceAll(',', ''),
    ));
  }
  return out;
}

/// True when a chapter-list title is page furniture or a
/// non-chapter announcement/notice/author-note item. A real
/// chapter whose title merely contains such a word
/// ("Chapter 12: Announcement") is kept.
bool _isJunkChapterTitle(String title) {
  final t = _normText(title);
  if (t.isEmpty) return true;
  final s = t.toLowerCase();
  if (_exactJunkLines.contains(_bareLine(t))) return true;
  if (RegExp(r"^(announcement|important notice|notice|update|"
          r"author'?s note|author note|translator'?s note|hiatus|"
          r"schedule|delay|release schedule|chapter update|"
          r"new chapter announcement|related novels?|"
          r"you may also like|novel comments?|comments?|"
          r"add to library|chapter list|table of contents|"
          r"read now|read online|share|rate this)\b")
      .hasMatch(s)) {
    return true;
  }
  if (RegExp(r'^(prev|previous|next|first|last)\s+chapter\s*$').hasMatch(s)) {
    return true;
  }
  return false;
}

bool _titleLooksLikeChapter(String title) {
  final s = _normText(title).toLowerCase();
  return RegExp(r'^(chapter|chap|ch\.?|episode|ep\.?)\s*\d+').hasMatch(s) ||
      RegExp(r'^volume\s*\d+\s*(chapter|ch\.?)\s*\d+').hasMatch(s) ||
      RegExp(r'^v\d+\s*c\d+\b').hasMatch(s) ||
      RegExp(r'^\d+(?:\.\d+)?\s*[:.\-–—]').hasMatch(s) ||
      RegExp(r'^(prologue|epilogue|extra|side story|interlude|'
              r'afterword|preface|introduction|finale|ending)\b')
          .hasMatch(s);
}

bool _urlRestLooksLikeChapter(String rest) {
  final r = rest.toLowerCase();
  if (r.isEmpty) return false;
  return RegExp(r'(^|[-_/])(chapter|chap|ch|episode|ep)[-_]?\d').hasMatch(r) ||
      RegExp(r'^\d+(?:\.\d+)?(?:[-_./]|$)').hasMatch(r) ||
      RegExp(r'(^|[-_/])(prologue|epilogue|extra|side[-_]story|'
              r'interlude|afterword|preface|introduction|finale|'
              r'ending)(?:[-_/.]|$)')
          .hasMatch(r);
}

/// (novel slug, chapter-path remainder) for a chapter URL path.
/// Handles `/slug/chapter-1.html`, `/novel/slug/chapter-1`,
/// `/free-novel/slug/chapter-1`.
({String slug, String rest}) _slugAndRest(String url) {
  final path = Uri.tryParse(url)?.path ?? url.split('?').first;
  final segments = path
      .split('/')
      .where((seg) => seg.isNotEmpty)
      .map((seg) => Uri.decodeComponent(seg))
      .toList();
  String stripHtml(String seg) =>
      seg.replaceAll(RegExp(r'\.html?$', caseSensitive: false), '');
  if (segments.isEmpty) return (slug: '', rest: '');
  const prefixes = {'novel', 'free-novel', 'book', 'read', 'series'};
  if (prefixes.contains(segments.first.toLowerCase()) && segments.length >= 3) {
    return (
      slug: stripHtml(segments[1]),
      rest: segments.sublist(2).map(stripHtml).join('/'),
    );
  }
  if (segments.length == 1) {
    return (slug: stripHtml(segments.first), rest: '');
  }
  return (
    slug: stripHtml(segments.first),
    rest: segments.sublist(1).map(stripHtml).join('/'),
  );
}

const _navPathSegments = {
  'genre',
  'genres-novel',
  'author',
  'search',
  'latest-release-novel',
  'most-popular',
  'completed-novel',
  'login',
  'register',
  'tag',
  'category',
  'sort',
  'home',
  'latest',
  'popular',
  'completed',
};

bool _isRealChapterRow(String url, String title, String? expectedSlug) {
  if (_isJunkChapterTitle(title)) return false;
  final path = Uri.tryParse(url)?.path ?? '';
  final firstSegment = path.split('/').where((seg) => seg.isNotEmpty);
  if (firstSegment.isNotEmpty &&
      _navPathSegments.contains(firstSegment.first.toLowerCase())) {
    return false;
  }
  final (:slug, :rest) = _slugAndRest(url);
  if (slug.isEmpty || rest.isEmpty) return false; // detail/nav link
  if (expectedSlug != null &&
      expectedSlug.isNotEmpty &&
      slug.toLowerCase() != expectedSlug.toLowerCase()) {
    return false; // related novel / other series
  }
  final restLower = rest.toLowerCase();
  if (RegExp(r'(announcement|notice|hiatus|author[-_]note)')
          .hasMatch(restLower) &&
      !_urlRestLooksLikeChapter(rest)) {
    return false;
  }
  return _urlRestLooksLikeChapter(rest) || _titleLooksLikeChapter(title);
}

/// Chapter rows (`<option>` AJAX list or detail `<li>` list).
/// Only real chapters survive: nav options, related-novel links
/// and announcement/notice/author-note items are dropped.
/// [novelSlug], when known, pins rows to this novel; otherwise
/// the dominant slug among chapter-looking rows is inferred.
List<({String url, String title})> parseFwnChapterRows(
    String html, String origin,
    {String? novelSlug}) {
  List<({String url, String title})> filter(
      List<({String href, String title})> candidates) {
    var expected = novelSlug;
    if (expected == null || expected.isEmpty) {
      final counts = <String, int>{};
      for (final c in candidates) {
        final url = resolveUrl(origin, c.href);
        final title = stripTags(c.title).trim();
        if (_isJunkChapterTitle(title)) continue;
        final (:slug, :rest) = _slugAndRest(url);
        if (slug.isEmpty || rest.isEmpty) continue;
        if (!_urlRestLooksLikeChapter(rest) && !_titleLooksLikeChapter(title)) {
          continue;
        }
        counts[slug] = (counts[slug] ?? 0) + 1;
      }
      if (counts.isNotEmpty) {
        final sorted = counts.entries.toList()
          ..sort((a, b) => b.value.compareTo(a.value));
        if (sorted.first.value >= 2 &&
            (sorted.length == 1 || sorted.first.value > sorted[1].value)) {
          expected = sorted.first.key;
        }
      }
    }
    final out = <({String url, String title})>[];
    final seen = <String>{};
    for (final c in candidates) {
      final url = resolveUrl(origin, c.href).split('#').first;
      final title = _normText(stripTags(c.title));
      if (url.isEmpty || title.isEmpty) continue;
      if (!_isRealChapterRow(url, title, expected)) continue;
      if (!seen.add(url)) continue;
      out.add((url: url, title: title));
    }
    return out;
  }

  final options = <({String href, String title})>[
    for (final m in RegExp(
            "<option[^>]+value=[\"']([^\"']+)[\"'][^>]*>([\\s\\S]*?)</option>",
            caseSensitive: false)
        .allMatches(html))
      if (m.group(1)!.contains('/')) (href: m.group(1)!, title: m.group(2)!),
  ];
  final fromOptions = filter(options);
  if (fromOptions.isNotEmpty) return fromOptions;
  return filter([
    for (final m in RegExp(
      "<a[^>]+class=\"con\"[^>]+href=[\"']([^\"']+)[\"'][^>]*>([\\s\\S]*?)</a>|<a[^>]+href=[\"']([^\"']+)[\"'][^>]+class=\"con\"[^>]*>([\\s\\S]*?)</a>",
      caseSensitive: false,
    ).allMatches(html))
      (
        href: m.group(1) ?? m.group(3) ?? '',
        title: m.group(2) ?? m.group(4) ?? '',
      ),
  ]);
}

abstract class _NovelSourceBase extends HttpMangaSource
    implements NovelTextSource {
  @override
  bool get isAdult => false;
  @override
  String get defaultType => 'Novel';
  @override
  int get id => mangaSourceId(name, lang, versionId);
  @override
  String get lang => 'en';
  @override
  int get versionId => 1;

  /// Novels have no page images; the text reader uses
  /// [chapterParagraphs]. Returning [] keeps any accidental manga
  /// reader path from crashing.
  @override
  Future<List<String>> chapterPages(String chapterUrl, String mangaUrl) async =>
      const [];

  @override
  Future<List<Genre>> genreList() async => novelGenreList(key);
}

/// Shared template family: freewebnovel .net/.org/.com + novelfull.
class FwnNovelSource extends _NovelSourceBase {
  FwnNovelSource({
    required this.key,
    required this.origin,
    required this.name,
    required this.style,
  });

  @override
  final String key;
  @override
  final String origin;
  @override
  final String name;

  /// 'net' (modern, self-hosted chapters), 'org' (legacy mirror,
  /// chapters via .net), 'com'/'full' (same family, CF-challenged).
  final String style;

  bool get _legacy => style == 'org';

  @override
  String detailUrlForSlug(String slug) => switch (style) {
        'org' => '$origin/free-novel/$slug',
        'com' => '$origin/novel/$slug',
        _ => '$origin/$slug.html',
      };

  String _slugOf(String detailUrl) {
    final parts = Uri.parse(detailUrl)
        .path
        .split('/')
        .where((p) => p.isNotEmpty)
        .toList();
    if (parts.isEmpty) return '';
    return parts.last.replaceAll(RegExp(r'\.html$'), '');
  }

  String _listUrl(String kind, int page, {String? genre, String? query}) {
    if (_legacy) {
      return switch (kind) {
        'latest' => '$origin/sort/latest-release-novel/$page',
        'popular' => '$origin/sort/popular',
        'completed' => '$origin/sort/completed-novel/$page',
        'genre' =>
          '$origin/genres-novel/${Uri.encodeComponent(genre!).replaceAll('%20', '+')}/$page',
        'search' =>
          '$origin/search?searchkey=${Uri.encodeQueryComponent(query ?? '')}',
        _ => origin,
      };
    }
    final p = page > 1 ? '?page=$page' : '';
    return switch (kind) {
      'latest' => '$origin/latest-release-novel$p',
      'popular' => '$origin/most-popular$p',
      'completed' => '$origin/completed-novel$p',
      'genre' =>
        '$origin/genre/${Uri.encodeComponent(genre!).replaceAll('%20', '+')}$p',
      'search' =>
        '$origin/search?keyword=${Uri.encodeQueryComponent(query ?? '')}${page > 1 ? '&page=$page' : ''}',
      _ => origin,
    };
  }

  Future<List<ListItem>> _list(String kind, int page,
      {String? genre, String? query}) async {
    if (_legacy && kind == 'popular' && page > 1) return const [];
    if (_legacy && kind == 'search' && page > 1) return const [];
    final html = await fetchText(
        _listUrl(kind, page, genre: genre, query: query),
        referer: '$origin/');
    return parseFwnCards(html, origin);
  }

  @override
  Future<List<ListItem>> latest({int page = 1}) => _list('latest', page);
  @override
  Future<List<ListItem>> popular() => _list('popular', 1);

  /// Popular with paging for the catalog fill-up: page 1 is the
  /// site popular list; deeper pages continue it where the site
  /// paginates (.net/.full), else empty.
  Future<List<ListItem>> popularPage(int page) => _list('popular', page);

  @override
  Future<List<ListItem>> completed({int page = 1}) => _list('completed', page);
  @override
  Future<List<ListItem>> search(String q, {int page = 1}) =>
      _list('search', page, query: q);
  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) =>
      _list('genre', page, genre: genre);

  @override
  Future<MangaDetail> detail(String detailUrl) async {
    final html = await fetchText(detailUrl, referer: '$origin/');
    final slug = _slugOf(detailUrl);
    final title = cleanTitle(stripTags(RegExp(
                r'<h1[^>]*class="tit"[^>]*>([\s\S]*?)</h1>',
                caseSensitive: false)
            .firstMatch(html)
            ?.group(1) ??
        metaContent(html, 'og:title')));
    var cover = metaContent(html, 'og:image');
    if (cover.isEmpty) {
      final pic =
          RegExp(r'class="pic"[\s\S]{0,400}?<img[^>]*>', caseSensitive: false)
              .firstMatch(html);
      if (pic != null) {
        cover = imgUrlFromTag(
                RegExp(r'<img[^>]*>').firstMatch(pic.group(0)!)?.group(0) ??
                    '') ??
            '';
      }
    }
    cover = resolveUrl(origin, cover);
    final author = stripTags(
        RegExp(r'''<a[^>]+href=["'][^"']*/author/[^"']*["'][^>]*>([\s\S]*?)</a>''',
                    caseSensitive: false)
                .firstMatch(html)
                ?.group(1) ??
            '');
    final genres = <String>[];
    final infoStart = html.indexOf('m-info');
    final info = infoStart >= 0
        ? html.substring(infoStart, (infoStart + 8000).clamp(0, html.length))
        : html;
    for (final g in RegExp(
      r'''<a[^>]+href=["'][^"']*/(?:genre|genres-novel)/[^"']+["'][^>]*>([\s\S]*?)</a>''',
      caseSensitive: false,
    ).allMatches(info)) {
      final name = normalizeGenreName(stripTags(g.group(1)!));
      if (name.isNotEmpty && !genres.contains(name)) genres.add(name);
    }
    final statusRaw = metaContent(html, 'og:novel:status');
    final status = statusRaw.toLowerCase().contains('complet') ||
            RegExp(r'>\s*Completed\s*<', caseSensitive: false).hasMatch(info)
        ? 'Completed'
        : 'Ongoing';
    final rating = double.tryParse(
            RegExp(r'data-avg="([\d.]+)"').firstMatch(html)?.group(1) ?? '') ??
        double.tryParse(
            RegExp(r'([\d.]+)\s*/\s*5\s*\(').firstMatch(html)?.group(1) ?? '');
    final votes = int.tryParse(RegExp(r'/\s*5\s*\(\s*([\d,]+)\s*votes')
            .firstMatch(html)
            ?.group(1)
            ?.replaceAll(',', '') ??
        '');
    final synopsis = parseNovelSynopsis(html);

    final chapters = await _chapters(html, detailUrl, slug);
    final manga = makeManga(
      source: key,
      sourceUrl: detailUrl,
      title: title,
      coverUrl: cover,
      status: status,
      type: 'Novel',
      genres: genres,
      chapterCount: chapters.length,
      latestChapter:
          chapters.isEmpty ? null : novelChapterNumber(chapters.last.title),
      avgRating: (rating != null && rating > 0) ? rating : null,
    );
    return MangaDetail(
      manga: manga,
      genres: [
        for (final g in genres)
          Genre(
              id: '$key--$g',
              name: g,
              slug: g,
              partition: 'safe',
              isAdult: false),
      ],
      chapters: chapters,
      author: author,
      synopsis: synopsis,
      ratingAvg: (rating != null && rating > 0) ? rating : null,
      ratingCount: votes ?? 0,
    );
  }

  Future<List<Chapter>> _chapters(
      String detailHtml, String detailUrl, String slug) async {
    // .net: one AJAX call returns every chapter.
    final novelId = RegExp(r'id="truyen-id"[^>]*value="(\d+)"')
            .firstMatch(detailHtml)
            ?.group(1) ??
        RegExp(r'data-novel-id="(\d+)"').firstMatch(detailHtml)?.group(1);
    List<({String url, String title})> rows = const [];
    if (style == 'net' && novelId != null) {
      try {
        final ajax = await fetchText(
            '$origin/ajax-chapter-option?novelId=$novelId&currentChapterId=0',
            referer: detailUrl);
        rows = parseFwnChapterRows(ajax, origin, novelSlug: slug);
      } catch (e) { debugPrint('ignored error: $e'); }
    }
    if (rows.isEmpty && _legacy) {
      // Same slug on the .net mirror carries the full list + text.
      try {
        final net = FwnNovelSource(
            key: 'fwn-net',
            origin: 'https://freewebnovel.net',
            name: 'FreeWebNovelNet',
            style: 'net');
        final d = await net.detail(net.detailUrlForSlug(slug));
        return [
          for (final c in d.chapters)
            Chapter(
                id: c.id,
                mangaId: '$key--$slug',
                number: c.number,
                title: c.title),
        ];
      } catch (e) { debugPrint('ignored error: $e'); }
    }
    if (rows.isEmpty) {
      rows = parseFwnChapterRows(detailHtml, origin, novelSlug: slug);
      // Paginate the detail chapter list (40/page) when the site
      // declares more pages; cap the crawl so a 3000-chapter novel
      // on a paginated template cannot stall the detail screen.
      final totalPages = int.tryParse(RegExp(r'data-total-page="(\d+)"')
                  .firstMatch(detailHtml)
                  ?.group(1) ??
              '') ??
          1;
      var page = 2;
      while (page <= totalPages && page <= 25) {
        try {
          final sep = detailUrl.contains('?') ? '&' : '?';
          final h =
              await fetchText('$detailUrl${sep}page=$page', referer: detailUrl);
          final more = parseFwnChapterRows(h, origin, novelSlug: slug);
          if (more.isEmpty) break;
          final known = rows.map((r) => r.url).toSet();
          rows = [...rows, ...more.where((r) => !known.contains(r.url))];
        } catch (_) {
          break;
        }
        page++;
      }
    }
    final chapters = [
      for (final r in rows)
        Chapter(
          id: r.url,
          mangaId: '$key--$slug',
          number: novelChapterNumber(r.title).isNotEmpty
              ? novelChapterNumber(r.title)
              : novelChapterNumber(r.url),
          title: r.title,
        ),
    ];
    // Numeric order, stable for ties; unnumbered prologue/preface
    // first, unnumbered epilogue/afterword/finale last.
    double sortKey(Chapter c) {
      final n = double.tryParse(c.number);
      if (n != null) return n;
      final t = c.title.toLowerCase();
      if (RegExp(r'^(prologue|preface|introduction)').hasMatch(t)) {
        return -1;
      }
      if (RegExp(r'^(epilogue|afterword|finale|ending)').hasMatch(t)) {
        return 1e9;
      }
      return 0;
    }

    final indexed = chapters.asMap().entries.toList()
      ..sort((a, b) {
        final byNumber = sortKey(a.value).compareTo(sortKey(b.value));
        return byNumber != 0 ? byNumber : a.key.compareTo(b.key);
      });
    return [for (final e in indexed) e.value];
  }

  @override
  Future<List<String>> chapterParagraphs(
      String chapterUrl, String mangaUrl) async {
    var url = chapterUrl;
    if (_legacy && !url.contains('freewebnovel.net')) {
      // .org chapter URLs redirect to the challenged .com; resolve
      // the same slug+number on the .net mirror instead.
      final slug = _slugOf(mangaUrl);
      final number = novelChapterNumber(chapterUrl);
      final net = FwnNovelSource(
          key: 'fwn-net',
          origin: 'https://freewebnovel.net',
          name: 'FreeWebNovelNet',
          style: 'net');
      final d = await net.detail(net.detailUrlForSlug(slug));
      for (final c in d.chapters) {
        if (c.number == number) {
          url = c.id;
          break;
        }
      }
    }
    final html = await fetchText(url, referer: mangaUrl);
    final paras = parseNovelParagraphs(html);
    if (paras.isEmpty) {
      throw StateError('Chapter text not found');
    }
    return paras;
  }
}

/// novelweb.in — JSON API source. English + non-18+ only.
class NovelWebSource extends _NovelSourceBase {
  @override
  String get key => 'novelweb';
  @override
  String get origin => 'https://novelweb.in';
  @override
  String get name => 'NovelWeb';

  List<Map<String, dynamic>>? _catalogCache;
  DateTime? _catalogAt;

  @override
  String detailUrlForSlug(String slug) => '$origin/$slug';

  Future<List<Map<String, dynamic>>> _catalog() async {
    final at = _catalogAt;
    if (_catalogCache != null &&
        at != null &&
        DateTime.now().difference(at) < const Duration(minutes: 10)) {
      return _catalogCache!;
    }
    final json = await fetchJson('$origin/fetch-novels.php?lang=en',
        referer: '$origin/');
    final novels = (json['novels'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => e.cast<String, dynamic>())
        .where((n) =>
            '${n['language'] ?? 'English'}'
                .toLowerCase()
                .startsWith('english') &&
            '${n['rating'] ?? ''}' != '18+' &&
            !novelGenresAreAdult(_genreTokens(n)))
        .toList();
    _catalogCache = novels;
    _catalogAt = DateTime.now();
    return novels;
  }

  List<String> _genreTokens(Map<String, dynamic> n) => '${n['genre'] ?? ''}'
      .split(',')
      .map((g) => normalizeGenreName(g.trim()))
      .where((g) => g.isNotEmpty)
      .toList();

  ListItem _item(Map<String, dynamic> n) {
    final slug = '${n['slug'] ?? ''}';
    final cover = '${n['cover'] ?? ''}';
    return ListItem(
      url: detailUrlForSlug(slug),
      title: cleanTitle('${n['title'] ?? ''}'),
      coverUrl: cover.isEmpty ? '' : resolveUrl(origin, cover),
      status: '${n['status'] ?? ''}'.toLowerCase().contains('complet')
          ? 'Completed'
          : 'Ongoing',
      genres: _genreTokens(n),
      latestChapter: n['chapters'] != null ? '${n['chapters']}' : null,
    );
  }

  List<ListItem> _page(List<Map<String, dynamic>> all, int page) {
    const size = 22;
    final start = (page - 1) * size;
    if (start >= all.length) return const [];
    return all.skip(start).take(size).map(_item).toList();
  }

  @override
  Future<List<ListItem>> latest({int page = 1}) async =>
      _page(await _catalog(), page);

  @override
  Future<List<ListItem>> popular() async {
    final all = [...await _catalog()]..sort((a, b) =>
        (int.tryParse('${b['chapters'] ?? 0}') ?? 0)
            .compareTo(int.tryParse('${a['chapters'] ?? 0}') ?? 0));
    return _page(all, 1);
  }

  @override
  Future<List<ListItem>> completed({int page = 1}) async => _page(
      (await _catalog())
          .where(
              (n) => '${n['status'] ?? ''}'.toLowerCase().contains('complet'))
          .toList(),
      page);

  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async {
    final needle = q.trim().toLowerCase();
    return _page(
        (await _catalog())
            .where((n) =>
                '${n['title'] ?? ''}'.toLowerCase().contains(needle) ||
                '${n['author'] ?? ''}'.toLowerCase().contains(needle))
            .toList(),
        page);
  }

  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async {
    final needle = genre.trim().toLowerCase();
    return _page(
        (await _catalog())
            .where((n) => _genreTokens(n).any((g) => g.toLowerCase() == needle))
            .toList(),
        page);
  }

  @override
  Future<MangaDetail> detail(String detailUrl) async {
    final slug =
        Uri.parse(detailUrl).path.split('/').where((p) => p.isNotEmpty).last;
    final json = await fetchJson(
        '$origin/fetch-novel-details.php?slug=${Uri.encodeQueryComponent(slug)}&lang=en',
        referer: detailUrl);
    if (json['error'] != null) throw StateError('Novel not found');
    final genres = _genreTokens(json);
    final chapters = <Chapter>[];
    for (final c in (json['chapters'] as List? ?? const []).whereType<Map>()) {
      final title = '${c['title'] ?? ''}'.trim();
      // API list is authoritative for real chapters (custom titles
      // kept, incl. prologue/epilogue); drop announcement/notice/
      // author-note and other non-chapter items mixed into it.
      if (title.isNotEmpty && _isJunkChapterTitle(title)) continue;
      chapters.add(Chapter(
        id: '$origin/fetch-chapter-content.php?chapter_id=${c['id']}',
        mangaId: '$key--$slug',
        number: novelChapterNumber(title).isNotEmpty
            ? novelChapterNumber(title)
            : '${chapters.length + 1}',
        title: title.isEmpty ? 'Chapter ${chapters.length + 1}' : title,
      ));
    }
    final cover = '${json['cover'] ?? ''}';
    final rating = double.tryParse('${json['avg_rating'] ?? ''}');
    final manga = makeManga(
      source: key,
      sourceUrl: detailUrl,
      title: cleanTitle('${json['title'] ?? ''}'),
      coverUrl: cover.isEmpty ? '' : resolveUrl(origin, cover),
      status: '${json['status'] ?? ''}'.toLowerCase().contains('complet')
          ? 'Completed'
          : 'Ongoing',
      type: 'Novel',
      genres: genres,
      chapterCount: chapters.length,
      latestChapter: chapters.isEmpty ? null : chapters.last.number,
      avgRating: (rating != null && rating > 0) ? rating : null,
      views: int.tryParse('${json['view_count'] ?? 0}') ?? 0,
    );
    return MangaDetail(
      manga: manga,
      genres: [
        for (final g in genres)
          Genre(
              id: '$key--$g',
              name: g,
              slug: g,
              partition: 'safe',
              isAdult: false),
      ],
      chapters: chapters,
      author: '${json['author'] ?? ''}'.trim(),
      synopsis: cleanNovelSynopsisText('${json['description'] ?? ''}'),
      ratingAvg: (rating != null && rating > 0) ? rating : null,
      ratingCount: int.tryParse('${json['rating_count'] ?? 0}') ?? 0,
    );
  }

  @override
  Future<List<String>> chapterParagraphs(
      String chapterUrl, String mangaUrl) async {
    final json = await fetchJson(chapterUrl, referer: mangaUrl);
    final content = '${json['content'] ?? ''}';
    final paras = normalizeNovelContent(content);
    if (paras.isEmpty) throw StateError('Chapter text not found');
    return paras;
  }
}

/// All novel sources in reliability order (probe 2026-12-14).
List<SourceClient> novelSources() => [
      FwnNovelSource(
          key: 'fwn-net',
          origin: 'https://freewebnovel.net',
          name: 'FreeWebNovelNet',
          style: 'net'),
      NovelWebSource(),
      FwnNovelSource(
          key: 'fwn-org',
          origin: 'https://freewebnovel.org',
          name: 'FreeWebNovelOrg',
          style: 'org'),
      FwnNovelSource(
          key: 'novelfull',
          origin: 'https://novelfull.net',
          name: 'NovelFull',
          style: 'full'),
      FwnNovelSource(
          key: 'fwn-com',
          origin: 'https://freewebnovel.com',
          name: 'FreeWebNovelCom',
          style: 'com'),
    ];

/// Decode helper kept for fixture tests.
List<String> novelParagraphsFromJsonContent(String raw) =>
    normalizeNovelContent((jsonDecode(raw) as Map)['content'] as String? ?? '');
