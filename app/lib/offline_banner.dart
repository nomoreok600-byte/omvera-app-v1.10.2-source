import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'screens/downloads.dart';
import 'store.dart';
import 'theme.dart';

/// Persistent offline banner (v1.3.2): shown at the top of the app shell
/// and the main pushed screens whenever the device is offline — never a
/// one-off toast, and never a silent empty screen.
///
/// - "Retry" re-checks connectivity; when the device is back online it
///   asks the host screen to reload via [onRetry] (the shell bumps its
///   tab key, which rebuilds the current screen from scratch).
/// - "Downloads" opens the downloads screen so the user can keep
///   reading what is already on the device.
///
/// Returns an empty box when online, so callers can always include it.
class OfflineBanner extends StatelessWidget {
  final VoidCallback? onRetry;

  const OfflineBanner({super.key, this.onRetry});

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AppStore>();
    if (!store.offline) return const SizedBox.shrink();
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
      decoration: BoxDecoration(
        color: const Color(0xFF241C10),
        border: Border(
          bottom: BorderSide(color: Color(0xFFE3B341).withOpacity(0.35)),
        ),
      ),
      child: Row(
        children: [
          const Icon(Icons.wifi_off, size: 20, color: Color(0xFFE3B341)),
          const SizedBox(width: 10),
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  "You're offline",
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                SizedBox(height: 1),
                Text(
                  'Downloaded titles still work.',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: XcomixTheme.dimText,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          TextButton(
            onPressed: () async {
              final online = await store.checkConnectivity();
              if (!context.mounted) return;
              if (online) {
                onRetry?.call();
              } else {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('Still offline — check your connection.'),
                    duration: Duration(seconds: 2),
                  ),
                );
              }
            },
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              minimumSize: const Size(0, 36),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text(
              'Retry',
              style: TextStyle(
                color: Color(0xFFE3B341),
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          TextButton.icon(
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute(
                    builder: (_) =>
                        const DownloadsScreen(showOfflineBanner: true)),
              );
            },
            icon: const Icon(Icons.download_outlined,
                size: 18, color: Color(0xFFE3B341)),
            label: const Text(
              'Downloads',
              style: TextStyle(
                color: Color(0xFFE3B341),
                fontWeight: FontWeight.w800,
              ),
            ),
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              minimumSize: const Size(0, 36),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
          ),
        ],
      ),
    );
  }
}
