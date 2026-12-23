// Issue 2 (v1.4.5): the sign-in / register form was hidden by the
// keyboard. AuthForm lives in a modal bottom sheet (You tab, Library,
// Community, ...), which does not resize for the keyboard, so the
// fields and the submit button slid underneath it and could not be
// reached.
//
// These tests simulate an open keyboard (viewInsets.bottom = 300 on
// a 390x600 surface, so the keyboard covers the bottom 300px) and
// assert the submit button and every field can be brought ABOVE the
// keyboard line (y = 300) by scrolling — and that the button is
// tappable there. They fail on the old AuthForm (fixed 24px padding,
// no keyboard inset) and pass once the form pads its scrollable
// bottom by MediaQuery.viewInsets.bottom.
//
// Run with: flutter test test/auth_keyboard_test.dart
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/store.dart';
import 'package:xcomix/theme.dart';
import 'package:xcomix/widgets.dart';

const _width = 390.0;
const _height = 600.0;
const _keyboard = 300.0;
const _keyboardTop = _height - _keyboard; // 300: keyboard covers y 300..600.

// Pumps AuthForm in a fixed-height host that does NOT resize for the
// keyboard — the same situation as the modal bottom sheet that hosts
// it in the app. (A Scaffold body would shrink and hide the bug.)
Future<void> _pumpAuthForm(WidgetTester tester) async {
  tester.view.physicalSize = const Size(_width, _height);
  tester.view.devicePixelRatio = 1.0;
  tester.view.viewInsets = const FakeViewPadding(bottom: _keyboard);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ChangeNotifierProvider<AppStore>(
      create: (_) => AppStore(),
      child: MaterialApp(
        theme: XcomixTheme.themeFor(false),
        // Scaffold with resizeToAvoidBottomInset: false: the body
        // keeps its full height when the keyboard opens, exactly like
        // the modal bottom sheet that hosts AuthForm in the app. (A
        // default Scaffold would shrink the body and hide the bug.)
        home: const Scaffold(
          resizeToAvoidBottomInset: false,
          body: SizedBox(
            width: _width,
            height: _height,
            child: AuthForm(),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Finder _authScrollView() => find.descendant(
      of: find.byType(AuthForm),
      matching: find.byType(SingleChildScrollView),
    );

Future<void> _scrollToBottom(WidgetTester tester) async {
  // Drag twice: the first drag scrolls, the second proves the list is
  // at its max extent (no further movement).
  await tester.drag(_authScrollView(), const Offset(0, -3000));
  await tester.pumpAndSettle();
  await tester.drag(_authScrollView(), const Offset(0, -3000));
  await tester.pumpAndSettle();
}

Future<void> _scrollToTop(WidgetTester tester) async {
  await tester.drag(_authScrollView(), const Offset(0, 3000));
  await tester.pumpAndSettle();
  await tester.drag(_authScrollView(), const Offset(0, 3000));
  await tester.pumpAndSettle();
}

// The scrollable must leave room for the keyboard below its content,
// otherwise the last items can never rise above the keyboard line.
void _expectKeyboardRoom(WidgetTester tester) {
  final sv = tester.widget<SingleChildScrollView>(_authScrollView());
  final padding = sv.padding;
  expect(padding, isA<EdgeInsets>(),
      reason: 'AuthForm scroll view must use EdgeInsets padding');
  expect((padding as EdgeInsets).bottom, greaterThanOrEqualTo(_keyboard),
      reason: 'scroll view bottom padding must cover the keyboard inset');
}

void _expectAboveKeyboard(WidgetTester tester, Finder finder, String what) {
  final rect = tester.getRect(finder);
  expect(rect.top, greaterThanOrEqualTo(0),
      reason: '$what is cut off at the top');
  expect(rect.bottom, lessThanOrEqualTo(_keyboardTop),
      reason:
          '$what sits under the keyboard (bottom ${rect.bottom} > keyboard top $_keyboardTop)');
}

void main() {
  setUpAll(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets(
      'login: submit button and password field stay above the keyboard',
      (tester) async {
    await _pumpAuthForm(tester);

    // Top of the form: the identifier field is reachable first.
    _expectAboveKeyboard(
        tester, find.text('Email or username'), 'Email field');
    _expectKeyboardRoom(tester);

    await _scrollToBottom(tester);
    _expectAboveKeyboard(tester, find.text('Password'), 'Password field');
    _expectAboveKeyboard(tester, find.text('Sign in'), 'Sign in button');

    // Tappable there: empty fields -> the validation error proves the
    // tap reached _submit instead of landing in the keyboard area.
    await tester.tap(find.text('Sign in'));
    await tester.pump();
    expect(find.text('Enter your email or username and password.'), findsOneWidget);

    // And the top is still reachable afterwards.
    await _scrollToTop(tester);
    _expectAboveKeyboard(
        tester, find.text('Email or username'), 'Email field');
  });

  testWidgets(
      'register: all fields and the Register button stay above the keyboard',
      (tester) async {
    await _pumpAuthForm(tester);

    await tester.tap(find.text('No account? Register'));
    await tester.pumpAndSettle();
    expect(find.text('Username'), findsOneWidget);
    expect(find.text('Email'), findsOneWidget);
    expect(find.text('Password'), findsOneWidget);
    _expectKeyboardRoom(tester);

    await _scrollToBottom(tester);
    _expectAboveKeyboard(tester, find.text('Password'), 'Password field');
    _expectAboveKeyboard(tester, find.text('Register'), 'Register button');

    await tester.tap(find.text('Register'));
    await tester.pump();
    expect(
        find.text('Fill in username, email and password.'), findsOneWidget);

    await _scrollToTop(tester);
    _expectAboveKeyboard(tester, find.text('Username'), 'Username field');
  });

  testWidgets(
      'auth sheet (You tab host): submit button stays above the keyboard',
      (tester) async {
    // Real host: a modal bottom sheet exactly as the You tab opens it
    // (isScrollControlled, AuthForm as the sheet content, no extra
    // wrapper — AuthForm itself must handle the keyboard inset).
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>(
        create: (_) => AppStore(),
        child: MaterialApp(
          theme: XcomixTheme.themeFor(false),
          home: Scaffold(
            body: Center(
              child: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showModalBottomSheet(
                    context: context,
                    isScrollControlled: true,
                    backgroundColor: XcomixTheme.background2,
                    shape: const RoundedRectangleBorder(
                      borderRadius:
                          BorderRadius.vertical(top: Radius.circular(24)),
                    ),
                    builder: (_) => const AuthForm(),
                  ),
                  child: const Text('Open sign in'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Open sign in'));
    await tester.pumpAndSettle();
    expect(find.text('Email or username'), findsOneWidget);

    // Keyboard slides in after the sheet is open: the form must react
    // to the inset change, not only to the inset at open time.
    tester.view.viewInsets = const FakeViewPadding(bottom: _keyboard);
    await tester.pumpAndSettle();

    await _scrollToBottom(tester);
    final rect = tester.getRect(find.text('Sign in'));
    expect(rect.bottom, lessThanOrEqualTo(844 - _keyboard),
        reason:
            'Sign in button sits under the keyboard (bottom ${rect.bottom} > keyboard top ${844 - _keyboard})');
    expect(rect.top, greaterThanOrEqualTo(0));

    await tester.tap(find.text('Sign in'));
    await tester.pump();
    expect(find.text('Enter your email or username and password.'), findsOneWidget);
  });
}
