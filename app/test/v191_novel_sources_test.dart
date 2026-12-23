// v1.9.1 novel import cleanup: synopsis must be only the real
// summary, chapter lists only real chapters, chapter bodies only
// story text. Fixtures model the live detail/chapter page
// furniture (ratings, share, see-all, latest chapters, comments,
// related novels, ads, announcements) that used to leak in.
import 'package:flutter_test/flutter_test.dart';
import 'package:xcomix/novels/novel_sources.dart';

void main() {
  group('synopsis extraction', () {
    test('only the real summary survives page furniture', () {
      const html = '''
<html><head><style>.m-desc{color:red}</style></head><body>
<div class="m-info"><h1 class="tit">Shadow Slave</h1>
<p>4.8 / 5 (12,345 votes)</p><p>Rate this novel</p></div>
<div class="m-desc">
<h3>SUMMARY</h3>
<p>Growing up in poverty, Sunny never expected anything good from life.</p>
<p>However, even he did not anticipate being chosen by the Nightmare Spell.</p>
<a class="see-all" href="#">See all</a>
</div>
<div class="actions"><p>Add to Library</p><p>Chapter list</p></div>
<div class="latest"><h3>Latest Chapters</h3>
<p>Chapter 3268: The End</p></div>
<div id="novel-comments"><h3>Novel Comments</h3>
<p>Great novel, highly recommended!</p></div>
<div class="related"><h3>Related Novels</h3>
<p>Some Other Novel</p><p>Another Related Tale</p></div>
</body></html>''';
      expect(
        parseNovelSynopsis(html),
        'Growing up in poverty, Sunny never expected anything good '
        'from life.\n\n'
        'However, even he did not anticipate being chosen by the '
        'Nightmare Spell.',
      );
    });

    test('junk inside the description container is stripped', () {
      const html = '''
<div class="m-desc">
<p>SUMMARY</p>
<p>Author: Guiltythree</p>
<p>Status: Ongoing</p>
<p>A weak hunter is used as bait and gains a hidden system.</p>
<p>Read this novel online free at freewebnovel.net for updates.</p>
<p>4.5 / 5 (999 votes)</p>
<p>Share this novel with your friends</p>
<p>He must survive the dungeon that killed his party.<br>See all</p>
<p>Hide</p>
<div class="related-novels"><p>Related Novels</p>
<p>Unrelated Recommendation</p></div>
</div>''';
      final synopsis = parseNovelSynopsis(html);
      expect(synopsis, contains('A weak hunter is used as bait'));
      expect(synopsis, contains('He must survive the dungeon'));
      expect(synopsis, isNot(contains('SUMMARY')));
      expect(synopsis, isNot(contains('Author')));
      expect(synopsis, isNot(contains('freewebnovel')));
      expect(synopsis, isNot(contains('votes')));
      expect(synopsis, isNot(contains('Share')));
      expect(synopsis, isNot(contains('See all')));
      expect(synopsis, isNot(contains('Unrelated')));
    });

    test('raw description text (novelweb) is cleaned', () {
      const raw = 'SUMMARY\n'
          'A girl wakes up in a novel she once read.\n'
          'Read online free at novelweb.in\n'
          'Status: Completed\n'
          'She decides to change the ending.\n'
          'Related Novels\n'
          'Some Other Book';
      final cleaned = cleanNovelSynopsisText(raw);
      expect(cleaned, contains('A girl wakes up'));
      expect(cleaned, contains('She decides to change the ending.'));
      expect(cleaned, isNot(contains('SUMMARY')));
      expect(cleaned, isNot(contains('novelweb')));
      expect(cleaned, isNot(contains('Status')));
      expect(cleaned, isNot(contains('Some Other Book')));
    });
  });

  group('chapter list filtering', () {
    test('options: nav, related and announcements dropped', () {
      const html = '''
<select id="chapter-select">
<option value="/">Home</option>
<option value="/genre/Action">Action</option>
<option value="/latest-release-novel">Latest</option>
<option value="/shadow-slave.html">Shadow Slave</option>
<option value="/shadow-slave/prologue.html">Prologue</option>
<option value="/shadow-slave/chapter-1-nightmare-begins.html">Chapter 1: Nightmare Begins</option>
<option value="/shadow-slave/chapter-2.html">Chapter 2</option>
<option value="/shadow-slave/chapter-2.html">Chapter 2</option>
<option value="/shadow-slave/announcement.html">Announcement: Hiatus</option>
<option value="/shadow-slave/chapter-3.html">Author's Note</option>
<option value="/shadow-slave/notice.html">Notice: Release Schedule Update</option>
<option value="/other-novel/chapter-1.html">Chapter 1: Other Book</option>
<option value="/shadow-slave/chapter-3-third.html">Chapter 3: Third</option>
<option value="/shadow-slave/epilogue.html">Epilogue</option>
</select>''';
      final rows = parseFwnChapterRows(html, 'https://freewebnovel.net',
          novelSlug: 'shadow-slave');
      expect(rows.map((r) => r.title), [
        'Prologue',
        'Chapter 1: Nightmare Begins',
        'Chapter 2',
        'Chapter 3: Third',
        'Epilogue',
      ]);
    });

    test('detail links: related/nav dropped via dominant slug', () {
      const html = '''
<ul class="chapter-list">
<li><a class="con" href="/shadow-slave/chapter-1.html">Chapter 1: Start</a></li>
<li><a class="con" href="/shadow-slave/chapter-2.html">Chapter 2: Next</a></li>
<li><a class="con" href="/shadow-slave/4-fourth.html">Chapter 4: Fourth</a></li>
<li><a class="con" href="/other-novel/chapter-1.html">Chapter 1: Other</a></li>
<li><a class="con" href="/genre/Fantasy">Fantasy</a></li>
<li><a class="con" href="/shadow-slave.html">Shadow Slave</a></li>
<li><a class="con" href="/shadow-slave/announcement.html">Announcement</a></li>
</ul>
<div class="related"><a class="con" href="/related-book/chapter-9.html">Chapter 9: Related</a></div>''';
      final rows = parseFwnChapterRows(html, 'https://freewebnovel.net');
      expect(rows.map((r) => r.title), [
        'Chapter 1: Start',
        'Chapter 2: Next',
        'Chapter 4: Fourth',
      ]);
    });

    test('custom titles kept when URL or title marks a chapter', () {
      const html = '''
<select>
<option value="/shadow-slave/chapter-10-the-fall.html">The Fall</option>
<option value="/shadow-slave/the-rise.html">Chapter 11: The Rise</option>
<option value="/shadow-slave/side-story-1.html">Side Story 1: A Day Off</option>
<option value="/shadow-slave/chapter-12.html">Chapter 12: Announcement</option>
</select>''';
      final rows = parseFwnChapterRows(html, 'https://freewebnovel.net',
          novelSlug: 'shadow-slave');
      expect(rows.map((r) => r.title), [
        'The Fall',
        'Chapter 11: The Rise',
        'Side Story 1: A Day Off',
        'Chapter 12: Announcement',
      ]);
    });
  });

  group('chapter body extraction', () {
    test('only story survives ads, notices and trailing sections', () {
      const html = '''
<html><body>
<nav><p>Home Latest Popular</p></nav>
<div id="chapter-content" class="chapter-c">
<p>Chapter 1: Nightmare Begins</p>
<p>You are reading Chapter 1 at freewebnovel.net</p>
<p>Sunny woke in the dark, chained to a wall.</p>
<p>Advertisement</p>
<p>Sponsored: buy coins now, click here to read more chapters</p>
<p>The announcement echoed through the hall, and Mara understood that the king had lied to everyone about the war.</p>
<p>Translator: someone</p>
<p>Announcement: Chapter 2 will be delayed, sorry readers, see our Patreon for the schedule update.</p>
<p>Please support us on Patreon for advance chapters.</p>
<p>He counted the shadows, slowly, one by one.</p>
<p>Read the latest chapter at freewebnovel.net</p>
<div class="chapter-nav"><a href="#">Prev Chapter</a>
<a href="#">Next Chapter</a></div>
<h3>Related Novels</h3>
<p>Some Other Novel</p>
<h3>Novel Comments</h3>
<p>First! Great chapter.</p>
</div>
<div class="recommendations"><h3>You may also like</h3>
<p>Recommended Tale</p></div>
<footer><p>Copyright 2026. All rights reserved.</p></footer>
</body></html>''';
      expect(parseNovelParagraphs(html), [
        'Sunny woke in the dark, chained to a wall.',
        'The announcement echoed through the hall, and Mara understood '
            'that the king had lied to everyone about the war.',
        'He counted the shadows, slowly, one by one.',
      ]);
    });

    test('plain-text content: junk and trailing sections dropped', () {
      const content = 'Chapter 5: The Gate\n\n'
          'She stepped through the gate.\n\n'
          'Join our Discord for chapter updates: discord.gg/example\n\n'
          'Update: the next chapter releases tomorrow, sorry for the delay.\n\n'
          'The advertisement on the ruined wall promised a paradise '
          'that no longer existed, and she laughed at it bitterly.\n\n'
          'Related Novels\n\n'
          'Some Other Novel\n\n'
          'Comments\n\n'
          'Nice chapter!';
      expect(normalizeNovelContent(content), [
        'She stepped through the gate.',
        'The advertisement on the ruined wall promised a paradise '
            'that no longer existed, and she laughed at it bitterly.',
      ]);
    });

    test('html content fragment without container still cleaned', () {
      const content = '<p>One.</p>'
          '<p>Report chapter if you find any errors.</p>'
          '<p>Two.</p>'
          '<p>You may also like</p><p>Other Book</p>';
      expect(normalizeNovelContent(content), ['One.', 'Two.']);
    });
  });
}
