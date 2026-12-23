// Static source registry — the built-in `SourceManager`
// (Mihon: `SourceManager` + `AndroidSourceManager`, see
// ~/workspace/mihon-study/ARCHITECTURE.md §3.2), without the
// extension mechanism: sources are plain classes constructed here,
// one line per source. Adding a source = adding one class + one
// line here. Updating a source = an app release — except for
// Katana's listings/search, which the Cloudflare Worker serves and
// which can be fixed by a Worker redeploy instead.
//
// The registry is the single place that knows the source set, the
// Safe/Adult partition, and the stable numeric IDs. `CatalogService`
// reads from here; screens never touch sources directly.
//
// Identity: `get` / `getOrStub` take the numeric Mihon-style ID
// (see `mangaSourceId`); `getByKey` takes the string key. The
// string key NEVER changes (library/history rows key on
// `source--slug`); the numeric ID is derived from the internal
// (name, lang, versionId) triple in `_identity` — a source that is
// ported onto the contract reports the same ID from its own
// getters, so the two paths agree by construction.
import '../models.dart';
import '../novels/novel_sources.dart';
import 'buddy.dart';
import 'common.dart';
import 'hentaidb.dart';
import 'hentaifox.dart';
import 'katana.dart';
import 'manga_source.dart';
import 'manganato.dart';
import 'mangatown.dart';
import 'manhuahot.dart';
import 'nhentai.dart';

class SourceRegistry {
  static final List<SourceClient> _safe = [
    KatanaSource(),
    ManganatoSource(),
    ManhuahotSource(),
    MangatownSource(),
  ];

  /// Novel sources (v1.9.0), reliability order. Novels are
  /// Safe-only — there is no novel adult list.
  static final List<SourceClient> _novel = novelSources();

  static final List<SourceClient> _adult = [
    NhentaiSource(),
    HentaifoxSource(),
    HentaidbSource(),
    BuddySource(),
  ];

  /// Internal (name, lang, versionId) per key. Names are internal
  /// only — no source/site name ever reaches the UI (absolute
  /// rule); they exist for the stable ID and for logs/admin.
  /// `versionId` is 1 for every source today; bump it (and only it)
  /// when a site changes so much that old URLs are incompatible —
  /// the source is then treated as a new source, Mihon-style.
  static const Map<String, (String name, String lang, int versionId)>
      _identity = {
    'katana': ('MangaKatana', 'en', 1),
    'manganato': ('Manganato', 'en', 1),
    'manhuahot': ('ManhuaHot', 'en', 1),
    'mangatown': ('MangaTown', 'en', 1),
    'nhentai-to': ('nhentai', 'en', 1),
    'hentaifox': ('HentaiFox', 'en', 1),
    'hentaidb': ('HentaiDB', 'en', 1),
    'buddy': ('ManhwaBuddy', 'en', 1),
    'fwn-net': ('FreeWebNovelNet', 'en', 1),
    'fwn-org': ('FreeWebNovelOrg', 'en', 1),
    'fwn-com': ('FreeWebNovelCom', 'en', 1),
    'novelfull': ('NovelFull', 'en', 1),
    'novelweb': ('NovelWeb', 'en', 1),
  };

  static List<SourceClient> get all => [..._safe, ..._adult, ..._novel];
  static List<SourceClient> get novelSourcesList => List.of(_novel);
  static List<SourceClient> get safeSources => List.of(_safe);
  static List<SourceClient> get adultSources => List.of(_adult);

  /// Stable numeric ID for a key (0 when the key is unknown).
  static int idForKey(String key) {
    final identity = _identity[key];
    if (identity == null) return 0;
    return mangaSourceId(identity.$1, identity.$2, identity.$3);
  }

  /// The source for a numeric ID, or null when no source has it.
  static SourceClient? get(int id) {
    if (id == 0) return null;
    for (final s in all) {
      if (idForKey(s.key) == id) return s;
    }
    return null;
  }

  /// The source for a numeric ID, or a stub when it is gone:
  /// library entries whose source was removed still resolve to a
  /// name instead of breaking (Mihon's `StubSource`). The stub
  /// throws a user-safe error on any network call.
  static SourceClient getOrStub(int id) => get(id) ?? StubMangaSource(id);

  static SourceClient? getByKey(String key) {
    for (final s in all) {
      if (s.key == key) return s;
    }
    return null;
  }

  /// Strict two-mode source set (moved here from CatalogService,
  /// behaviour unchanged). [adult] is the app mode; [adultOnly] is
  /// the Browse chooser's constraint inside adult mode and is null
  /// when no chooser constraint applies:
  /// - adultOnly == true  → ONLY the four adult sources.
  /// - adultOnly == false → ONLY the four safe sources, even in
  ///   adult app mode.
  /// - adultOnly == null  → the app mode decides ([adult]).
  static List<SourceClient> enabled({
    required bool adult,
    bool? adultOnly,
  }) {
    final effectiveAdult = adultOnly ?? adult;
    return effectiveAdult ? List.of(_adult) : List.of(_safe);
  }
}

/// Stub for a source that is gone (Mihon's `StubSource`): carries
/// the ID so library entries still resolve, but every network call
/// throws a user-safe error — no source name, no URL — instead of
/// crashing or fetching the wrong site.
class StubMangaSource extends HttpMangaSource {
  final int _id;

  StubMangaSource(this._id);

  @override
  int get id => _id;

  @override
  String get key => 'stub';

  @override
  String get name => 'Removed source';

  @override
  String get lang => 'en';

  @override
  String get origin => '';

  @override
  bool get isAdult => false;

  @override
  String get defaultType => 'Manga';

  @override
  int get versionId => 1;

  static Never _gone() =>
      throw StateError('This title is no longer available.');

  @override
  Future<List<ListItem>> latest({int page = 1}) async => _gone();

  @override
  Future<List<ListItem>> popular() async => _gone();

  @override
  Future<List<ListItem>> search(String q, {int page = 1}) async => _gone();

  @override
  Future<List<ListItem>> browseGenre(String genre, {int page = 1}) async =>
      _gone();

  @override
  Future<List<Genre>> genreList() async => _gone();

  @override
  Future<MangaDetail> detail(String detailUrl) async => _gone();

  @override
  Future<List<String>> chapterPages(
          String chapterUrl, String mangaUrl) async =>
      _gone();
}
