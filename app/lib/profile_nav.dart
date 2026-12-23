import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'screens/user_profile.dart';
import 'screens/you.dart';
import 'store.dart';
import 'theme.dart';

/// Usernames that are not real, viewable profiles. Tapping one opens
/// nothing: there is no profile to show for a deleted or unknown user.
const _unprofiledUsernames = {'', 'deleted-user', 'unknown'};

/// Opens the public profile for [username] from any screen.
///
/// Tapping your own identity does NOT open a stranger profile with
/// Follow/Message buttons for yourself: it opens your own profile
/// (the You tab's [YouScreen], pushed as its own page with a back
/// button, because the bottom-nav tab index lives in MainShell's
/// private state and cannot be switched from a pushed screen).
/// Tapping a deleted/unknown user does nothing.
void openUserProfile(BuildContext context, String username) {
  final name = username.trim();
  if (_unprofiledUsernames.contains(name)) return;
  final me = '${context.read<AppStore>().user?['username'] ?? ''}'.trim();
  if (me.isNotEmpty && name.toLowerCase() == me.toLowerCase()) {
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const _OwnProfilePage()),
    );
    return;
  }
  Navigator.of(context).push(
    MaterialPageRoute(
      builder: (_) => UserProfileScreen(username: name),
    ),
  );
}

/// Own profile as a pushed page: the You tab's content with an AppBar
/// (and back button) so it works from any screen, including screens
/// pushed above MainShell where the tab bar is not reachable.
class _OwnProfilePage extends StatelessWidget {
  const _OwnProfilePage();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: XcomixTheme.background,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        iconTheme: const IconThemeData(color: XcomixTheme.cyan),
        title: const Text('Your profile', style: XcomixTheme.titleMedium),
      ),
      body: const YouScreen(),
    );
  }
}
