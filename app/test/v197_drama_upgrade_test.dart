// v1.9.7 Microdrama upgrade: dedupe/sort, no source names in UI labels,
// resume-position preservation, per-episode progress, empty-state action.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/drama/drama_library.dart';
import 'package:xcomix/drama/drama_models.dart';
import 'package:xcomix/drama/drama_widgets.dart';

DramaItem _item(
  String slug, {
  String title = 'Title',
  int plays = 0,
  int likes = 0,
  String eps = '',
}) =>
    DramaItem(
      slug: slug,
      title: '$title $slug',
      playCount: plays,
      likeCount: likes,
      latestEpisodeLabel: eps,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('dedupe by slug keeps first occurrence and order', () {
    final out = dedupeDramaItems([
      _item('a'),
      _item('b'),
      _item('a', title: 'Dupe'),
      _item('c'),
      _item('b'),
    ]);
    expect(out.map((e) => e.slug), ['a', 'b', 'c']);
    expect(out.first.title, 'Title a');
  });

  test('client sorts use existing fields', () {
    final items = [
      _item('a', plays: 10, likes: 5, eps: 'EP 12'),
      _item('b', plays: 900, likes: 1, eps: 'EP 60'),
      _item('c', plays: 50, likes: 99, eps: 'EP 3'),
    ];
    expect(sortDramaItems(items, DramaSort.mostWatched).first.slug, 'b');
    expect(sortDramaItems(items, DramaSort.mostLiked).first.slug, 'c');
    expect(sortDramaItems(items, DramaSort.mostEpisodes).first.slug, 'b');
    expect(sortDramaItems(items, DramaSort.titleAz).first.slug, 'a');
    expect(DramaSort.trending.serverKey, 'hot');
    expect(DramaSort.newest.serverKey, 'latest');
  });

  test('collection labels and section titles never expose source names', () {
    for (var i = 0; i < kFeaturedDramaProviders.length; i++) {
      final label = dramaCollectionLabel(kFeaturedDramaProviders[i], i);
      expect(
          label,
          isNot(contains(kFeaturedDramaProviders[i].label == 'All Sites'
              ? 'Sites'
              : kFeaturedDramaProviders[i].label)));
    }
    expect(dramaSafeSectionTitle('DramaBox · Trending'), 'Trending');
    expect(dramaSafeSectionTitle('ShortMax'), 'Trending');
    expect(dramaSafeSectionTitle('Hot Picks'), 'Hot Picks');
  });

  test('adult items are flagged for Safe-only filtering', () {
    expect(
      const DramaItem(slug: 'x', title: 'Story', tags: ['Adult']).isAdult,
      isTrue,
    );
    expect(
      const DramaItem(slug: 'y', title: 'Sweet Romance').isAdult,
      isFalse,
    );
  });

  test('recordWatch preserves resume point and tracks episode progress',
      () async {
    SharedPreferences.setMockInitialValues({});
    final lib = DramaLibrary.instance;
    await lib.bindAccount('v197-test');
    final item = _item('resume-1');
    await lib.recordWatch(item,
        episode: 3, totalEpisodes: 40, positionSec: 45, durationSec: 90);
    expect(lib.historyFor('resume-1')?.positionSec, 45);
    expect(lib.episodeProgress('resume-1', 3), closeTo(0.5, 0.001));
    // Bare reopen (position 0) must not wipe the resume point.
    await lib.recordWatch(item, episode: 3, totalEpisodes: 40);
    expect(lib.historyFor('resume-1')?.positionSec, 45);
    expect(lib.isEpisodeWatched('resume-1', 3), isTrue);
    expect(lib.watchedEpisodeCount('resume-1'), 1);
    // Watchlist status + removal.
    await lib.setStatus(item, 'plan');
    expect(lib.isBookmarked('resume-1'), isTrue);
    expect(lib.statusOf('resume-1'), 'plan');
    await lib.removeBookmark('resume-1');
    expect(lib.isBookmarked('resume-1'), isFalse);
    // History remove + undo restore.
    final entry = lib.historyFor('resume-1')!;
    await lib.removeHistory('resume-1');
    expect(lib.historyFor('resume-1'), isNull);
    await lib.restoreHistory(entry);
    expect(lib.historyFor('resume-1')?.episode, 3);
    // Player prefs round-trip.
    await lib.savePlayerPrefs(
        autoNext: false, speed: 1.5, fit: 'contain', muted: true);
    final prefs = await lib.loadPlayerPrefs();
    expect(prefs.autoNext, isFalse);
    expect(prefs.speed, 1.5);
    expect(prefs.fit, 'contain');
    expect(prefs.muted, isTrue);
  });

  testWidgets('poster placeholder and empty state render + act',
      (tester) async {
    var tapped = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              const SizedBox(
                width: 120,
                height: 180,
                child: DramaPosterPlaceholder(title: 'No Cover Story'),
              ),
              Expanded(
                child: DramaEmptyState(
                  title: 'Nothing here',
                  message: 'Try again.',
                  actionLabel: 'Retry',
                  onAction: () => tapped++,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    expect(find.text('No Cover Story'), findsOneWidget);
    expect(find.text('Nothing here'), findsOneWidget);
    await tester.tap(find.text('Retry'));
    expect(tapped, 1);
  });

  testWidgets('sort bar reports selection', (tester) async {
    DramaSort? picked;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DramaSortBar(
            selected: DramaSort.trending,
            onSelect: (s) => picked = s,
          ),
        ),
      ),
    );
    await tester.tap(find.text('Newest'));
    expect(picked, DramaSort.newest);
  });
}
