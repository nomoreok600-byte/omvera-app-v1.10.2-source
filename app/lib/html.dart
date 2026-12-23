// Tiny regex-based HTML helpers.
//
// No new dependencies: the `html` package is NOT in pubspec, so all
// extraction here is done with regular expressions, mirroring the
// backend's extractor approach (backend/lib/master/extractors.js).

// Decode HTML entities (named + decimal + hex numeric) and strip tags.
String decodeEntities(String input) {
  var s = input;
  s = s.replaceAllMapped(
    RegExp(r'&#(\d+);'),
    (m) => String.fromCharCode(int.tryParse(m.group(1)!) ?? 0),
  );
  s = s.replaceAllMapped(
    RegExp(r'&#x([0-9a-fA-F]+);'),
    (m) => String.fromCharCode(int.tryParse(m.group(1)!, radix: 16) ?? 0),
  );
  const named = {
    '&amp;': '&',
    '&lt;': '<',
    '&gt;': '>',
    '&quot;': '"',
    '&apos;': "'",
    '&#39;': "'",
    '&#039;': "'",
    '&rsquo;': '\u2019',
    '&#8217;': '\u2019',
    '&lsquo;': '\u2018',
    '&nbsp;': ' ',
    '&middot;': '\u00b7',
    '&mdash;': '\u2014',
    '&ndash;': '\u2013',
    '&hellip;': '\u2026',
  };
  named.forEach((k, v) => s = s.replaceAll(k, v));
  return s;
}

/// Remove all tags, collapse whitespace, trim.
String stripTags(String input) {
  return decodeEntities(
    input.replaceAll(RegExp(r'<[^>]+>'), ' '),
  ).replaceAll(RegExp(r'\s+'), ' ').trim();
}

/// Text between the first occurrence of [start] and the next [end].
/// Returns '' when either marker is absent.
String textBetween(String html, String start, String end) {
  final i = html.indexOf(start);
  if (i < 0) return '';
  final j = html.indexOf(end, i + start.length);
  if (j < 0) return '';
  return html.substring(i + start.length, j);
}

/// The value of attribute [name] in a single HTML tag string.
/// Handles double-quoted, single-quoted and unquoted values.
/// Returns '' when the attribute is absent.
String extractAttr(String tag, String name) {
  final m = RegExp(
    '''$name\\s*=\\s*"([^"]*)"|$name\\s*=\\s*'([^']*)'|$name\\s*=\\s*([^\\s>]+)''',
    caseSensitive: false,
  ).firstMatch(tag);
  if (m == null) return '';
  return (m.group(1) ?? m.group(2) ?? m.group(3) ?? '').trim();
}

/// Content of a <meta property|name="..."> tag. Tries both attribute orders.
String metaContent(String html, String property) {
  final esc = RegExp.escape(property);
  final re1 = RegExp(
    '<meta[^>]+(?:property|name)=["\']$esc["\'][^>]+content=["\']([^"\']+)["\']',
    caseSensitive: false,
  );
  final m1 = re1.firstMatch(html);
  if (m1 != null) return decodeEntities(m1.group(1)!);
  final re2 = RegExp(
    '<meta[^>]+content=["\']([^"\']+)["\'][^>]+(?:property|name)=["\']$esc["\']',
    caseSensitive: false,
  );
  final m2 = re2.firstMatch(html);
  return m2 != null ? decodeEntities(m2.group(1)!) : '';
}

/// Resolve [href] against [base] the way a browser would, including
/// protocol-relative (//host/...) and root-relative (/...) hrefs.
/// Returns [href] unchanged when it cannot be parsed.
///
/// SCHEME (v1.4.1): every absolute URL is upgraded http:// -> https://.
/// Android blocks cleartext (no usesCleartextTraffic in the manifest),
/// so an http:// cover or page image loads from a desktop client but
/// FAILS on the phone — mangatown covers (http://fmcdn / http://adsmg)
/// were the visible symptom: fallback tiles for every mangatown title
/// while katana/manhuahot/manganato (https) loaded fine. All source
/// hosts serve https (verified live), so the upgrade is safe.
String resolveUrl(String base, String href) {
  final h = href.trim();
  if (h.isEmpty) return '';
  if (h.startsWith('http://') || h.startsWith('https://')) {
    return httpsUpgrade(h);
  }
  try {
    final b = Uri.parse(base);
    if (h.startsWith('//')) return httpsUpgrade('${b.scheme}:$h');
    return httpsUpgrade(b.resolve(h).toString());
  } catch (_) {
    return h;
  }
}

/// Upgrade an absolute http:// URL to https://. Anything else is
/// returned unchanged.
String httpsUpgrade(String url) {
  final u = url.trim();
  if (u.toLowerCase().startsWith('http://')) {
    return 'https://${u.substring(7)}';
  }
  return u;
}

/// First capturing group of [pattern] in [input], or '' when no match.
String firstGroup(String input, RegExp pattern) {
  final m = pattern.firstMatch(input);
  return m != null && m.groupCount >= 1 ? (m.group(1) ?? '') : '';
}
