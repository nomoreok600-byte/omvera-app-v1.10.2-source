// Issue 4 (v1.4.5): the You tab IS the profile, but users could not
// find or recognise it as one. These tests pin the profile contract:
//   - signed out: a clear "YOUR PROFILE" heading, a sign-in prompt,
//     and entries to Library and Settings; the sign-in button opens
//     the auth form.
//   - signed in: avatar initial, username, account email, library /
//     history stats from data the app already has, and entries to
//     Library, Settings and sign-out — all tappable.
//
// No network is used: the store is faked (signed-out store returns
// empty local lists; signed-in store returns a fixed user, two
// bookmarks and one history entry). No new API calls are made.
//
// Run with: flutter test test/you_screen_test.dart
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/models.dart';
import 'package:xcomix/screens/library.dart';
import 'package:xcomix/screens/settings.dart';
import 'package:xcomix/screens/you.dart';
import 'package:xcomix/sources/common.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';

// AppStore that never touches SharedPreferences / secure storage /
// the network: the You screen only needs loggedIn, user, and the
// server library/history the store caches — the single source of
// truth it shares with the Library screen (v1.4.9). A signed-in
// user's stats come from the SERVER lists (2 bookmarks, 1 history
// row), NOT from the local guest lists, which are empty for a
// signed-in user — that was the v1.4.9 Issue 1 bug ("0 Library" on
// You while Library showed 7).
class _FakeStore extends AppStore {
  final bool _signedIn;

  _FakeStore({bool signedIn = false}) : _signedIn = signedIn;

  final List<Manga> _bookmarks = [
    makeManga(
        source: 'katana',
        sourceUrl: 'https://up-fake.invalid/manga/one-piece',
        title: 'One Piece'),
    makeManga(
        source: 'katana',
        sourceUrl: 'https://up-fake.invalid/manga/naruto',
        title: 'Naruto'),
  ];

  @override
  bool get loggedIn => _signedIn;

  @override
  Map<String, dynamic>? get user => _signedIn
      ? {'username': 'rifat', 'email': 'rifat@example.com'}
      : null;

  @override
  List<Manga> guestBookmarkMangas() => <Manga>[];

  @override
  List<({Manga manga, String chapterId})> continueReading() =>
      <({Manga manga, String chapterId})>[];

  @override
  Future<List<LibraryEntry>> serverLibrary() async => _signedIn
      ? _bookmarks
          .map((m) => LibraryEntry(id: m.id, status: 'reading', manga: m))
          .toList()
      : [];

  @override
  Future<List<HistoryEntry>> serverHistory() async => _signedIn
      ? [
          HistoryEntry(
            mangaId: _bookmarks.first.id,
            chapterId: 'ch-1',
            title: _bookmarks.first.title,
            slug: _bookmarks.first.slug,
            coverUrl: '',
            isAdult: false,
          ),
        ]
      : [];
}

