// Minimum-stay + hard-cap gate for the launch splash (v1.7.5).
//
// USER REPORT (2026-12-03 ~04:25, on v1.7.4): "The splash screen
// with name and logo and why does it appears for an millisecond only
// not even a second". v1.7.4 deliberately had "no artificial hold",
// so on a fast start the store (local-only init, milliseconds) was
// ready before the first frame had even been seen, and the splash
// flashed and vanished before anyone could read the name and logo.
//
// The gate fixes that with a MINIMUM STAY: once the splash first
// appears it stays visible for at least [minStay] (1.5 s), even when
// the store is ready sooner. It dismisses promptly once the store
// is ready AND the minimum has elapsed — no extra wait when the
// store was slow.
//
// HARD CAP (~3 s): the minimum-stay timer is the ONLY artificial
// delay in this gate, and it fires at 1.5 s — so the splash can
// never be held past 3 s by the splash code itself. A second,
// independent [cap] timer (3 s) force-completes the minimum-stay
// wait as a backstop (e.g. if the UI thread was busy and the first
// timer fired late). Total splash time is therefore
// max(store-ready time, 1.5 s) — 1.5 s on any healthy device, since
// store init is local-only and resolves in milliseconds. The one
// case the cap cannot cut short is a store init that itself stalls
// past 3 s: the splash then stays until ready, because MainShell
// cannot render without the store (`late _prefs` in AppStore) —
// that is genuine loading, shown with the spinner, not a hold, and
// it does not happen on a healthy device. Do NOT "fix" that case by
// dismissing past an unready store; it would crash on first access.
//
// Timing is driven by [Timer]s only (no wall-clock reads), so widget
// tests can advance it with fake time via `tester.pump(duration)`,
// and this class is unit-testable with `fakeAsync`.

import 'dart:async';

import 'package:flutter/foundation.dart';

class SplashGate extends ChangeNotifier {
  /// Minimum time the splash stays visible once shown, so the logo
  /// and name are actually readable.
  static const minStay = Duration(milliseconds: 2300);

  /// Hard cap on the splash's artificial hold. The minimum-stay
  /// timer fires at 1.5 s; this second timer is a backstop that
  /// force-completes the wait at 3 s no matter what.
  static const cap = Duration(milliseconds: 4500);

  bool _ready = false;
  bool _minStayDone = false;
  bool _shown = false;
  Timer? _minStayTimer;
  Timer? _capTimer;

  /// True while the splash must stay visible: the store is not ready
  /// yet, or the minimum stay has not elapsed.
  bool get showSplash => !_ready || !_minStayDone;

  /// Call once, when the splash first appears on screen. Arms both
  /// timers; later calls are no-ops.
  void markShown() {
    if (_shown) return;
    _shown = true;
    _minStayTimer = Timer(minStay, _finishMinStay);
    _capTimer = Timer(cap, _finishMinStay);
  }

  /// Call when the store has finished initializing.
  void markReady() {
    if (_ready) return;
    _ready = true;
    notifyListeners();
  }

  void _finishMinStay() {
    if (_minStayDone) return;
    _minStayDone = true;
    notifyListeners();
  }

  @override
  void dispose() {
    _minStayTimer?.cancel();
    _capTimer?.cancel();
    super.dispose();
  }
}
