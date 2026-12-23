import 'models.dart';

/// "More like this" ranking (v1.8.3): pure logic over catalog
/// results the app already fetched. Candidates come from genre
/// browsing in the SAME mode partition as the open series, so a
/// Safe detail can never surface adult titles (and vice versa) —
/// the partition filter here is a second, explicit guard on top
/// of the catalog's own source partitioning.
List<Manga> rankSimilarSeries({
  required Manga current,
  required List<String> currentGenres,
  required List<Manga> candidates,
  int limit = 12,
}) {
  final wanted = {
    for (final g in currentGenres) _norm(g),
  }..remove('');
  final currentTitle = _norm(current.title);
  final seenTitles = <String>{currentTitle};
  final seenIds = <String>{current.id};

  final scored = <({Manga manga, int score, int order})>[];
  for (var i = 0; i < candidates.length; i++) {
    final c = candidates[i];
    // Mode partition is absolute.
    if (c.isAdult != current.isAdult) continue;
    if (seenIds.contains(c.id)) continue;
    final title = _norm(c.title);
    if (title.isEmpty || seenTitles.contains(title)) continue;
    seenIds.add(c.id);
    seenTitles.add(title);

    var score = 0;
    for (final g in c.genres) {
      if (wanted.contains(_norm(g))) score += 3;
    }
    if (c.type.isNotEmpty &&
        current.type.isNotEmpty &&
        _norm(c.type) == _norm(current.type)) {
      score += 2;
    }
    if (c.coverUrl.isNotEmpty) score += 1;
    // A candidate with no shared genre and a different type is
    // noise from a broad listing, not "similar".
    if (score <= 1) continue;
    scored.add((manga: c, score: score, order: i));
  }

  scored.sort((a, b) {
    final byScore = b.score.compareTo(a.score);
    return byScore != 0 ? byScore : a.order.compareTo(b.order);
  });
  return [for (final s in scored.take(limit)) s.manga];
}

String _norm(String value) =>
    value.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
