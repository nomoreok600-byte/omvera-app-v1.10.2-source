// Aniyomi Anime Extensions, Repositories, and Direct Source Catalog Browser.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../fx.dart';
import '../theme.dart';
import 'anime_api.dart';
import 'anime_detail.dart';
import 'anime_extensions.dart';
import 'anime_source.dart';
import 'anime_sources.dart';
import 'anime_widgets.dart';

class AnimeExtensionsScreen extends StatefulWidget {
  const AnimeExtensionsScreen({super.key});

  @override
  State<AnimeExtensionsScreen> createState() => _AnimeExtensionsScreenState();
}

class _AnimeExtensionsScreenState extends State<AnimeExtensionsScreen> {
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';
  bool _builtInOnly = false;
  bool _dubOnly = false;
  bool _hindiOnly = false;
  bool _benchmarking = false;

  Future<void> _runBenchmark() async {
    if (_benchmarking) return;
    setState(() => _benchmarking = true);
    try {
      await AnimeApi.instance.benchmarkSources();
    } catch (_) {
      // Ignore individual benchmark errors; stats track failures.
    }
    if (!mounted) return;
    setState(() => _benchmarking = false);
  }

  @override
  void initState() {
    super.initState();
    unawaited(_init());
  }

  Future<void> _init() async {
    final mgr = AnimeExtensionManager.instance;
    await mgr.ensureLoaded();
    if (mgr.allPackages.isEmpty) {
      unawaited(mgr.refreshRepos());
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _showAddRepoDialog() async {
    final ctrl = TextEditingController();
    final submitted = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: XcomixTheme.panel,
        title: const Text('Add Aniyomi Extension Repo'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: 'https://raw.githubusercontent.com/.../index.min.json',
            labelText: 'Repository URL',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
            style: FilledButton.styleFrom(
              backgroundColor: XcomixTheme.violet,
              foregroundColor: const Color(0xFF0B0D1A),
            ),
            child: const Text('Add'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (submitted == null || submitted.isEmpty || !mounted) return;
    final ok = await AnimeExtensionManager.instance.addRepo(submitted);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? 'Repository added and synced.'
              : 'Added repo URL (check connection or URL format).',
        ),
      ),
    );
  }

  Future<void> _exportCustomSources() async {
    final mgr = AnimeExtensionManager.instance;
    if (mgr.customSources.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No custom anime sources to export yet.')),
      );
      return;
    }
    await Clipboard.setData(ClipboardData(text: mgr.exportCustomSourcesJson()));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Copied ${mgr.customSources.length} custom option(s) JSON to clipboard.',
        ),
      ),
    );
  }

  Future<void> _showImportCustomSourcesDialog() async {
    final ctrl = TextEditingController();
    final submitted = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: XcomixTheme.panel,
        title: const Text('Import custom options'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Paste a JSON array/object or an https:// URL returning JSON:',
                style: TextStyle(color: XcomixTheme.dimText, fontSize: 12.5),
              ),
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Colors.black26,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: XcomixTheme.glassBorder),
                ),
                child: const Text(
                  '[{"name":"My Option","baseUrl":"https://example.com","searchUrl":"https://example.com/search?q={query}","lang":"en"}]',
                  style: TextStyle(
                    color: XcomixTheme.violet,
                    fontSize: 10.5,
                    fontFamily: 'monospace',
                  ),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: ctrl,
                maxLines: 5,
                minLines: 2,
                autofocus: true,
                decoration: const InputDecoration(
                  hintText: 'https://example.com/sources.json or [{...}]',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
            style: FilledButton.styleFrom(
              backgroundColor: XcomixTheme.violet,
              foregroundColor: const Color(0xFF0B0D1A),
            ),
            child: const Text('Import'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (submitted == null || submitted.isEmpty || !mounted) return;
    final mgr = AnimeExtensionManager.instance;
    var count = 0;
    try {
      final isUrl = submitted.startsWith('http://') ||
          submitted.startsWith('https://');
      count = isUrl
          ? await mgr.importCustomSourcesFromUrl(submitted)
          : await mgr.importCustomSourcesJson(submitted);
    } catch (_) {
      count = 0;
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          count > 0
              ? 'Imported $count custom source(s).'
              : 'No valid HTTP source entries found.',
        ),
      ),
    );
  }

  Future<void> _showCustomSourceSheet({CustomAnimeSource? existing}) async {
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final baseCtrl = TextEditingController(text: existing?.baseUrl ?? '');
    final searchCtrl =
        TextEditingController(text: existing?.searchUrlTemplate ?? '');
    final popularCtrl = TextEditingController(text: existing?.popularUrl ?? '');
    final langCtrl = TextEditingController(text: existing?.lang ?? 'en');
    String? error;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: XcomixTheme.background2,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) => SafeArea(
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              18,
              18,
              18,
              MediaQuery.of(ctx).viewInsets.bottom + 18,
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    existing == null
                        ? 'Add custom option'
                        : 'Edit custom option',
                    style: XcomixTheme.titleMedium,
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    'Opens inside the built-in browser. Use {query} in Search URL.',
                    style: TextStyle(color: XcomixTheme.dimText, fontSize: 11.5),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: nameCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Name',
                      hintText: 'e.g. My Anime Site',
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: baseCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Base / Home URL',
                      hintText: 'https://example.com',
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: searchCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Search URL Template (optional)',
                      hintText: 'https://example.com/search?q={query}',
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: popularCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Popular / Start URL (optional)',
                      hintText: 'https://example.com/popular',
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: langCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Language Code',
                      hintText: 'en',
                    ),
                  ),
                  if (error != null) ...[
                    const SizedBox(height: 4),
                    Text(
                      error!,
                      style: const TextStyle(
                        color: Color(0xFFE93A5E),
                        fontSize: 12,
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      icon: const Icon(Icons.save_rounded, size: 18),
                      label: Text(
                        existing == null ? 'Add option' : 'Save Changes',
                      ),
                      style: FilledButton.styleFrom(
                        backgroundColor: XcomixTheme.violet,
                        foregroundColor: const Color(0xFF0B0D1A),
                      ),
                      onPressed: () async {
                        final name = nameCtrl.text.trim();
                        final baseUrl = baseCtrl.text.trim();
                        final searchUrl = searchCtrl.text.trim();
                        final popularUrl = popularCtrl.text.trim();
                        final lang = langCtrl.text.trim().isEmpty
                            ? 'en'
                            : langCtrl.text.trim();
                        if (name.isEmpty) {
                          setSheetState(() => error = 'Enter a source name.');
                          return;
                        }
                        if (!isValidAnimeHttpUrlTemplate(baseUrl)) {
                          setSheetState(() => error =
                              'Base URL must start with http:// or https://');
                          return;
                        }
                        if (searchUrl.isNotEmpty &&
                            !isValidAnimeHttpUrlTemplate(searchUrl)) {
                          setSheetState(() => error =
                              'Search URL must start with http:// or https://');
                          return;
                        }
                        if (popularUrl.isNotEmpty &&
                            !isValidAnimeHttpUrlTemplate(popularUrl)) {
                          setSheetState(() => error =
                              'Popular URL must start with http:// or https://');
                          return;
                        }
                        final src = CustomAnimeSource(
                          id: existing?.id ??
                              CustomAnimeSource.generateId(name),
                          name: name,
                          baseUrl: baseUrl,
                          searchUrlTemplate: searchUrl,
                          popularUrl: popularUrl,
                          lang: lang,
                        );
                        final mgr = AnimeExtensionManager.instance;
                        final ok = existing == null
                            ? await mgr.addCustomSource(src)
                            : await mgr.updateCustomSource(src);
                        if (!ok) {
                          setSheetState(
                              () => error = 'Could not save custom source.');
                          return;
                        }
                        if (ctx.mounted) Navigator.of(ctx).pop();
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    nameCtrl.dispose();
    baseCtrl.dispose();
    searchCtrl.dispose();
    popularCtrl.dispose();
    langCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final mgr = AnimeExtensionManager.instance;
    final sources = AnimeSourceRegistry.instance.allSources;
    return Scaffold(
      backgroundColor: XcomixTheme.background,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        title: const Text('Anime extensions'),
        actions: [
          IconButton(
            tooltip: 'Add custom option',
            icon: const Icon(Icons.add_rounded),
            onPressed: () => _showCustomSourceSheet(),
          ),
          IconButton(
            tooltip: 'Export Custom JSON',
            icon: const Icon(Icons.copy_all_rounded),
            onPressed: _exportCustomSources,
          ),
          IconButton(
            tooltip: 'Add Repository',
            icon: const Icon(Icons.add_link),
            onPressed: _showAddRepoDialog,
          ),
          ListenableBuilder(
            listenable: mgr,
            builder: (_, __) => IconButton(
              tooltip: 'Sync Repositories',
              icon: mgr.isRefreshing
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.refresh),
              onPressed: mgr.isRefreshing
                  ? null
                  : () => mgr.refreshRepos(force: true),
            ),
          ),
        ],
      ),
      body: AuroraBackground(
        child: ListenableBuilder(
          listenable: Listenable.merge([mgr, AnimeApi.instance.performance]),
          builder: (context, _) {
            final packages = mgr.filterPackages(
              query: _query,
              includeNsfw: false,
              builtInOnly: _builtInOnly,
            );
            final enabledCount =
                sources.where((s) => mgr.isSourceEnabled(s.id)).length;
            final visibleSources = _hindiOnly
                ? sources.where((s) => s.supportsHindi).toList()
                : _dubOnly
                    ? sources.where((s) => s.supportsDub).toList()
                    : sources;
            return ListView(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 36),
              children: [
                Row(
                  children: [
                    Expanded(
                      child: _sectionHeading(
                          'BUILT-IN SOURCES ($enabledCount/${sources.length})'),
                    ),
                    TextButton.icon(
                      onPressed: _benchmarking ? null : _runBenchmark,
                      icon: _benchmarking
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: XcomixTheme.violet,
                              ),
                            )
                          : const Icon(Icons.speed_rounded, size: 16),
                      label: Text(_benchmarking ? 'Racing...' : 'Ping All'),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  children: [
                    FilterChip(
                      label: const Text('All'),
                      selected: !_dubOnly && !_hindiOnly,
                      onSelected: (_) => setState(() {
                        _dubOnly = false;
                        _hindiOnly = false;
                      }),
                    ),
                    FilterChip(
                      label: const Text('SUB & DUB'),
                      selected: _dubOnly,
                      onSelected: (v) => setState(() {
                        _dubOnly = v;
                        if (v) _hindiOnly = false;
                      }),
                    ),
                    FilterChip(
                      label: const Text('HINDI DUB'),
                      selected: _hindiOnly,
                      onSelected: (v) => setState(() {
                        _hindiOnly = v;
                        if (v) _dubOnly = false;
                      }),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                ...visibleSources.map((src) => _sourceCard(src, mgr)),
                const SizedBox(height: 22),
                () {
                  final customVisible = mgr.customSources;
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: _sectionHeading(
                                'CUSTOM SOURCES (${customVisible.length})'),
                          ),
                          TextButton.icon(
                            onPressed: _showImportCustomSourcesDialog,
                            icon: const Icon(Icons.file_download_outlined,
                                size: 16),
                            label: const Text('Import'),
                          ),
                          TextButton.icon(
                            onPressed: () => _showCustomSourceSheet(),
                            icon: const Icon(Icons.add_rounded, size: 16),
                            label: const Text('Add'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      if (customVisible.isEmpty)
                        Container(
                          margin: const EdgeInsets.only(bottom: 6),
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: Colors.white.withOpacity(0.03),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: XcomixTheme.glassBorder),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                'No custom sources added yet.',
                                style: TextStyle(
                                  color: XcomixTheme.text,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 13.5,
                                ),
                              ),
                              const SizedBox(height: 4),
                              const Text(
                                'Add any HTTP URL with an optional {query} search template or import JSON.',
                                style: TextStyle(
                                  color: XcomixTheme.dimText,
                                  fontSize: 12,
                                ),
                              ),
                              const SizedBox(height: 10),
                              Wrap(
                                spacing: 8,
                                children: [
                                  FilledButton.icon(
                                    onPressed: () => _showCustomSourceSheet(),
                                    icon: const Icon(Icons.add_rounded,
                                        size: 16),
                                    label: const Text('Add option'),
                                    style: FilledButton.styleFrom(
                                      backgroundColor: XcomixTheme.violet,
                                      foregroundColor: const Color(0xFF0B0D1A),
                                    ),
                                  ),
                                  OutlinedButton.icon(
                                    onPressed: _showImportCustomSourcesDialog,
                                    icon: const Icon(
                                        Icons.file_download_outlined,
                                        size: 16),
                                    label: const Text('Import JSON/URL'),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        )
                      else
                        ...customVisible.map((cs) => _customSourceCard(cs, mgr)),
                    ],
                  );
                }(),
                const SizedBox(height: 22),
                Row(
                  children: [
                    Expanded(
                      child: _sectionHeading(
                          'CONFIGURED REPOSITORIES (${mgr.repos.length})'),
                    ),
                    TextButton.icon(
                      onPressed: _showAddRepoDialog,
                      icon: const Icon(Icons.add, size: 16),
                      label: const Text('Add Repo'),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                for (final repo in mgr.repos) _repoCard(repo, mgr),
                if (mgr.lastError != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    mgr.lastError!,
                    style: const TextStyle(color: Color(0xFFE3B341), fontSize: 12),
                  ),
                ],
                const SizedBox(height: 22),
                _sectionHeading('EXTENSION REPO CATALOG (${packages.length})'),
                const SizedBox(height: 8),
                TextField(
                  controller: _searchCtrl,
                  onChanged: (v) => setState(() => _query = v),
                  decoration: InputDecoration(
                    hintText: 'Search extensions from index.min.json...',
                    prefixIcon: const Icon(Icons.search, size: 18),
                    suffixIcon: _query.isNotEmpty
                        ? IconButton(
                            icon: const Icon(Icons.clear, size: 18),
                            onPressed: () {
                              _searchCtrl.clear();
                              setState(() => _query = '');
                            },
                          )
                        : null,
                    filled: true,
                    fillColor: Colors.white.withOpacity(0.05),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(color: XcomixTheme.glassBorder),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  children: [
                    FilterChip(
                      label: const Text('On-Device Ready'),
                      selected: _builtInOnly,
                      onSelected: (v) => setState(() => _builtInOnly = v),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                if (mgr.isRefreshing && packages.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 28),
                    child: Center(child: CircularProgressIndicator()),
                  )
                else if (packages.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 20),
                    child: Center(
                      child: OutlinedButton.icon(
                        onPressed: () => mgr.refreshRepos(force: true),
                        icon: const Icon(Icons.download_outlined, size: 18),
                        label: const Text('Load Repository Extensions'),
                      ),
                    ),
                  )
                else
                  ...packages.take(80).map((pkg) => _repoPackageTile(pkg)),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _sectionHeading(String text) => Text(
        text,
        style: const TextStyle(
          color: XcomixTheme.dimText,
          fontSize: 11.5,
          fontWeight: FontWeight.w800,
          letterSpacing: 1.0,
        ),
      );

  Widget _sourceCard(AnimeHttpSource src, AnimeExtensionManager mgr) {
    final enabled = mgr.isSourceEnabled(src.id);
    final isPrimary = mgr.primarySourceId == src.id;
    final stats = AnimeApi.instance.performance.statsFor(src.id);
    final int? latencyMs = stats.lastPingMs ??
        (stats.emaLatencyMs > 0 ? stats.emaLatencyMs : null);
    final isOffline = stats.lastPingOk == false ||
        (stats.successes == 0 && stats.failures > 0);
    final isBlocked = isOffline && stats.lastPingBlocked == true;
    final latencyLabel = isBlocked
        ? 'CF Check'
        : isOffline
            ? 'Offline'
            : latencyMs == null
                ? null
                : (latencyMs >= 1000
                    ? '${(latencyMs / 1000).toStringAsFixed(1)}s'
                    : '${latencyMs}ms');
    final latencyColor = isBlocked
        ? Color(0xFFD96C33)
        : isOffline
            ? Color(0xFFE93A5E)
            : (latencyMs != null && latencyMs < 800
                ? const Color(0xFF3FBF7F)
                : (latencyMs != null && latencyMs < 1800
                    ? Color(0xFFE3B341)
                    : XcomixTheme.violet));
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: XcomixTheme.panel.withOpacity(0.82),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: enabled
              ? XcomixTheme.violet.withOpacity(0.35)
              : XcomixTheme.glassBorder,
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: XcomixTheme.violet.withOpacity(0.12),
              borderRadius: BorderRadius.circular(10),
            ),
            child: const Icon(Icons.extension, color: XcomixTheme.violet, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        src.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: XcomixTheme.text,
                          fontWeight: FontWeight.w800,
                          fontSize: 15,
                        ),
                      ),
                    ),
                    if (isPrimary) ...[
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: XcomixTheme.violet.withOpacity(0.18),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: const Text(
                          'PRIMARY',
                          style: TextStyle(
                            color: XcomixTheme.violet,
                            fontSize: 9,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ),
                    ],
                    if (latencyLabel != null) ...[
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: latencyColor.withOpacity(0.14),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(
                              color: latencyColor.withOpacity(0.35), width: 0.7),
                        ),
                        child: Text(
                          latencyLabel,
                          style: TextStyle(
                            color: latencyColor,
                            fontSize: 9.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  '${src.lang.toUpperCase()} · ${src.supportsHindi ? 'Sub · Dub · Hindi' : (src.supportsDub ? 'Sub & Dub' : 'Sub')} · ${src.baseUrl}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: XcomixTheme.dimText,
                    fontSize: 11.5,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: isPrimary ? 'Clear Primary' : 'Set as primary',
            icon: Icon(
              isPrimary ? Icons.star : Icons.star_border,
              color: isPrimary ? XcomixTheme.violet : XcomixTheme.dimText,
              size: 20,
            ),
            onPressed: () => mgr.setPrimarySource(isPrimary ? null : src.id),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => AniyomiSourceCatalogScreen(source: src),
              ),
            ),
            child: const Text('Browse'),
          ),
          Switch(
            value: enabled,
            activeColor: XcomixTheme.violet,
            onChanged: (v) => mgr.toggleSource(src.id, v),
          ),
        ],
      ),
    );
  }

  Widget _customSourceCard(CustomAnimeSource src, AnimeExtensionManager mgr) {
    const accent = XcomixTheme.violet;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: XcomixTheme.panel.withOpacity(0.82),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: accent.withOpacity(0.32)),
      ),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: accent.withOpacity(0.14),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(Icons.language_rounded, color: accent, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      src.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: XcomixTheme.text,
                        fontWeight: FontWeight.w800,
                        fontSize: 14.5,
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 5, vertical: 2),
                      decoration: BoxDecoration(
                        color: Colors.white.withOpacity(0.10),
                        borderRadius: BorderRadius.circular(5),
                      ),
                      child: const Text(
                        'CUSTOM',
                        style: TextStyle(
                          color: XcomixTheme.text,
                          fontSize: 9,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  '${src.lang.toUpperCase()} · ${src.baseUrl}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: XcomixTheme.dimText,
                    fontSize: 11.5,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Edit',
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.edit_outlined, size: 18),
            onPressed: () => _showCustomSourceSheet(existing: src),
          ),
          IconButton(
            tooltip: 'Delete',
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.delete_outline,
                color: Color(0xFFE93A5E), size: 18),
            onPressed: () => mgr.removeCustomSource(src.id),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => CustomSourceBrowserScreen(source: src),
              ),
            ),
            child: const Text('Open'),
          ),
        ],
      ),
    );
  }

  Widget _repoCard(AniyomiRepo repo, AnimeExtensionManager mgr) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: XcomixTheme.panel.withOpacity(0.75),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: XcomixTheme.glassBorder),
      ),
      child: Row(
        children: [
          const Icon(Icons.inventory_2_outlined,
              color: XcomixTheme.violet, size: 19),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  repo.name,
                  style: const TextStyle(
                    color: XcomixTheme.text,
                    fontWeight: FontWeight.w700,
                    fontSize: 13.5,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  repo.url,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: XcomixTheme.dimText,
                    fontSize: 11,
                  ),
                ),
              ],
            ),
          ),
          if (!repo.isDefault)
            IconButton(
              icon: const Icon(Icons.delete_outline,
                  color: Color(0xFFE93A5E), size: 19),
              onPressed: () => mgr.removeRepo(repo.url),
            ),
        ],
      ),
    );
  }

  Widget _repoPackageTile(AniyomiRepoPackage pkg) {
    final builtIn = pkg.builtInSourceId != null
        ? AnimeSourceRegistry.instance.byId(pkg.builtInSourceId!)
        : null;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.03),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: XcomixTheme.glassBorder),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        pkg.cleanName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: XcomixTheme.text,
                          fontWeight: FontWeight.w700,
                          fontSize: 13.5,
                        ),
                      ),
                    ),
                    if (builtIn != null) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: XcomixTheme.violet.withOpacity(0.18),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: const Text(
                          'ON-DEVICE',
                          style: TextStyle(
                            color: XcomixTheme.violet,
                            fontSize: 9,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  '${pkg.lang.toUpperCase()} · v${pkg.version} · ${pkg.sources.map((s) => s.name).join(', ')}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      color: XcomixTheme.dimText, fontSize: 11.5),
                ),
              ],
            ),
          ),
          if (builtIn != null)
            TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => AniyomiSourceCatalogScreen(source: builtIn),
                ),
              ),
              child: const Text('Browse'),
            ),
        ],
      ),
    );
  }
}