Future<void> _pumpYou(WidgetTester tester, AppStore store) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ChangeNotifierProvider<AppStore>.value(
      value: store,
      // A Material above the app: screens pushed from the You tab
      // (Library, Settings) have no Scaffold of their own — in the
      // real app they sit under MainShell's Scaffold. Without this
      // the Library tab cards' InkWells find no Material ancestor.
      child: Material(
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: const Scaffold(body: YouScreen()),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// Pops the pushed [screenType] route. Bounded pumps, not
/// pumpAndSettle: Settings shows a repeating shimmer while it loads,
/// which never settles.
Future<void> _popRoute(WidgetTester tester, Type screenType) async {
  Navigator.of(tester.element(find.byType(screenType))).pop();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  setUpAll(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('signed out: profile heading, sign-in prompt, Library/Settings',
      (tester) async {
    await _pumpYou(tester, _FakeStore());

    // The tab must read as the user's profile, not a blank page.
    expect(find.text('YOUR PROFILE'), findsOneWidget);
    expect(find.text('Welcome to Omvera'), findsOneWidget);
    expect(find.textContaining('Sign in with your Omvera account'),
        findsOneWidget);

    // The sign-in entry is obvious and opens the auth form.
    expect(find.text('Sign in / Register'), findsOneWidget);
    await tester.tap(find.text('Sign in / Register'));
    await tester.pumpAndSettle();
    expect(find.text('Email or username'), findsOneWidget);
    expect(find.text('Password'), findsOneWidget);
    await tester.tapAt(const Offset(195, 60)); // dismiss the sheet
    await tester.pumpAndSettle();

    // Library and Settings are reachable without signing in.
    expect(find.text('Library'), findsOneWidget);
    await tester.tap(find.text('Library'));
    await tester.pumpAndSettle();
    expect(find.byType(LibraryScreen), findsOneWidget);
    await _popRoute(tester, LibraryScreen);

    expect(find.text('Settings'), findsOneWidget);
  });

  testWidgets('signed in: identity, stats, Library/Settings/sign-out',
      (tester) async {
    await _pumpYou(tester, _FakeStore(signedIn: true));

    // Identity: the profile header names the account.
    expect(find.text('YOUR PROFILE'), findsOneWidget);
    expect(find.text('rifat'), findsOneWidget);
    expect(find.text('rifat@example.com'), findsOneWidget);
    expect(find.text('R'), findsOneWidget); // avatar initial
    expect(find.text('Member'), findsOneWidget);

    // Stats from the shared server cache (v1.4.9): 2 server
    // bookmarks, 1 server history row. (No rank/score: the app does
    // not fetch the current user's rank anywhere.) The local guest
    // lists are EMPTY for this signed-in user — the old code counted
    // those and showed 0.
    expect(find.text('Library'), findsWidgets);
    expect(find.text('2'), findsOneWidget);
    expect(find.text('History'), findsOneWidget);
    expect(find.text('1'), findsOneWidget);
    // Reading stats (v1.8.3): honest tracked-from label + cards.
    expect(find.byKey(const Key('reading-stats-section')), findsOneWidget);
    expect(find.text('READING STATS'), findsOneWidget);
    expect(find.text('Tracked from this version onward'), findsOneWidget);
    expect(find.text('Reading time'), findsOneWidget);
    expect(find.text('Day streak'), findsOneWidget);

    // Library entry opens the Library screen. (v1.9.0: the
    // Manga/Novels switcher pushes it below the fold — scroll first.)
    await tester.scrollUntilVisible(find.text('MORE'), 200);
    final libraryTile = find.widgetWithText(ListTile, 'Library');
    expect(libraryTile, findsOneWidget);
    await tester.scrollUntilVisible(libraryTile, 200);
    await tester.ensureVisible(libraryTile);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(libraryTile);
    await tester.pumpAndSettle();
    expect(find.byType(LibraryScreen), findsOneWidget);
    await _popRoute(tester, LibraryScreen);

    // Settings entry opens Settings.
    final settingsTile = find.widgetWithText(ListTile, 'Settings');
    expect(settingsTile, findsOneWidget);
    await tester.scrollUntilVisible(settingsTile, 200);
    await tester.tap(settingsTile);
    // Bounded pumps, not pumpAndSettle: Settings shows a repeating
    // shimmer while it loads, which never settles.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(SettingsScreen), findsOneWidget);
    await _popRoute(tester, SettingsScreen);

    // Sign-out is present and asks for confirmation (cancel keeps
    // the user signed in).
    await tester.scrollUntilVisible(find.text('Sign out'), 200);
    await tester.tap(find.text('Sign out'));
    await tester.pumpAndSettle();
    expect(find.text('Sign out?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    // The profile list is still scrolled down to the sign-out button,
    // so the identity card at the top is unmounted (ListView lazily
    // builds — scrollUntilVisible cannot target an unbuilt widget);
    // drag the list back to the top before asserting on it.
    await tester.drag(find.byType(ListView), const Offset(0, 3000));
    await tester.pumpAndSettle();
    expect(find.text('rifat'), findsOneWidget);
  });
}
