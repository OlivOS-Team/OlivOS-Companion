import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../../core/local_paths.dart';
import '../../core/platform_capabilities.dart';
import '../../core/source_channel.dart';
import '../../core/source_version.dart';
import '../../data/local_data_archive.dart';
import '../../data/local_operation_cancellation.dart';
import '../../data/source_repository.dart';
import '../../l10n/app_localizations.dart';
import '../../models/instance_profile.dart';
import '../../models/local_deployment_progress.dart';
import '../../models/local_storage_settings.dart';
import '../../state/directory_picker_provider.dart';
import '../../state/local_instances_provider.dart';
import '../../state/theme_mode_provider.dart';
import '../../widgets/local_deployment_progress_view.dart';
import 'local_version_support.dart';

class LocalInstanceImportDialog extends ConsumerStatefulWidget {
  const LocalInstanceImportDialog({
    super.key,
    required this.archivePath,
    required this.info,
    this.androidRuntimeOverride,
  });

  final String archivePath;
  final LocalInstanceArchiveInfo info;
  final bool? androidRuntimeOverride;

  @override
  ConsumerState<LocalInstanceImportDialog> createState() =>
      _LocalInstanceImportDialogState();
}

class _LocalInstanceImportDialogState
    extends ConsumerState<LocalInstanceImportDialog> {
  late final TextEditingController _nameController;
  final _portController = TextEditingController();
  final _instanceDirController = TextEditingController();
  final String _instanceId = const Uuid().v4();

  SourceVersionCatalog _catalog = const SourceVersionCatalog(tags: []);
  bool _loadingTags = true;
  String? _tagsError;
  String? _selectedTag;
  bool _manifestTagUnavailable = false;
  int _versionFieldGeneration = 0;

  String? get _manifestPinnedCommit {
    final manifest = widget.info.manifest;
    final commit = manifest.commitSha?.trim() ?? '';
    if (manifest.tag.trim() == rollingVersionId && commit.isNotEmpty) {
      return commit;
    }
    return null;
  }

  LocalRuntimeMode _runtimeMode = LocalRuntimeMode.source;
  String _defaultInstanceDir = '';
  bool _targetNonEmpty = false;
  bool _importing = false;
  bool _cancelling = false;
  bool _pickingDirectory = false;
  LocalDeploymentProgress? _deploymentProgress;
  LocalOperationCancellation? _cancellation;
  String? _error;

  bool get _usesAndroidLocalRuntime =>
      widget.androidRuntimeOverride ?? usesAndroidLocalRuntime;

  @override
  void initState() {
    super.initState();
    final manifest = widget.info.manifest;
    final archiveStem = p.basenameWithoutExtension(widget.archivePath).trim();
    _nameController = TextEditingController(
      text: manifest.instanceName ?? (archiveStem.isEmpty ? '' : archiveStem),
    );
    _selectedTag = manifest.tag.trim().isEmpty ? null : manifest.tag.trim();
    _runtimeMode =
        manifest.runtimeMode == LocalRuntimeMode.release &&
            localReleaseAssetsSupported &&
            !_usesAndroidLocalRuntime
        ? LocalRuntimeMode.release
        : LocalRuntimeMode.source;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _loadDefaultDirectory();
      _loadTags();
    });
  }

  @override
  void dispose() {
    _nameController.dispose();
    _portController.dispose();
    _instanceDirController.dispose();
    super.dispose();
  }

  Future<void> _loadDefaultDirectory() async {
    try {
      final store = ref.read(settingsStoreProvider);
      final localStorage = await store.loadLocalStorageSettings();
      final directories = await LocalDirectories.resolve(localStorage);
      final defaultPath = directories.instanceDirectory(_instanceId).path;
      if (!mounted) return;
      setState(() {
        _defaultInstanceDir = defaultPath;
        if (_instanceDirController.text.trim().isEmpty) {
          _instanceDirController.text = defaultPath;
        }
      });
      await _updateTargetNonEmpty();
    } catch (_) {
      // The service computes the default directory on import.
    }
  }

  Future<void> _updateTargetNonEmpty() async {
    final path = _instanceDirController.text.trim();
    var nonEmpty = false;
    if (path.isNotEmpty) {
      try {
        final directory = Directory(path);
        if (File(path).existsSync()) {
          nonEmpty = true;
        } else if (directory.existsSync()) {
          nonEmpty = directory.listSync(followLinks: false).isNotEmpty;
        }
      } catch (_) {
        nonEmpty = false;
      }
    }
    if (!mounted) return;
    if (nonEmpty != _targetNonEmpty) {
      setState(() => _targetNonEmpty = nonEmpty);
    }
  }

  Future<void> _loadTags() async {
    setState(() {
      _loadingTags = true;
      _tagsError = null;
    });
    try {
      final store = ref.read(settingsStoreProvider);
      final network = await store.loadNetworkSettings();
      final localStorage = await store.loadLocalStorageSettings();
      final catalog = await ref
          .read(sourceRepositoryProvider)
          .listVersions(network: network);
      if (!mounted) return;
      final manifestTag = widget.info.manifest.tag.trim();
      final manifestCommit = widget.info.manifest.commitSha?.trim() ?? '';
      String? selected;
      var manifestUnavailable = false;
      if (manifestTag == rollingVersionId) {
        if (manifestCommit.isNotEmpty) {
          selected = rollingPinnedSelectionValue(manifestCommit);
        } else if (catalog.rolling != null &&
            _runtimeMode == LocalRuntimeMode.source) {
          selected = rollingVersionId;
        } else {
          manifestUnavailable = true;
          selected = preferredVersionOrFallback(
            catalog,
            localStorage.sourceChannel,
          );
        }
      } else if (manifestTag.isNotEmpty &&
          catalog.tags.any((tag) => tag.name == manifestTag)) {
        selected = manifestTag;
      } else if (manifestTag.isNotEmpty) {
        manifestUnavailable = true;
        selected = preferredVersionOrFallback(
          catalog,
          localStorage.sourceChannel,
        );
      } else {
        selected = preferredVersionOrFallback(
          catalog,
          localStorage.sourceChannel,
        );
      }
      if (_runtimeMode == LocalRuntimeMode.release &&
          isRollingSelectionValue(selected ?? '')) {
        selected =
            preferredTagForChannel(catalog.tags, SourceChannel.stable)?.name ??
            (catalog.tags.isNotEmpty ? catalog.tags.first.name : null);
      }
      setState(() {
        _loadingTags = false;
        _catalog = catalog;
        _selectedTag = selected;
        _manifestTagUnavailable = manifestUnavailable;
      });
    } catch (error) {
      if (!mounted) return;
      final l10n = AppLocalizations.of(context);
      setState(() {
        _loadingTags = false;
        _tagsError = l10n.localTagsFailed('$error');
      });
    }
  }

  Future<void> _pickDirectory() async {
    if (_importing || _pickingDirectory) return;
    _pickingDirectory = true;
    try {
      final selected = await ref
          .read(directoryPickerProvider)
          .call(initialDirectory: _instanceDirController.text.trim());
      if (!mounted || selected == null || selected.trim().isEmpty) return;
      setState(() {
        _instanceDirController.text = selected.trim();
        _error = null;
      });
      await _updateTargetNonEmpty();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = AppLocalizations.of(context).directoryPickFailed('$error');
      });
    } finally {
      _pickingDirectory = false;
    }
  }

  Future<void> _submit() async {
    final l10n = AppLocalizations.of(context);
    final tag = _selectedTag;
    if (tag == null) {
      setState(() => _error = l10n.localUpdateNoTags);
      return;
    }
    int? port;
    final portText = _portController.text.trim();
    if (portText.isNotEmpty) {
      final parsed = int.tryParse(portText);
      if (parsed == null || parsed < 1 || parsed > 65535) {
        setState(() => _error = l10n.localPortInvalid);
        return;
      }
      port = parsed;
    }
    final directory = _instanceDirController.text.trim().isEmpty
        ? _defaultInstanceDir
        : _instanceDirController.text.trim();
    if (directory.isNotEmpty) {
      try {
        final dir = Directory(directory);
        if (File(directory).existsSync() ||
            (dir.existsSync() && dir.listSync(followLinks: false).isNotEmpty)) {
          setState(() {
            _targetNonEmpty = true;
            _error = l10n.importDataTargetNonEmpty;
          });
          return;
        }
      } catch (_) {
        // The service validates the directory again.
      }
    }
    final cancellation = LocalOperationCancellation();
    setState(() {
      _importing = true;
      _cancelling = false;
      _cancellation = cancellation;
      _error = null;
      _deploymentProgress = null;
    });
    try {
      final creation = await ref
          .read(localInstanceStatesProvider.notifier)
          .importDataAndSave(
            archivePath: widget.archivePath,
            instanceId: _instanceId,
            name: _nameController.text,
            tag: tag,
            runtimeMode: _runtimeMode,
            port: port,
            instanceDir: directory.isEmpty ? null : directory,
            cancellation: cancellation,
            onProgress: (progress) {
              if (mounted) setState(() => _deploymentProgress = progress);
            },
          );
      if (mounted) Navigator.of(context).pop(creation.profile);
    } on LocalInstanceCancelledException {
      if (!mounted) return;
      final messenger = ScaffoldMessenger.of(context);
      messenger.showSnackBar(
        SnackBar(content: Text(l10n.localDeployCancelled)),
      );
      Navigator.of(context).pop();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _importing = false;
        _cancelling = false;
        _cancellation = null;
        _error = l10n.importDataFailed('$error');
      });
    }
  }

  void _cancelImport() {
    if (_cancelling) return;
    _cancellation?.cancel();
    setState(() => _cancelling = true);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final canChooseRuntime =
        localReleaseAssetsSupported && !_usesAndroidLocalRuntime;
    return AlertDialog(
      title: Text(l10n.importDataTitle),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                l10n.importDataSummary(
                  widget.info.fileCount,
                  formatProgressBytes(widget.info.totalBytes, null),
                ),
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 6),
              Text(
                l10n.importDataAuthResetHint,
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 16),
              TextField(
                key: const Key('local-import-name'),
                controller: _nameController,
                enabled: !_importing,
                decoration: InputDecoration(labelText: l10n.localNameLabel),
                textInputAction: TextInputAction.next,
              ),
              const SizedBox(height: 12),
              _buildTagField(l10n, theme),
              if (_manifestTagUnavailable) ...[
                const SizedBox(height: 6),
                Text(
                  l10n.importDataTagUnavailable,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.error,
                  ),
                ),
              ],
              const SizedBox(height: 12),
              if (canChooseRuntime) ...[
                DropdownButtonFormField<LocalRuntimeMode>(
                  key: const Key('local-import-runtime-mode-dropdown'),
                  initialValue: _runtimeMode,
                  isExpanded: true,
                  style: theme.textTheme.bodyLarge,
                  decoration: InputDecoration(
                    labelText: l10n.localRuntimeModeLabel,
                  ),
                  items: [
                    DropdownMenuItem(
                      value: LocalRuntimeMode.source,
                      child: Text(l10n.localRuntimeModeSource),
                    ),
                    DropdownMenuItem(
                      value: LocalRuntimeMode.release,
                      child: Text(l10n.localRuntimeModeRelease),
                    ),
                  ],
                  onChanged: _importing
                      ? null
                      : (value) {
                          if (value == null) return;
                          setState(() {
                            _runtimeMode = value;
                            if (value == LocalRuntimeMode.release &&
                                isRollingSelectionValue(_selectedTag ?? '')) {
                              _selectedTag =
                                  preferredTagForChannel(
                                    _catalog.tags,
                                    SourceChannel.stable,
                                  )?.name ??
                                  (_catalog.tags.isNotEmpty
                                      ? _catalog.tags.first.name
                                      : null);
                              _versionFieldGeneration++;
                            }
                          });
                        },
                ),
                const SizedBox(height: 8),
              ],
              if (_usesAndroidLocalRuntime)
                Text(
                  l10n.androidBuiltInPython,
                  style: theme.textTheme.bodySmall,
                )
              else if (_runtimeMode == LocalRuntimeMode.release)
                Text(
                  l10n.localRuntimeModeReleaseHint,
                  style: theme.textTheme.bodySmall,
                ),
              const SizedBox(height: 12),
              TextField(
                key: const Key('local-import-port'),
                controller: _portController,
                enabled: !_importing,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  labelText: l10n.localPortLabel,
                  helperText: l10n.importDataPortHint,
                ),
              ),
              const SizedBox(height: 12),
              _buildInstanceDirField(l10n),
              if (_targetNonEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  l10n.importDataTargetNonEmpty,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.error,
                  ),
                ),
              ],
              if (_importing) ...[
                const SizedBox(height: 12),
                if (_cancelling) const LocalDeploymentCancellingIndicator(),
                LocalDeploymentProgressView(progress: _deploymentProgress),
              ],
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(
                  _error!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.error,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const Key('local-import-cancel'),
          onPressed: _importing
              ? (_cancelling ? null : _cancelImport)
              : () => Navigator.of(context).pop(),
          child: _importing && _cancelling
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    const SizedBox(width: 6),
                    Text(l10n.localDeployCancelling),
                  ],
                )
              : Text(l10n.cancel),
        ),
        FilledButton(
          key: const Key('local-import-confirm'),
          onPressed: _loadingTags || _importing || _selectedTag == null
              ? null
              : _submit,
          child: _importing
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(l10n.importDataConfirm),
        ),
      ],
    );
  }

  List<DropdownMenuItem<String>> _buildVersionItems(AppLocalizations l10n) {
    final items = <DropdownMenuItem<String>>[];
    final sourceMode = _runtimeMode == LocalRuntimeMode.source;
    final pinnedCommit = _manifestPinnedCommit;
    if (sourceMode && pinnedCommit != null) {
      items.add(
        DropdownMenuItem(
          value: rollingPinnedSelectionValue(pinnedCommit),
          child: Text(rollingPinnedItemLabel(l10n, pinnedCommit)),
        ),
      );
    }
    final rolling = _catalog.rolling;
    if (sourceMode && rolling != null) {
      items.add(
        DropdownMenuItem(
          value: rollingVersionId,
          child: Text(rollingLatestItemLabel(l10n, rolling)),
        ),
      );
    }
    for (final tag in _catalog.tags) {
      items.add(
        DropdownMenuItem(
          value: tag.name,
          child: Text(
            tag.isPrerelease
                ? '${tag.name} · ${l10n.localBetaTagBadge}'
                : tag.name,
          ),
        ),
      );
    }
    return items;
  }

  Widget _buildTagField(AppLocalizations l10n, ThemeData theme) {
    if (_loadingTags) {
      return Row(
        children: [
          const SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(width: 8),
          Text(l10n.localTagsLoading),
        ],
      );
    }
    if (_tagsError != null) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Text(
              _tagsError!,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          ),
          TextButton(
            onPressed: _importing ? null : _loadTags,
            child: Text(l10n.localRetry),
          ),
        ],
      );
    }
    final items = _buildVersionItems(l10n);
    if (items.isEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(l10n.localUpdateNoTags),
          if (_catalog.rollingError != null)
            buildRollingErrorRow(
              context,
              detail: _catalog.rollingError!,
              onRetry: _importing ? null : _loadTags,
            ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        KeyedSubtree(
          key: const Key('local-import-tag-dropdown'),
          child: DropdownButtonFormField<String>(
            key: ValueKey('local-import-version-$_versionFieldGeneration'),
            initialValue: _selectedTag,
            isExpanded: true,
            style: theme.textTheme.bodyLarge,
            decoration: InputDecoration(labelText: l10n.localTagLabel),
            items: items,
            onChanged: _importing
                ? null
                : (value) => setState(() => _selectedTag = value),
          ),
        ),
        if (_catalog.rollingError != null)
          buildRollingErrorRow(
            context,
            detail: _catalog.rollingError!,
            onRetry: _importing ? null : _loadTags,
          ),
        if (_selectedTag == rollingVersionId &&
            _catalog.rolling != null &&
            _runtimeMode == LocalRuntimeMode.source)
          buildRollingHint(context, l10n.localRollingVersionHint),
      ],
    );
  }

  Widget _buildInstanceDirField(AppLocalizations l10n) {
    if (_usesAndroidLocalRuntime) {
      return TextField(
        key: const Key('local-import-instance-dir'),
        controller: _instanceDirController,
        readOnly: true,
        decoration: InputDecoration(labelText: l10n.localInstanceDirLabel),
      );
    }
    final defaultPath = _defaultInstanceDir;
    final canReset =
        defaultPath.isNotEmpty &&
        !p.equals(_instanceDirController.text.trim(), defaultPath);
    return TextField(
      key: const Key('local-import-instance-dir'),
      controller: _instanceDirController,
      readOnly: true,
      onTap: _importing ? null : _pickDirectory,
      decoration: InputDecoration(
        labelText: l10n.localInstanceDirLabel,
        suffixIcon: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (canReset)
              IconButton(
                key: const Key('local-import-instance-dir-reset'),
                tooltip: l10n.resetToDefaultDirectory,
                icon: const Icon(Icons.restore, size: 18),
                onPressed: _importing
                    ? null
                    : () async {
                        setState(() {
                          _instanceDirController.text = defaultPath;
                          _error = null;
                        });
                        await _updateTargetNonEmpty();
                      },
              ),
            IconButton(
              key: const Key('local-import-instance-dir-pick'),
              tooltip: l10n.chooseDirectory,
              icon: const Icon(Icons.folder_open_outlined, size: 20),
              onPressed: _importing ? null : _pickDirectory,
            ),
          ],
        ),
      ),
    );
  }
}
