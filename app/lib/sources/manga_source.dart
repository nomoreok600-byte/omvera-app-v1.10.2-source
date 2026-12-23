// Mihon-style source contract, built-in (no extension system).
//
// Port of the pattern in Mihon's `source-api` module (see
// ~/workspace/mihon-study/ARCHITECTURE.md §1, §5.2): the `Source`
// interface shape, the `HttpSource` base-class pattern, the
// `SManga` / `SChapter` / `Page` / `MangasPage` / `Filter` models,
// and the `SourceManager` registry idea — reimplemented in Dart.
// Nothing here is copied verbatim from Mihon (Kotlin -> Dart is a
// pattern port); the interface shape is Apache-2.0-licensed, and no
// Mihon code is reproduced.
//
// What changes in v1.6.0: Katana is the first source on this
// contract. The other 7 sources still implement `SourceClient`
// directly and are untouched; they join the contract one by one in
// later versions, and the registry (`lib/sources/registry.dart`)
// already accepts both shapes.
//
// Identity: a source keeps its existing string `key` ('katana', …)
// because library/history rows key on `source--slug` — the key NEVER
// changes. The numeric `id` is the Mihon stable ID (first 64 bits
// of MD5("name/lang/versionId"), sign bit cleared) and is added for
// parity / future-proofing, not as a replacement.
import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../models.dart';
import 'common.dart';

/// Stable numeric source ID, Mihon's `HttpSource.generateId()` rule:
/// first 64 bits of MD5("$name/$lang/$versionId"), sign bit cleared,
/// so the ID is always a positive 63-bit int. The name is lowercased
/// first, exactly as Mihon does — so a display-name capitalisation
/// change does not orphan library rows.
int mangaSourceId(String name, String lang, int versionId) {
  final digest =
      md5.convert(utf8.encode('${name.toLowerCase()}/$lang/$versionId'));
  var id = 0;
  for (var i = 0; i < 8; i++) {
    id = (id << 8) | digest.bytes[i];
  }
  return id & 0x7FFFFFFFFFFFFFFF;
}

// ---------------------------------------------------------------------------
// Filters — Mihon's `Filter` sealed class, as Dart data classes.
// The app renders these generically one day; today the browse filter
// sheet is still hardcoded (browse.dart) and `getFilterList()` is
// the source's declaration of what it supports. `TriState` is
// exactly XCOMIX's include/exclude genre filter.
// ---------------------------------------------------------------------------

enum SourceFilterKind {
  header,
  separator,
  select,
  text,
  checkbox,
  triState,
  group,
  sort,
}

abstract class SourceFilter {
  String get name;
  SourceFilterKind get kind;
}

class FilterHeader implements SourceFilter {
  @override
  final String name;
  const FilterHeader(this.name);
  @override
  SourceFilterKind get kind => SourceFilterKind.header;
}

class FilterSeparator implements SourceFilter {
  const FilterSeparator();
  @override
  String get name => '';
  @override
  SourceFilterKind get kind => SourceFilterKind.separator;
}

class FilterSelect<T> implements SourceFilter {
  @override
  final String name;
  final List<T> values;
  int selectedIndex;
  FilterSelect(this.name, this.values, [this.selectedIndex = 0]);
  T get selected => values[selectedIndex];
  @override
  SourceFilterKind get kind => SourceFilterKind.select;
}

class FilterText implements SourceFilter {
  @override
  final String name;
  String value;
  FilterText(this.name, [this.value = '']);
  @override
  SourceFilterKind get kind => SourceFilterKind.text;
}

class FilterCheckBox implements SourceFilter {
  @override
  final String name;
  bool checked;
  FilterCheckBox(this.name, [this.checked = false]);
  @override
  SourceFilterKind get kind => SourceFilterKind.checkbox;
}

/// Mihon TriState: 0 = ignore, 1 = include, 2 = exclude.
class FilterTriState implements SourceFilter {
  static const ignore = 0;
  static const include = 1;
  static const exclude = 2;
  @override
  final String name;
  int state;
  FilterTriState(this.name, [this.state = ignore]);
  @override
  SourceFilterKind get kind => SourceFilterKind.triState;
}

class FilterGroup implements SourceFilter {
  @override
  final String name;
  final List<SourceFilter> filters;
  const FilterGroup(this.name, this.filters);
  @override
  SourceFilterKind get kind => SourceFilterKind.group;
}

