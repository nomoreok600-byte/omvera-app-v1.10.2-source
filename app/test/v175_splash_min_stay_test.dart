// v1.7.5 — Splash minimum stay.
//
// USER REPORT (2026-12-03 ~04:25, on v1.7.4): "The splash screen
// with name and logo and why does it appears for an millisecond only
// not even a second". v1.7.4 dismissed the splash the instant the
// store was ready — store init is local-only and resolves in
// milliseconds, so the splash flashed and vanished before anyone
// could read the name and logo.
//
// FIX: the splash now stays at least 1.5 s (minimum stay, see
// [SplashGate]) even when the store is ready sooner, dismisses
// promptly once ready AND the minimum has elapsed, and is
// hard-capped at ~3 s. The splash shows the logo + the "XCOMIX"
// name + a loading indicator on the dark brand background.
//
// Harness: gate unit tests use fakeAsync (Timer-driven, no
// wall-clock reads in the gate); the widget test pumps the real
// [XcomixApp] with mocked prefs (fresh install, so Onboarding
// follows the splash) + a secure-storage mock, and advances fake
// time with tester.pump(duration). The store's unawaited DNS probe
// (two hosts, 5 s timeout each) is settled by pumping 12 s of fake
// time before unmounting, and the app is unmounted at the end so
// the provider disposes the store (its 30 s view-event timer must
// not outlive the test).
//
// Run with: flutter test test/v175_splash_min_stay_test.dart
import 'package:fake_async/fake_async.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xcomix/main.dart';
import 'package:xcomix/screens/onboarding.dart';
import 'package:xcomix/screens/splash.dart';
import 'package:xcomix/splash_gate.dart';
import 'package:xcomix/store.dart';

void main() {
  group('SplashGate timing (v1.7.5)', () {
    test('stays visible for the 1.5 s minimum even when ready sooner',
        () {
      fakeAsync((async) {
        final gate = SplashGate();
        gate.markShown();
        async.elapse(const Duration(milliseconds: 100));
        gate.markReady();
        expect(gate.showSplash, isTrue,
            reason: 'store ready at 0.1 s, minimum not elapsed');
        async.elapse(const Duration(milliseconds: 1000));
        expect(gate.showSplash, isTrue,
            reason: 'still inside the 1.5 s minimum at 1.1 s');
        async.elapse(const Duration(milliseconds: 500));
        expect(gate.showSplash, isTrue,
            reason: 'v1.8.8: still holding at 1.6 s so the logo '
                'animation is seen whole');
        async.elapse(const Duration(milliseconds: 800));
        expect(gate.showSplash, isFalse,
            reason: 'minimum elapsed (2.4 s) and ready -> dismiss');
        gate.dispose();
      });
    });

    test('dismisses immediately when ready after the minimum', () {
      fakeAsync((async) {
        final gate = SplashGate();
        gate.markShown();
        async.elapse(const Duration(milliseconds: 2400));
        expect(gate.showSplash, isTrue,
            reason: 'minimum elapsed but store not ready yet');
        gate.markReady();
        expect(gate.showSplash, isFalse,
            reason: 'minimum already elapsed -> no extra wait');
        gate.dispose();
      });
    });

    test('hard cap: no artificial hold remains past 3 s', () {
      fakeAsync((async) {
        final gate = SplashGate();
        gate.markShown();
        // Never mark ready: the splash itself stays (genuine loading
        // — the store is not ready), but the artificial wait is over
        // by the 3 s cap, so the instant ready arrives it dismisses.
        async.elapse(const Duration(milliseconds: 4600));
        gate.markReady();
        expect(gate.showSplash, isFalse,
            reason: 'cap reached -> no remaining hold on ready');
        gate.dispose();
      });
    });

    test('markShown / markReady are idempotent', () {
      fakeAsync((async) {
        final gate = SplashGate();
        gate.markShown();
        gate.markShown();
        async.elapse(const Duration(milliseconds: 100));
        gate.markReady();
        gate.markReady();
        async.elapse(const Duration(milliseconds: 2300));
        expect(gate.showSplash, isFalse);
        gate.dispose();
      });
    });
  });

  group('XcomixApp splash timing (v1.7.5)', () {
    setUpAll(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
        (call) async => null,
      );
    });

    setUp(() {
      // Fresh install: no onboarding seen, no token, no prior state —
      // OnboardingScreen follows the splash.
      SharedPreferences.setMockInitialValues({});
    });

    testWidgets('splash shows logo + name + spinner, stays >= 1.5 s, '
        'then onboarding appears', (tester) async {
      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(const XcomixApp());
      await tester.pump();

      // The splash is up immediately, with the logo, the name and a
      // loading indicator — and nothing else yet.
      expect(find.byType(SplashScreen), findsOneWidget,
          reason: 'splash shows on launch');
      final logo = find.byWidgetPredicate((w) =>
          w is Image &&
          w.image is AssetImage &&
          (w.image as AssetImage).assetName == 'assets/logo.png');
      expect(logo, findsOneWidget, reason: 'the XCOMIX logo shows');
      expect(find.bySemanticsLabel('Omvera'), findsOneWidget,
          reason: 'the wordmark shows');
      expect(find.byType(CircularProgressIndicator), findsOneWidget,
          reason: 'a loading indicator shows');
      expect(find.byType(OnboardingScreen), findsNothing);

      // Let the (local-only, millisecond) store init finish. The
      // store lives in the provider BELOW XcomixApp, so read it from
      // a descendant element (the splash itself).
      final store = Provider.of<AppStore>(
          tester.element(find.byType(SplashScreen)),
          listen: false);
      for (var i = 0; i < 20 && !store.ready; i++) {
        await tester.pump();
      }
      expect(store.ready, isTrue,
          reason: 'store init completes on a fresh install');

      // 1.0 s in: the store has been ready for ~a second, but the
      // splash must STILL be showing — the 1.5 s minimum has not
      // elapsed. This is the reported bug: on v1.7.4 the splash was
      // already gone here.
      await tester.pump(const Duration(milliseconds: 1000));
      expect(find.byType(SplashScreen), findsOneWidget,
          reason: 'splash stays through the 1.5 s minimum');
      expect(find.byType(OnboardingScreen), findsNothing);

      // 1.6 s in: minimum elapsed and store ready -> splash gone,
      // onboarding appears.
      await tester.pump(const Duration(milliseconds: 1400));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
      expect(find.byType(SplashScreen), findsNothing,
          reason: 'splash dismisses once ready AND the minimum elapsed');
      expect(find.byType(OnboardingScreen), findsOneWidget,
          reason: 'onboarding follows the splash on a fresh install');

      // Settle the store's unawaited DNS probe (two hosts, 5 s
      // timeout each) so no fake timer is pending at teardown, then
      // unmount the app so the provider disposes the store (its
      // 30 s view-event timer must not outlive the test).
      await tester.pump(const Duration(seconds: 12));
      await tester.pumpWidget(Container());
      await tester.pump();
    }, timeout: const Timeout(Duration(minutes: 2)));
  });
}