class AniyomiSourceCatalogScreen extends StatefulWidget {
  final AnimeHttpSource source;
  const AniyomiSourceCatalogScreen({super.key, required this.source});

  @override
  State<AniyomiSourceCatalogScreen> createState() =>
      _AniyomiSourceCatalogScreenState();
}

class _AniyomiSourceCatalogScreenState
    extends State<AniyomiSourceCatalogScreen> {
  final TextEditingController _searchCtrl = TextEditingController();
  final ScrollController _scroll = ScrollController();

  String _mode = 'popular'; // 'popular' | 'latest' | 'search'
  String _query = '';
  int _page = 1;
  bool _hasNext = false;
  bool _loading = true;
  bool _loadingMore = false;
  List<SAnime> _items = const [];

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    unawaited(_load(reset: true));
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_scroll.position.pixels >
            _scroll.position.maxScrollExtent - 360 &&
        _hasNext &&
        !_loadingMore) {
      unawaited(_load(reset: false));
    }
  }

  Future<void> _load({required bool reset}) async {
    if (reset) {
      setState(() {
        _loading = true;
        _page = 1;
      });
    } else {
      setState(() => _loadingMore = true);
    }

    final targetPage = reset ? 1 : _page + 1;
    AnimesPage res;
    if (_mode == 'search' && _query.trim().isNotEmpty) {
      res = await widget.source.getSearchAnime(targetPage, _query.trim());
    } else if (_mode == 'latest') {
      res = await widget.source.getLatestUpdates(targetPage);
    } else {
      res = await widget.source.getPopularAnime(targetPage);
    }

    if (!mounted) return;
    setState(() {
      if (reset) {
        _items = res.animes;
        _page = 1;
      } else if (res.animes.isNotEmpty) {
        final seen = _items.map((e) => e.url).toSet();
        _items = [..._items, ...res.animes.where((e) => seen.add(e.url))];
        _page = targetPage;
      }
      _hasNext = res.hasNextPage;
      _loading = false;
      _loadingMore = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: XcomixTheme.background,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        title: Text(widget.source.name),
      ),
      body: AuroraBackground(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: TextField(
                controller: _searchCtrl,
                textInputAction: TextInputAction.search,
                onSubmitted: (v) {
                  _query = v.trim();
                  if (_query.isNotEmpty) {
                    setState(() => _mode = 'search');
                    unawaited(_load(reset: true));
                  }
                },
                decoration: InputDecoration(
                  hintText: 'Search on ${widget.source.name}...',
                  prefixIcon: const Icon(Icons.search, size: 18),
                  suffixIcon: _searchCtrl.text.isNotEmpty
                      ? IconButton(
                          icon: const Icon(Icons.clear, size: 18),
                          onPressed: () {
                            _searchCtrl.clear();
                            _query = '';
                            setState(() => _mode = 'popular');
                            unawaited(_load(reset: true));
                          },
                        )
                      : null,
                  filled: true,
                  fillColor: Colors.white.withOpacity(0.06),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide:
                        const BorderSide(color: XcomixTheme.glassBorder),
                  ),
                ),
              ),
            ),
            SizedBox(
              height: 44,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                children: [
                  ChoiceChip(
                    label: const Text('Popular'),
                    selected: _mode == 'popular',
                    onSelected: (_) {
                      setState(() => _mode = 'popular');
                      unawaited(_load(reset: true));
                    },
                  ),
                  const SizedBox(width: 8),
                  ChoiceChip(
                    label: const Text('Latest'),
                    selected: _mode == 'latest',
                    onSelected: (_) {
                      setState(() => _mode = 'latest');
                      unawaited(_load(reset: true));
                    },
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _items.isEmpty
                      ? AnimeEmpty(
                          title: 'No results on ${widget.source.name}',
                          message:
                              'Try another search query or switch tabs.',
                          onRetry: () => _load(reset: true),
                        )
                      : GridView.builder(
                          controller: _scroll,
                          padding: const EdgeInsets.all(16),
                          gridDelegate:
                              const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 3,
                            mainAxisSpacing: 16,
                            crossAxisSpacing: 12,
                            childAspectRatio: 0.54,
                          ),
                          itemCount: _items.length,
                          itemBuilder: (_, i) {
                            final item = _items[i];
                            final titleObj = item.toAnimeTitle();
                            return AnimeCard(
                              anime: titleObj,
                              onTap: () => Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) => AnimeDetailScreen(
                                    anime: titleObj,
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Clean in-app browser for user-added HTTP URL-template sources.
class CustomSourceBrowserScreen extends StatefulWidget {
  final CustomAnimeSource source;
  final String? initialQuery;

  const CustomSourceBrowserScreen({
    super.key,
    required this.source,
    this.initialQuery,
  });

  @override
  State<CustomSourceBrowserScreen> createState() =>
      _CustomSourceBrowserScreenState();
}

class _CustomSourceBrowserScreenState extends State<CustomSourceBrowserScreen> {
  late final WebViewController _controller;
  late final TextEditingController _searchCtrl;
  bool _loading = true;
  bool _canBack = false;
  bool _canForward = false;

  @override
  void initState() {
    super.initState();
    _searchCtrl = TextEditingController(text: widget.initialQuery ?? '');
    final initialUrl = (widget.initialQuery != null &&
            widget.initialQuery!.trim().isNotEmpty)
        ? widget.source.buildSearchUrl(widget.initialQuery!)
        : widget.source.openUrl;
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: (req) {
            final scheme = Uri.tryParse(req.url)?.scheme.toLowerCase() ?? '';
            if (scheme == 'http' || scheme == 'https') {
              return NavigationDecision.navigate;
            }
            return NavigationDecision.prevent;
          },
          onPageStarted: (_) {
            if (mounted) setState(() => _loading = true);
          },
          onPageFinished: (_) async {
            final back = await _controller.canGoBack();
            final fwd = await _controller.canGoForward();
            if (!mounted) return;
            setState(() {
              _loading = false;
              _canBack = back;
              _canForward = fwd;
            });
          },
        ),
      )
      ..loadRequest(Uri.parse(initialUrl));
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  void _runSearch(String query) {
    final trimmed = query.trim();
    final url = trimmed.isEmpty
        ? widget.source.openUrl
        : widget.source.buildSearchUrl(trimmed);
    unawaited(_controller.loadRequest(Uri.parse(url)));
  }

  @override
  Widget build(BuildContext context) {
    const accent = XcomixTheme.violet;
    return Scaffold(
      backgroundColor: XcomixTheme.background,
      appBar: AppBar(
        backgroundColor: XcomixTheme.background2,
        elevation: 0,
        titleSpacing: 0,
        title: widget.source.searchUrlTemplate.trim().isNotEmpty
            ? Padding(
                padding: const EdgeInsets.only(right: 8),
                child: TextField(
                  controller: _searchCtrl,
                  textInputAction: TextInputAction.search,
                  onSubmitted: _runSearch,
                  style: const TextStyle(fontSize: 13.5),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: 'Search ${widget.source.name}...',
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    filled: true,
                    fillColor: Colors.white.withOpacity(0.06),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              )
            : Text(widget.source.name),
        actions: [
          IconButton(
            tooltip: 'Back',
            icon: const Icon(Icons.arrow_back_ios_new, size: 17),
            onPressed: _canBack ? () => _controller.goBack() : null,
          ),
          IconButton(
            tooltip: 'Forward',
            icon: const Icon(Icons.arrow_forward_ios, size: 17),
            onPressed: _canForward ? () => _controller.goForward() : null,
          ),
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh, size: 20),
            onPressed: () => _controller.reload(),
          ),
        ],
        bottom: _loading
            ? PreferredSize(
                preferredSize: const Size.fromHeight(2),
                child: LinearProgressIndicator(
                  minHeight: 2,
                  color: accent,
                  backgroundColor: Colors.transparent,
                ),
              )
            : null,
      ),
      body: WebViewWidget(controller: _controller),
    );
  }
}
