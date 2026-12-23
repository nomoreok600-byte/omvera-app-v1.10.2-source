// Double-back-to-exit (v1.7.4).
//
// USER REPORT (2026-12-03 ~01:30): "app close in single back CLIK".
// A single back press on the root screen must NOT close the app: the
// first press shows a hint and stays in the app, the second press
// within [window] exits. Pushed routes (detail, reader, search,
// notifications) pop normally — this widget only guards the root
// route it wraps, so it belongs around the MainShell scaffold and
// nowhere else.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class DoubleBackToExit extends StatefulWidget {
  const DoubleBackToExit({
    super.key,
    required this.child,
    this.window = const Duration(seconds: 2),
    this.hintText = 'Press back again to exit',
    @visibleForTesting this.onExit,
  });

  final Widget child;

  /// How soon the second press must follow the first to exit.
  final Duration window;

  /// Hint shown on the first press.
  final String hintText;

  /// Test hook: called instead of [SystemNavigator.pop] when the
  /// second press lands inside the window. Production leaves it null.
  final VoidCallback? onExit;

  @override
  State<DoubleBackToExit> createState() => _DoubleBackToExitState();
}

class _DoubleBackToExitState extends State<DoubleBackToExit> {
  DateTime? _lastBackPress;

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        final now = DateTime.now();
        if (_lastBackPress != null &&
            now.difference(_lastBackPress!) < widget.window) {
          if (widget.onExit != null) {
            widget.onExit!();
          } else {
            SystemNavigator.pop();
          }
          return;
        }
        _lastBackPress = now;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(widget.hintText),
            duration: widget.window,
          ),
        );
      },
      child: widget.child,
    );
  }
}
