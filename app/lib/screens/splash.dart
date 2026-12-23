// Launch splash (v1.7.4; minimum-stay timing v1.7.5).
//
// USER REPORT (2026-12-03 ~01:30): "why is there no screen when the
// app open like other app like an splash screen or loading whatever
// that is". On launch the app showed a white window (the stock
// launch background) until the first Flutter frame — now it shows
// this branded screen: the XCOMIX logo + the "XCOMIX" name + a
// loading indicator on the dark brand background.
//
// TIMING (v1.7.5): v1.7.4 dismissed the splash the instant the store
// was ready — store init is local-only and resolves in milliseconds,
// so the splash flashed for a millisecond and the user reported
// (2026-12-03 ~04:25) it "appears for an millisecond only not even
// a second". The splash now stays at least 1.5 s (minimum stay, see
// splash_gate.dart) so the name and logo are readable, dismisses
// promptly once ready AND the minimum has elapsed, and is hard-capped
// at ~3 s. Shown while the store initializes on a cold start (see
// main.dart: the splash branch). The native launch background
// (android/.../launch_background.xml) shows the same logo on the
// same dark background before the first Flutter frame, so there is
// no white flash at any point.
//
// If the logo ever changes, update BOTH assets/logo.png (this
// widget + the app bar) and android/app/src/main/res/drawable/
// logo.png (the native launch background).

import 'package:flutter/material.dart';

import '../fx.dart';
import '../theme.dart';

class SplashScreen extends StatelessWidget {
  final bool adult;
  const SplashScreen({super.key, this.adult = false});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: XcomixTheme.background,
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Animation #4 full version, center stage. Plays while
            // loading; never delays or blocks app start.
            AnimatedLogo(
              adult: adult,
              logoSize: 96,
              fontSize: 28,
              letterSpacing: 3.0,
            ),
            const SizedBox(height: 10),
            const Text(
              'Every story One app',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: XcomixTheme.dimText,
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                letterSpacing: 1.2,
              ),
            ),
            const SizedBox(height: 28),
            SizedBox(
              width: 28,
              height: 28,
              child: CircularProgressIndicator(
                color: XcomixTheme.modePrimary(adult),
                strokeWidth: 3,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