class FilterSort implements SourceFilter {
  @override
  final String name;
  final List<String> values;
  int selectedIndex;
  bool ascending;
  FilterSort(this.name, this.values,
      [this.selectedIndex = 0, this.ascending = true]);
  @override
  SourceFilterKind get kind => SourceFilterKind.sort;
}

// ---------------------------------------------------------------------------
// Models — Mihon's MangasPage / SMangaUpdate / Page.
// ---------------------------------------------------------------------------

/// One listing page: the items plus whether a next page exists.
/// Scraped sites expose no total counts, so pagination is "there is
/// a next page", never a total — exactly how `browsePage` already
/// works (`hasMore`).
class MangasPage {
  final List<ListItem> items;
  final bool hasNextPage;
  const MangasPage({required this.items, required this.hasNextPage});
}

/// The two halves of `getMangaUpdate`: `detail` is present only
/// when `fetchDetails` was true, `chapters` is populated only when
/// `fetchChapters` was true. A source whose detail page carries both
/// halves in one fetch (Katana) still honours the flags — it fetches
/// once and returns only the half that was asked for.
class MangaUpdate {
  final MangaDetail? detail;
  final List<Chapter> chapters;
  const MangaUpdate({this.detail, this.chapters = const []});
}

/// Load state of one reader page, mirroring Mihon's `Page` state
/// machine (Queue / LoadPage / DownloadImage / Ready / Error).
enum PageLoadState { queue, loadPage, downloadImage, ready, error }

/// One chapter page. `url` is the page's own URL — for image
/// chapters this is the chapter URL, and `imageUrl` is the resolved
/// image (null until resolved lazily via `getImageUrl`).
class Page {
  final int index;
  final String url;
  final String? imageUrl;
  final PageLoadState state;
  final double progress;
  const Page({
    required this.index,
    required this.url,
    this.imageUrl,
    this.state = PageLoadState.queue,
    this.progress = 0,
  });

  Page copyWith({
    int? index,
    String? url,
    String? imageUrl,
    PageLoadState? state,
    double? progress,
  }) =>
      Page(
        index: index ?? this.index,
        url: url ?? this.url,
        imageUrl: imageUrl ?? this.imageUrl,
        state: state ?? this.state,
        progress: progress ?? this.progress,
      );
}

// ---------------------------------------------------------------------------
// The contract — Mihon's `Source` + `HttpSource`, in Dart.
// ---------------------------------------------------------------------------

/// A manga source on the Mihon contract. Extends `SourceClient`
/// (the existing XCOMIX interface) so a ported source still plugs
/// into `CatalogService` unchanged; the new members are the Mihon
/// additions. `name` is internal only — no source/site name ever
/// reaches the UI (absolute rule); it exists for the stable ID and
/// for logs/admin.
abstract class MangaSource extends SourceClient {
  /// Stable numeric ID (see [mangaSourceId]). Never reuse an ID for
  /// a different site, and never change one without a migration —
  /// library rows key on the source.
  int get id;

  /// Internal display name, e.g. 'MangaKatana'. Never user-facing.
  String get name;

  /// ISO 639-1 language code, e.g. 'en'.
  String get lang;

  /// Site root, no trailing slash. Same value as `origin`.
  String get baseUrl;

  /// Bump when the site changes so much that old URLs are
  /// incompatible; the source is then treated as a new source
  /// (new ID), which is how Mihon migrates library entries.
  int get versionId;

  /// Per-source request headers (Mihon's `headersBuilder()`).
  Map<String, String> get headers;

  bool get supportsLatest;

  /// The filters this source supports (Mihon's `getFilterList()`).
  /// The app renders these generically one day; the browse filter
  /// sheet stays hardcoded until then.
  List<SourceFilter> getFilterList();

  Future<MangasPage> getPopularManga(int page);
  Future<MangasPage> getLatestUpdates(int page);
  Future<MangasPage> getSearchManga(
      int page, String query, List<SourceFilter> filters);

  /// Combined details + chapters fetch. Flags say which half is
  /// wanted; only return accurate data for the halves asked for.
  Future<MangaUpdate> getMangaUpdate(
    Manga manga,
    List<Chapter> chapters, {
    bool fetchDetails = true,
    bool fetchChapters = true,
  });

