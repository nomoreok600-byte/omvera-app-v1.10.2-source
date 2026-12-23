// Stub-backend verification for the v1.4.0 endpoints (feedback,
// app version, views, source health). Spins up a local HTTP server
// implementing the exact contract the backend worker is building to,
// and drives the real XcomixApi against it.
//
// Run with: flutter test test/stub_backend_test.dart
//   --dart-define=API_BASE=http://127.0.0.1:18099
// (Without the dart-define the test skips: the default API_BASE is
// the live site, whose endpoints may not exist yet.)
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xcomix/api.dart';

void main() {
  test('v1.4.0 endpoints against a local stub server', () async {
    if (apiBase != 'http://127.0.0.1:18099') {
      print('SKIP: run with --dart-define=API_BASE=http://127.0.0.1:18099');
      return;
    }
    final seen = <String, List<Map<String, dynamic>>>{};
    var versionBody = <String, dynamic>{
      'version_name': '1.4.1',
      'version_code': 9,
      'apk_url': 'https://example.invalid/xcomix-1.4.1.apk',
      'changelog': 'Fixes and improvements.',
      'mandatory': false,
    };
    final server = await HttpServer.bind('127.0.0.1', 18099);
    server.listen((req) async {
      final body = await utf8.decoder.bind(req).join();
      final json = body.isEmpty
          ? <String, dynamic>{}
          : jsonDecode(body) as Map<String, dynamic>;
      (seen[req.uri.path] ??= []).add(json);
      req.response.headers.contentType = ContentType.json;
      if (req.uri.path == '/api/feedback' && req.method == 'POST') {
        req.response.statusCode = 201;
        req.response.write(jsonEncode({'ok': true, 'id': 'fb-1'}));
      } else if (req.uri.path == '/api/app/version') {
        req.response.write(jsonEncode(versionBody));
      } else if (req.uri.path == '/api/views' && req.method == 'POST') {
        req.response.write(jsonEncode({
          'ok': true,
          'accepted': (json['events'] as List).length,
        }));
      } else if (req.uri.path == '/api/source-health' && req.method == 'POST') {
        req.response.write(jsonEncode({'ok': true}));
      } else {
        req.response.statusCode = 404;
        req.response.write(jsonEncode({'error': 'not found'}));
      }
      await req.response.close();
    });
    try {
      final api = XcomixApi(tokenProvider: () async => null);

      // Feedback as a guest (no token): install_id must be sent.
      final id = await api.submitFeedback(
        type: 'bug',
        title: 'Reader crashes on chapter 2',
        body: 'Opening chapter 2 shows a blank page every time.',
        installId: 'deadbeef0123456789abcdef01234567',
      );
      expect(id, 'fb-1');
      final fb = seen['/api/feedback']!.single;
      expect(fb['type'], 'bug');
      expect(fb['install_id'], 'deadbeef0123456789abcdef01234567');

      // Update check: published version newer than the app.
      final v = await api.fetchAppVersion();
      expect(v, isNotNull);
      expect(v!.versionName, '1.4.1');
      expect(v.versionCode, 9);
      expect(v.mandatory, isFalse);
      expect(v.apkUrl, contains('xcomix-1.4.1.apk'));

      // {version: null} → no prompt (null).
      versionBody = {'version': null};
      expect(await api.fetchAppVersion(), isNull);

      // View events batch with install_id.
      await api.postViewEvents([
        {'manga_key': 'katana--one-piece', 'event': 'detail', 'title': 'One Piece'},
        {'manga_key': 'katana--one-piece', 'chapter_key': 'ch-1', 'event': 'chapter'},
      ], installId: 'deadbeef0123456789abcdef01234567');
      final views = seen['/api/views']!.single;
      expect((views['events'] as List), hasLength(2));
      expect((views['events'] as List).first['install_id'],
          'deadbeef0123456789abcdef01234567');

      // Source health report.
      await api.reportSourceHealth('katana', 'down',
          installId: 'deadbeef0123456789abcdef01234567');
      final health = seen['/api/source-health']!.single;
      expect(health['source'], 'katana');
      expect(health['status'], 'down');
      expect(health['install_id'], 'deadbeef0123456789abcdef01234567');
    } finally {
      await server.close(force: true);
    }
  });
}
