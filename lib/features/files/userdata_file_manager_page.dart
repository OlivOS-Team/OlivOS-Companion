import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart' show XFile;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../core/platform_capabilities.dart';
import '../../core/system_file_launcher.dart';
import '../../data/userdata_file_manager.dart';
import '../../l10n/app_localizations.dart';
import '../../models/instance_profile.dart';
import '../../models/local_deployment_progress.dart';
import '../../state/instances_provider.dart';
import '../../state/local_instances_provider.dart';
import '../../state/theme_mode_provider.dart';
import '../../state/userdata_picker_providers.dart';
import 'userdata_preview_page.dart';
import 'userdata_transfer_dialogs.dart';

enum _EntryAction { open, details, download, rename, delete }

class UserdataFileManagerPage extends ConsumerStatefulWidget {
  const UserdataFileManagerPage({
    super.key,
    this.manager,
    this.initialPath,
    this.systemFileManagerSupportedOverride,
  });

  final UserdataFileManager? manager;
  final String? initialPath;
  final bool? systemFileManagerSupportedOverride;

  @override
  ConsumerState<UserdataFileManagerPage> createState() =>
      _UserdataFileManagerPageState();
}

class _UserdataFileManagerPageState
    extends ConsumerState<UserdataFileManagerPage> {
  UserdataFileManager? _manager;
  String? _currentPath;
  List<UserdataEntry> _entries = const [];
  bool _loading = true;
  bool _busy = false;
  String? _loadError;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _initialize());
  }

  Future<void> _initialize() async {
    try {
      final manager = widget.manager ?? await _resolveManager();
      if (!mounted) return;
      _manager = manager;
      final start = widget.initialPath ?? manager.primaryRootPath;
      await _loadDirectory(start);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadError = _errorMessage(error);
      });
    }
  }

  Future<UserdataFileManager> _resolveManager() async {
    var extraRoots = const <UserdataRoot>[];
    try {
      final profiles = await ref.read(instancesProvider.future);
      extraRoots = [
        for (final profile in profiles)
          if (profile.isLocal &&
              profile.local != null &&
              profile.local!.instanceDir.trim().isNotEmpty)
            UserdataRoot(
              id: 'instance-${profile.id}',
              path: profile.local!.instanceDir,
              label: profile.name,
            ),
      ];
    } catch (_) {
      // Instance folders are a convenience; keep default roots available.
    }
    return UserdataFileManager.resolve(
      settingsStore: ref.read(settingsStoreProvider),
      extraRoots: extraRoots,
    );
  }

  UserdataProtection _protection() {
    final profiles =
        ref.read(instancesProvider).value ?? const <InstanceProfile>[];
    final states = ref.read(localInstanceStatesProvider);
    return UserdataProtection.fromInstances(
      profiles: profiles,
      states: states,
      directories: _manager?.localDirectories,
    );
  }

  String _errorMessage(Object error) =>
      error is UserdataFileException ? error.message : '$error';

  bool get _supportsSystemFileManager =>
      widget.systemFileManagerSupportedOverride ?? systemFileManagerSupported;

  Future<void> _openInSystemFileManager() async {
    final path = _currentPath;
    if (path == null || _busy) return;
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref.read(systemFileLauncherProvider).openDirectory(path: path);
    } catch (error) {
      if (!mounted) return;
      final detail = error is SystemFileException ? error.message : '$error';
      messenger.showSnackBar(
        SnackBar(content: Text(l10n.fileManagerOpenSystemFailed(detail))),
      );
    }
  }

  Future<void> _loadDirectory(String path) async {
    final manager = _manager;
    if (manager == null) return;
    if (mounted) {
      setState(() {
        _currentPath = path;
        _loading = true;
        _loadError = null;
      });
    }
    try {
      final entries = await manager.listDirectory(path);
      if (!mounted) return;
      setState(() {
        _entries = entries;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadError = _errorMessage(error);
      });
    }
  }

  void _showError(Object error) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(_errorMessage(error))));
  }

  Future<void> _runLocked(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } catch (error) {
      _showError(error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  UserdataRoot? _rootForPath(String path) {
    final manager = _manager;
    if (manager == null) return null;
    final normalized = p.normalize(p.absolute(path));
    UserdataRoot? best;
    var bestLength = -1;
    for (final root in manager.roots) {
      final rootPath = p.normalize(p.absolute(root.path));
      if (p.equals(normalized, rootPath) || p.isWithin(rootPath, normalized)) {
        if (rootPath.length > bestLength) {
          best = root;
          bestLength = rootPath.length;
        }
      }
    }
    return best;
  }

  String _rootLabel(AppLocalizations l10n, UserdataRoot root) {
    final label = root.label?.trim();
    if (label != null && label.isNotEmpty) return label;
    return switch (root.id) {
      'userdata' => l10n.fileManagerRootUserdata,
      'local-root' => l10n.fileManagerRootLocalRoot,
      'sources' => l10n.fileManagerRootSources,
      'instances' => l10n.fileManagerRootInstances,
      'runtimes' => l10n.fileManagerRootRuntimes,
      'cache' => l10n.fileManagerRootCache,
      _ when root.id.startsWith('instance-') => l10n.fileManagerRootInstances,
      _ => root.id,
    };
  }

  String _displayPath(String path) {
    final root = _rootForPath(path);
    if (root == null) return path;
    final relative = p.relative(path, from: root.path);
    if (relative.isEmpty || relative == '.') return '';
    return relative.replaceAll('\\', '/');
  }

  Future<String?> _showNameDialog({
    required String title,
    required String initialValue,
    required String label,
    required Key fieldKey,
    required Key confirmKey,
    required String confirmLabel,
    String? warning,
  }) {
    return showDialog<String>(
      context: context,
      builder: (_) => _UserdataNameDialog(
        title: title,
        initialValue: initialValue,
        label: label,
        fieldKey: fieldKey,
        confirmKey: confirmKey,
        confirmLabel: confirmLabel,
        warning: warning,
      ),
    );
  }

  Future<void> _createFolder() async {
    final l10n = AppLocalizations.of(context);
    final path = _currentPath;
    final manager = _manager;
    if (path == null || manager == null || _busy) return;
    final name = await _showNameDialog(
      title: l10n.fileManagerNewFolder,
      initialValue: '',
      label: l10n.fileManagerFolderNameLabel,
      fieldKey: const Key('new-folder-name'),
      confirmKey: const Key('new-folder-confirm'),
      confirmLabel: l10n.fileManagerCreate,
    );
    if (name == null || !mounted) return;
    await _runLocked(() async {
      await manager.createDirectory(
        parentPath: path,
        name: name,
        protection: _protection(),
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(l10n.fileManagerFolderCreated(name))),
      );
      await _loadDirectory(path);
    });
  }

  Future<void> _renameEntry(UserdataEntry entry) async {
    final l10n = AppLocalizations.of(context);
    final manager = _manager;
    if (manager == null || _busy) return;
    final warning = manager.mayInvalidateInstances(entry.path)
        ? l10n.fileManagerCriticalWarning
        : null;
    final name = await _showNameDialog(
      title: l10n.localRenameAction,
      initialValue: entry.name,
      label: l10n.fileManagerRenameFieldLabel,
      fieldKey: const Key('file-rename-field'),
      confirmKey: const Key('file-rename-confirm'),
      confirmLabel: l10n.localRenameAction,
      warning: warning,
    );
    if (name == null || name == entry.name || !mounted) return;
    await _runLocked(() async {
      await manager.rename(
        path: entry.path,
        newName: name,
        protection: _protection(),
      );
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.fileManagerRenamedTo(name))));
      final current = _currentPath;
      if (current != null) await _loadDirectory(current);
    });
  }

  Future<void> _deleteEntry(UserdataEntry entry) async {
    final l10n = AppLocalizations.of(context);
    final manager = _manager;
    if (manager == null || _busy) return;
    final relative = _displayPath(entry.path);
    final scheme = Theme.of(context).colorScheme;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.fileManagerDeleteTitle),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l10n.fileManagerDeleteConfirm(
                relative.isEmpty ? entry.name : relative,
              ),
            ),
            if (entry.isDirectory) ...[
              const SizedBox(height: 8),
              Text(l10n.fileManagerDeleteDirectoryWarning),
            ],
            if (manager.mayInvalidateInstances(entry.path)) ...[
              const SizedBox(height: 8),
              Text(
                l10n.fileManagerCriticalWarning,
                style: TextStyle(color: scheme.error),
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            key: const Key('file-delete-confirm'),
            style: FilledButton.styleFrom(
              backgroundColor: scheme.errorContainer,
              foregroundColor: scheme.error,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l10n.delete),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _runLocked(() async {
      await manager.delete(path: entry.path, protection: _protection());
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(l10n.fileManagerDeleted(entry.name))),
      );
      final current = _currentPath;
      if (current != null) await _loadDirectory(current);
    });
  }

  Future<UserdataConflictPolicy?> _askConflictPolicy(int count) async {
    final l10n = AppLocalizations.of(context);
    return showDialog<UserdataConflictPolicy>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.fileManagerUploadConflictTitle),
        content: Text(l10n.fileManagerUploadConflictMessage(count)),
        actions: [
          TextButton(
            key: const Key('upload-conflict-cancel'),
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(l10n.cancel),
          ),
          TextButton(
            key: const Key('upload-conflict-skip'),
            onPressed: () =>
                Navigator.of(dialogContext).pop(UserdataConflictPolicy.skip),
            child: Text(l10n.fileManagerSkip),
          ),
          TextButton(
            key: const Key('upload-conflict-rename'),
            onPressed: () =>
                Navigator.of(dialogContext)
                    .pop(UserdataConflictPolicy.autoRename),
            child: Text(l10n.fileManagerAutoRename),
          ),
          FilledButton(
            key: const Key('upload-conflict-overwrite'),
            onPressed: () =>
                Navigator.of(dialogContext)
                    .pop(UserdataConflictPolicy.overwrite),
            child: Text(l10n.fileManagerOverwrite),
          ),
        ],
      ),
    );
  }

  String _uploadFileName(XFile file) {
    final name = file.name.trim();
    if (name.isNotEmpty) return name;
    return p.basename(file.path);
  }

  bool _hasConflict(String name) {
    final normalized = Platform.isWindows ? name.toLowerCase() : name;
    return _entries.any((entry) {
      final existing = Platform.isWindows
          ? entry.name.toLowerCase()
          : entry.name;
      return existing == normalized;
    });
  }

  Future<void> _upload() async {
    final l10n = AppLocalizations.of(context);
    final manager = _manager;
    final targetDirectory = _currentPath;
    if (manager == null || targetDirectory == null || _busy) return;
    List<XFile> files;
    try {
      files = await ref.read(userdataUploadFilesPickerProvider)();
    } catch (error) {
      _showError(error);
      return;
    }
    if (files.isEmpty || !mounted) return;
    final conflictCount = files
        .where((file) => _hasConflict(_uploadFileName(file)))
        .length;
    var policy = UserdataConflictPolicy.autoRename;
    if (conflictCount > 0) {
      final selected = await _askConflictPolicy(conflictCount);
      if (selected == null || !mounted) return;
      policy = selected;
    }
    await _runLocked(() async {
      final lengths = <int?>[];
      var nextTotal = 0;
      for (final file in files) {
        int? length;
        try {
          length = await file.length();
        } catch (_) {
          length = null;
        }
        lengths.add(length);
        if (length != null && length > 0) nextTotal += length;
      }
      final totalBytes = nextTotal > 0 ? nextTotal : null;
      if (!mounted) return;
      final progress = ValueNotifier<UserdataTransferSnapshot?>(
        UserdataTransferSnapshot(0, totalBytes),
      );
      var dialogOpen = true;
      final dialogFuture = showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => UserdataTransferProgressDialog(
          title: l10n.fileManagerUploading,
          fileName: files.length == 1
              ? _uploadFileName(files.first)
              : '${files.length} files',
          progress: progress,
        ),
      );
      unawaited(dialogFuture.whenComplete(() => dialogOpen = false));
      var uploaded = 0;
      var skipped = 0;
      var completedBytes = 0;
      try {
        for (var index = 0; index < files.length; index++) {
          final file = files[index];
          final fileBytes = lengths[index];
          final result = await manager.uploadFile(
            targetDirectory: targetDirectory,
            fileName: _uploadFileName(file),
            source: file.openRead(),
            totalBytes: fileBytes,
            conflictPolicy: policy,
            protection: _protection(),
            onProgress: (processed, _) {
              progress.value = UserdataTransferSnapshot(
                completedBytes + processed,
                totalBytes,
              );
            },
          );
          if (result.skipped) {
            skipped++;
          } else {
            uploaded++;
          }
          completedBytes += fileBytes ?? result.entry?.size ?? 0;
          progress.value = UserdataTransferSnapshot(completedBytes, totalBytes);
        }
        if (dialogOpen && mounted) {
          Navigator.of(context, rootNavigator: true).pop();
          dialogOpen = false;
          await dialogFuture;
        }
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(l10n.fileManagerUploadSummary(uploaded, skipped)),
          ),
        );
        await _loadDirectory(targetDirectory);
      } finally {
        if (dialogOpen && mounted) {
          Navigator.of(context, rootNavigator: true).pop();
        }
        progress.dispose();
      }
    });
  }

  Future<void> _openEntry(UserdataEntry entry) async {
    final manager = _manager;
    if (manager == null || _busy) return;
    if (entry.isDirectory) {
      await _loadDirectory(entry.path);
      return;
    }
    try {
      final info = await manager.previewInfo(entry.path);
      if (!mounted) return;
      if (info.kind == UserdataFileKind.audio ||
          info.kind == UserdataFileKind.video) {
        final l10n = AppLocalizations.of(context);
        final messenger = ScaffoldMessenger.of(context);
        try {
          await ref
              .read(systemFileLauncherProvider)
              .openFile(path: info.path, mimeType: info.mimeType);
        } catch (error) {
          messenger.showSnackBar(
            SnackBar(
              content: Text(l10n.fileManagerOpenExternalFailed('$error')),
            ),
          );
        }
        return;
      }
      await _pushPreview(entry.path);
    } catch (error) {
      _showError(error);
    }
  }

  Future<void> _pushPreview(String path) async {
    final manager = _manager;
    if (manager == null || !mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => UserdataPreviewPage(manager: manager, path: path),
      ),
    );
  }

  Future<void> _downloadEntry(UserdataEntry entry) async {
    final manager = _manager;
    if (manager == null) return;
    await downloadUserdataTarget(
      context: context,
      manager: manager,
      sourcePath: entry.path,
      suggestedName: entry.isDirectory ? '${entry.name}.zip' : entry.name,
      isDirectory: entry.isDirectory,
      pickSaveTarget: ref.read(userdataSaveTargetPickerProvider),
    );
  }

  Future<void> _handleAction(UserdataEntry entry, _EntryAction action) async {
    switch (action) {
      case _EntryAction.open:
        await _openEntry(entry);
      case _EntryAction.details:
        await _pushPreview(entry.path);
      case _EntryAction.download:
        await _downloadEntry(entry);
      case _EntryAction.rename:
        await _renameEntry(entry);
      case _EntryAction.delete:
        await _deleteEntry(entry);
    }
  }

  String _formatDate(DateTime value) {
    String two(int n) => n.toString().padLeft(2, '0');
    final local = value.toLocal();
    return '${local.year}-${two(local.month)}-${two(local.day)} '
        '${two(local.hour)}:${two(local.minute)}';
  }

  IconData _entryIcon(UserdataEntry entry) {
    if (entry.isSymbolicLink) return Icons.link;
    if (entry.isDirectory) return Icons.folder_outlined;
    return switch (userdataFileKindForName(entry.name)) {
      UserdataFileKind.image => Icons.image_outlined,
      UserdataFileKind.text => Icons.description_outlined,
      UserdataFileKind.audio => Icons.audiotrack_outlined,
      UserdataFileKind.video => Icons.movie_outlined,
      UserdataFileKind.other => Icons.insert_drive_file_outlined,
    };
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(instancesProvider);
    ref.watch(localInstanceStatesProvider);
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final manager = _manager;
    final currentPath = _currentPath;
    final currentRoot = currentPath == null ? null : _rootForPath(currentPath);
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.fileManagerTitle),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  key: const Key('file-manager-new-folder'),
                  tooltip: l10n.fileManagerNewFolder,
                  icon: const Icon(Icons.create_new_folder_outlined),
                  onPressed: manager == null || currentPath == null || _busy
                      ? null
                      : _createFolder,
                ),
                IconButton(
                  key: const Key('file-manager-upload'),
                  tooltip: l10n.fileManagerUpload,
                  icon: const Icon(Icons.upload_file_outlined),
                  onPressed: manager == null || currentPath == null || _busy
                      ? null
                      : _upload,
                ),
                IconButton(
                  key: const Key('file-manager-refresh'),
                  tooltip: l10n.fileManagerRefresh,
                  icon: const Icon(Icons.refresh),
                  onPressed: manager == null || currentPath == null || _busy
                      ? null
                      : () => _loadDirectory(currentPath),
                ),
                if (_supportsSystemFileManager)
                  IconButton(
                    key: const Key('file-manager-open-system'),
                    tooltip: l10n.fileManagerOpenInSystem,
                    icon: const Icon(Icons.open_in_new),
                    onPressed: manager == null || currentPath == null || _busy
                        ? null
                        : _openInSystemFileManager,
                  ),
              ],
            ),
          ),
        ],
      ),
      body: manager == null
          ? Center(
              child: _loadError != null
                  ? Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        '${l10n.fileManagerLoadFailed}：$_loadError',
                        textAlign: TextAlign.center,
                      ),
                    )
                  : const CircularProgressIndicator(),
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (manager.roots.length > 1)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          l10n.fileManagerShortcuts,
                          style: theme.textTheme.labelMedium,
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          children: [
                            for (final root in manager.roots)
                              ChoiceChip(
                                key: Key('file-root-${root.id}'),
                                label: Text(_rootLabel(l10n, root)),
                                selected: currentRoot?.id == root.id,
                                onSelected: _busy
                                    ? null
                                    : (_) => _loadDirectory(root.path),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 8, 16, 4),
                  child: Text(
                    l10n.fileManagerRootPath(
                      currentRoot?.path ?? manager.primaryRootPath,
                    ),
                    style: theme.textTheme.bodySmall,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (currentPath != null && currentRoot != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
                    child: Row(
                      children: [
                        IconButton(
                          key: const Key('file-manager-up'),
                          tooltip: l10n.fileManagerUp,
                          icon: const Icon(Icons.arrow_upward),
                          onPressed:
                              _busy || p.equals(currentPath, currentRoot.path)
                              ? null
                              : () => _loadDirectory(p.dirname(currentPath)),
                        ),
                        Expanded(
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              children: _buildBreadcrumbs(
                                l10n,
                                currentRoot,
                                currentPath,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                if (_busy) const LinearProgressIndicator(),
                Expanded(child: _buildBody(l10n, theme)),
              ],
            ),
    );
  }

  List<Widget> _buildBreadcrumbs(
    AppLocalizations l10n,
    UserdataRoot root,
    String currentPath,
  ) {
    final relative = p.relative(currentPath, from: root.path);
    final segments = relative.isEmpty || relative == '.'
        ? const <String>[]
        : relative
              .split(p.separator)
              .where((segment) => segment.isNotEmpty)
              .toList();
    final widgets = <Widget>[
      TextButton.icon(
        key: const Key('file-breadcrumb-root'),
        onPressed: _busy ? null : () => _loadDirectory(root.path),
        icon: const Icon(Icons.home_outlined, size: 16),
        label: Text(_rootLabel(l10n, root)),
      ),
    ];
    var accumulated = root.path;
    for (final segment in segments) {
      accumulated = p.join(accumulated, segment);
      final target = accumulated;
      widgets.add(const Icon(Icons.chevron_right, size: 16));
      widgets.add(
        TextButton(
          onPressed: _busy ? null : () => _loadDirectory(target),
          child: Text(segment),
        ),
      );
    }
    return widgets;
  }

  Widget _buildBody(AppLocalizations l10n, ThemeData theme) {
    final manager = _manager;
    final currentPath = _currentPath;
    if (manager == null || currentPath == null) {
      return const SizedBox.shrink();
    }
    if (_loading && _entries.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_loadError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.error_outline,
                size: 40,
                color: theme.colorScheme.error,
              ),
              const SizedBox(height: 12),
              Text(
                '${l10n.fileManagerLoadFailed}：$_loadError',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: _busy ? null : () => _loadDirectory(currentPath),
                child: Text(l10n.localRetry),
              ),
            ],
          ),
        ),
      );
    }
    if (_entries.isEmpty) {
      return Center(
        child: Text(
          l10n.fileManagerEmptyDirectory,
          style: theme.textTheme.bodyMedium,
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.only(bottom: 24),
      itemCount: _entries.length,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, index) {
        final entry = _entries[index];
        final protected = manager.isProtectedPath(entry.path);
        final kind = userdataFileKindForName(entry.name);
        final isMedia =
            kind == UserdataFileKind.audio || kind == UserdataFileKind.video;
        final subtitleParts = <String>[
          _formatDate(entry.modifiedAt),
          if (!entry.isDirectory && !entry.isSymbolicLink)
            formatProgressBytes(entry.size, null),
        ];
        return ListTile(
          key: Key('file-entry-${entry.name}'),
          leading: Icon(
            _entryIcon(entry),
            color: entry.isDirectory
                ? theme.colorScheme.primary
                : theme.colorScheme.onSurfaceVariant,
          ),
          title: Row(
            children: [
              Expanded(
                child: Text(
                  entry.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (protected) ...[
                const SizedBox(width: 6),
                Tooltip(
                  message: l10n.fileManagerProtectedHint,
                  child: Icon(
                    Icons.lock_outline,
                    size: 16,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
          subtitle: Text(
            subtitleParts.join(' · '),
            style: theme.textTheme.bodySmall,
          ),
          trailing: PopupMenuButton<_EntryAction>(
            key: Key('file-entry-menu-${entry.name}'),
            tooltip: l10n.moreActions,
            onSelected: (action) => _handleAction(entry, action),
            itemBuilder: (context) => [
              PopupMenuItem<_EntryAction>(
                value: _EntryAction.open,
                child: _menuRow(Icons.open_in_new, l10n.fileManagerOpen),
              ),
              if (!entry.isDirectory)
                PopupMenuItem<_EntryAction>(
                  value: _EntryAction.details,
                  child: _menuRow(
                    isMedia ? Icons.info_outline : Icons.visibility_outlined,
                    l10n.fileManagerDetails,
                  ),
                ),
              PopupMenuItem<_EntryAction>(
                value: _EntryAction.download,
                child: _menuRow(
                  Icons.download_outlined,
                  entry.isDirectory
                      ? l10n.fileManagerDownloadFolder
                      : l10n.fileManagerDownload,
                ),
              ),
              if (!protected) ...[
                PopupMenuItem<_EntryAction>(
                  value: _EntryAction.rename,
                  child: _menuRow(
                    Icons.drive_file_rename_outline,
                    l10n.localRenameAction,
                  ),
                ),
                PopupMenuItem<_EntryAction>(
                  value: _EntryAction.delete,
                  child: _menuRow(
                    Icons.delete_outline,
                    l10n.delete,
                    color: theme.colorScheme.error,
                  ),
                ),
              ],
            ],
          ),
          onTap: () => _openEntry(entry),
        );
      },
    );
  }

  Widget _menuRow(IconData icon, String label, {Color? color}) {
    return Row(
      children: [
        Icon(icon, size: 18, color: color),
        const SizedBox(width: 10),
        Text(label, style: TextStyle(color: color)),
      ],
    );
  }
}

class _UserdataNameDialog extends StatefulWidget {
  const _UserdataNameDialog({
    required this.title,
    required this.initialValue,
    required this.label,
    required this.fieldKey,
    required this.confirmKey,
    required this.confirmLabel,
    this.warning,
  });

  final String title;
  final String initialValue;
  final String label;
  final Key fieldKey;
  final Key confirmKey;
  final String confirmLabel;
  final String? warning;

  @override
  State<_UserdataNameDialog> createState() => _UserdataNameDialogState();
}

class _UserdataNameDialogState extends State<_UserdataNameDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialValue);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final value = _controller.text.trim();
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              key: widget.fieldKey,
              controller: _controller,
              autofocus: true,
              decoration: InputDecoration(labelText: widget.label),
              onChanged: (_) => setState(() {}),
              onSubmitted: value.isEmpty
                  ? null
                  : (_) => Navigator.of(context).pop(value),
            ),
            if (widget.warning != null) ...[
              const SizedBox(height: 10),
              Text(
                widget.warning!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          key: widget.confirmKey,
          onPressed: value.isEmpty
              ? null
              : () => Navigator.of(context).pop(value),
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}