  /// Ordered pages for a chapter, with per-page load state.
  Future<List<Page>> getPageList(Chapter chapter);

  /// Lazily resolve a page's image URL when `Page.imageUrl` is null.
  Future<String> getImageUrl(Page page);
}

/// Base class for website sources (Mihon's `HttpSource`): the new
/// contract methods default to the existing `SourceClient` methods,
/// so porting a source means overriding only what changes. The
/// defaults keep behaviour identical for every source that does not
/// override them.
abstract class HttpMangaSource extends MangaSource {
  @override
  String get baseUrl => origin;

  @override
  Map<String, String> get headers => {'User-Agent': sourceUserAgent};

  @override
  bool get supportsLatest => true;

  @override
  List<SourceFilter> getFilterList() => const [];

  @override
  Future<MangasPage> getPopularManga(int page) async {
    // `popular()` has no paging (it reads the site's front page);
    // page 1 is the only real page.
    if (page != 1) return const MangasPage(items: [], hasNextPage: false);
    final items = await popular();
    return MangasPage(items: items, hasNextPage: items.isNotEmpty);
  }

  @override
  Future<MangasPage> getLatestUpdates(int page) async {
    final items = await latest(page: page);
    return MangasPage(items: items, hasNextPage: items.isNotEmpty);
  }

  @override
  Future<MangasPage> getSearchManga(
      int page, String query, List<SourceFilter> filters) async {
    final items = await search(query, page: page);
    return MangasPage(items: items, hasNextPage: items.isNotEmpty);
  }

  @override
  Future<MangaUpdate> getMangaUpdate(
    Manga manga,
    List<Chapter> chapters, {
    bool fetchDetails = true,
    bool fetchChapters = true,
  }) async {
    if (!fetchDetails && !fetchChapters) return const MangaUpdate();
    // Katana-style sources carry both halves on one detail page:
    // fetch once, return only the halves that were asked for.
    final d = await detail(manga.sourceUrl);
    return MangaUpdate(
      detail: fetchDetails ? d : null,
      chapters: fetchChapters ? d.chapters : const [],
    );
  }

  @override
  Future<List<Page>> getPageList(Chapter chapter) async {
    // Chapter image URLs are fully known at list time (no lazy
    // resolution step), so every page is already Ready. The chapter
    // URL doubles as the page URL, Mihon-style. The detail URL is
    // not available here — `chapterPages` falls back to the origin
    // as Referer, which is what listing fetches already use.
    final urls = await chapterPages(chapter.id, '');
    return [
      for (var i = 0; i < urls.length; i++)
        Page(
          index: i,
          url: chapter.id,
          imageUrl: urls[i],
          state: PageLoadState.ready,
        ),
    ];
  }

  /// Streaming page-list fetch (v1.7.1): like [chapterPages], but
  /// each resolved page is reported through [onPage] (1-based page
  /// number) AS IT RESOLVES, so the reader can open on page 1
  /// instead of blocking on the full list; [onComplete] fires once
  /// with the final ordered list. [alreadyKnown] maps page numbers
  /// to URLs resolved by an earlier attempt — a source that can
  /// resume skips re-fetching those pages and reports them through
  /// [onPage] without a fetch.
  ///
  /// Default: the whole list first, then replay [onPage] in order —
  /// correct for every source, streaming only where overridden
  /// (gallery sources, whose per-page fetches are the slow part).
  /// A source that overrides must still return the final ordered
  /// list and must call [onComplete] exactly once on success.
  ///
  /// Lives here, not on [SourceClient]: a concrete method on the
  /// abstract SourceClient would force every `implements
  /// SourceClient` test fake to implement it too. Plain
  /// SourceClients are handled by the catalog's fallback replay
  /// (see CatalogService._streamChapterPages).
  Future<List<String>> chapterPagesStreaming(
    String chapterUrl,
    String mangaUrl, {
    void Function(int page, String url)? onPage,
    void Function(List<String> urls)? onComplete,
    Map<int, String>? alreadyKnown,
  }) async {
    final urls = await chapterPages(chapterUrl, mangaUrl);
    for (var i = 0; i < urls.length; i++) {
      onPage?.call(i + 1, urls[i]);
    }
    onComplete?.call(urls);
    return urls;
  }

  @override
  Future<String> getImageUrl(Page page) async => page.imageUrl ?? '';
}
