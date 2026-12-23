// ABSOLUTE RULE (v1.3.2): the user must never learn which site a
// title, chapter, or cover came from — not in errors, empty states,
// SnackBars, or loading states. userFacingError() strips any error
// that names a URL, hostname, domain, or source; these tests lock
// that rule in so a future change cannot leak a source name again.
import 'package:flutter_test/flutter_test.dart';
import 'package:xcomix/fx.dart';

void main() {
  test('catalog errors with source URLs are suppressed', () {
    expect(
      userFacingError(
          'HttpException: HTTP 403 for https://hentaidb.xyz/comics/x'),
      isNull,
    );
    expect(
      userFacingError('HTTP 403 for https://www.manganato.gg/manga/x'),
      isNull,
    );
    expect(
      userFacingError(
          'HttpException: HTTP 404 for https://nhentai.to/g/692654/'),
      isNull,
    );
  });

  test('hostnames and source names are suppressed', () {
    expect(
      userFacingError('Failed host lookup: www.mangakatana.com'),
      isNull,
    );
    expect(
      userFacingError('SocketException: Failed host lookup: hentaifox.com'),
      isNull,
    );
    expect(userFacingError('MangaKatana is down'), isNull);
    expect(userFacingError('Failed to load from ManhwaBuddy'), isNull);
  });

  test('clean errors pass through unchanged', () {
    expect(userFacingError('Invalid credentials'), 'Invalid credentials');
    expect(userFacingError('Network error'), 'Network error');
    expect(userFacingError('Something went wrong'), 'Something went wrong');
  });

  test('empty errors become null', () {
    expect(userFacingError(''), isNull);
    expect(userFacingError('   '), isNull);
  });
}
