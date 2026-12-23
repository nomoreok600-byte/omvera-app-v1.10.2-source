// The ONE 18+ confirm dialog (v1.7.5).
//
// Before v1.7.5 there were TWO different 18+ confirms: the mode-switch
// dialogs (MainShell app-bar pill + Home switch) used a small title,
// a long warning and a glowing crimson NeonButton, while the profile
// (You) and Settings switches used a plain AlertDialog with a bigger
// title, short text and a theme FilledButton — so the same action
// looked different depending on where it was tapped, and the
// mode-switch one looked off. The user reported exactly that
// (2026-12-03 ~04:33). This is now the single dialog for EVERY switch
// to adult mode, matching the profile one's design (the better one):
// same title, same text, same buttons, same styling.
//
// Entry points (all call [showAdultConfirmDialog] and switch only on
// true): MainShell app-bar pill, Home Safe/18+ switch, You Content
// mode switch, Settings Content mode switch — and the detail/reader
// "Turn on 18+ mode" buttons, which used to flip to adult with NO
// confirm at all (an age-gate bypass; now gated like the rest).
// Switching back to safe never asks. No explicit backgroundColor: the
// dialogTheme supplies the mode-aware panel (identical to the old
// explicit panel in safe mode, correct if the dialog ever shows in
// adult mode).
import 'package:flutter/material.dart';

import 'theme.dart';

/// Ask "are you 18+" before switching to adult mode. Returns true
/// only when the user taps "I'm 18+"; Cancel and barrier-dismiss both
/// return false (showDialog returns null on dismiss).
Future<bool> showAdultConfirmDialog(BuildContext context) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
      ),
      title: const Text('Enable 18+ content?',
          style: TextStyle(color: XcomixTheme.text)),
      content: const Text(
          'This will show adult titles. Please confirm you are 18 or older.',
          style: TextStyle(color: XcomixTheme.dimText)),
      actions: [
        TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel')),
        FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text("I'm 18+")),
      ],
    ),
  );
  return ok ?? false;
}
