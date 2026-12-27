import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../../core/local_paths.dart';
import '../../core/platform_capabilities.dart';
import '../../core/source_channel.dart';
import '../../core/source_version.dart';
import '../../data/local_environment.dart';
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

class LocalInstanceRenameDialog extends StatefulWidget {
  const LocalInstanceRenameDialog({super.key, required this.initialName});

  final String initialName;

  @override
  State<LocalInstanceRenameDialog> createState() =>
      _LocalInstanceRenameDialogState();
}

class _LocalInstanceRenameDialogState extends State<LocalInstanceRenameDialog> {
  late final TextEditingController _nameController;
  String? _error;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.initialName);
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  void _submit() {
    final l10n = AppLocalizations.of(context);
    final name = _nameController.text.trim();
    if (name.isEmpty) {
      setState(() => _error = l10n.localRenameEmptyError);
      return;
    }
    if (name == widget.initialName.trim()) {
      Navigator.of(context).pop();
      return;
    }
    Navigator.of(context).pop(name);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(l10n.localRenameTitle),
      content: SizedBox(
        width: 420,
        child: TextField(
          key: const Key('local-rename-field'),
          controller: _nameController,
          autofocus: true,
          decoration: InputDecoration(
            labelText: l10n.localRenameFieldLabel,
            errorText: _error,
          ),
          textInputAction: TextInputAction.done,
          onChanged: (_) {
            if (_error != null) setState(() => _error = null);
          },
          onSubmitted: (_) => _submit(),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          key: const Key('local-rename-confirm'),
          onPressed: _submit,
          child: Text(l10n.localRenameAction),
        ),
      ],
    );
  }
}

class LocalInstanceCreateDialog extends ConsumerStatefulWidget {
  const LocalInstanceCreateDialog({super.key, this.androidRuntimeOverride});

  final bool? androidRuntimeOverride;

  @override
  ConsumerState<LocalInstanceCreateDialog> createState() =>
      _LocalInstanceCreateDialogState();
}

class _LocalInstanceCreateDialogState
    extends ConsumerState<LocalInstanceCreateDialog> {
  final _nameController = TextEditingController();
  final _portController = TextEditingController();
  final _instanceDirController = TextEditingController();
  final _systemPythonController = TextEditingController();
  final String _instanceId = const Uuid().v4();

  SourceVersionCatalog _catalog = const SourceVersionCatalog(tags: []);
  bool _loadingTags = true;
  String? _tagsError;
  String? _selectedTag;
  int _versionFieldGeneration = 0;
  String _managedPython = defaultManagedPythonVersion;
  String _managedPypy = defaultManagedPypyVersion;
  PythonRuntimeKind _pythonRuntime = PythonRuntimeKind.cpython;
  bool _useSystemPython = false;
  LocalRuntimeMode _runtimeMode = LocalRuntimeMode.source;
  String _defaultInstanceDir = '';
  bool _existingAuthDetected = false;

  bool _creating = false;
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
    _loadInstanceDirDefault();
    _loadTags();
  }

  Future<void> _loadInstanceDirDefault() async {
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
        _existingAuthDetected = _directoryHasExistingAuth(
          _instanceDirController.text,
        );
      });
    } catch (_) {
      // Fall back to the directory computed by the service on creation.
    }
  }

  bool _directoryHasExistingAuth(String directory) {
    final trimmed = directory.trim();
    if (trimmed.isEmpty) return false;
    try {
      return File(p.join(trimmed, 'data', 'conf', 'webui_auth.json'))
          .existsSync();
    } catch (_) {
      return false;
    }
  }

  Future<void> _pickInstanceDir() async {
    if (_creating || _pickingDirectory) return;
    _pickingDirectory = true;
    try {
      final selected = await ref
          .read(directoryPickerProvider)
          .call(initialDirectory: _instanceDirController.text.trim());
      if (!mounted || selected == null || selected.trim().isEmpty) return;
      setState(() {
        _instanceDirController.text = selected.trim();
        _existingAuthDetected = _directoryHasExistingAuth(
          _instanceDirController.text,
        );
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = AppLocalizations.of(context).directoryPickFailed('$error');
      });
    } finally {
      _pickingDirectory = false;
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _portController.dispose();
    _instanceDirController.dispose();
    _systemPythonController.dispose();
    super.dispose();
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
      final current = _selectedTag;
      final selected =
          current != null &&
              _selectionAvailableFor(catalog, _runtimeMode, current)
          ? current
          : _defaultSelectionFor(
              catalog,
              localStorage.sourceChannel,
              _runtimeMode,
            );
      setState(() {
        _catalog = catalog;
        _loadingTags = false;
        _selectedTag = selected;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loadingTags = false;
        _tagsError = '$error';
      });
    }
  }

  bool _selectionAvailableFor(
    SourceVersionCatalog catalog,
    LocalRuntimeMode mode,
    String value,
  ) {
    if (value == rollingVersionId) {
      return mode == LocalRuntimeMode.source && catalog.rolling != null;
    }
    return catalog.tags.any((tag) => tag.name == value);
  }

  String? _defaultSelectionFor(
    SourceVersionCatalog catalog,
    SourceChannel channel,
    LocalRuntimeMode mode,
  ) {
    var selected = preferredVersionOrFallback(catalog, channel);
    if (mode == LocalRuntimeMode.release &&
        isRollingSelectionValue(selected ?? '')) {
      selected =
          preferredTagForChannel(catalog.tags, SourceChannel.stable)?.name ??
          (catalog.tags.isNotEmpty ? catalog.tags.first.name : null);
    }
    return selected;
  }

  Future<void> _create() async {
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
    final isRelease = _runtimeMode == LocalRuntimeMode.release;
    final pythonSelection = isRelease
        ? ''
        : (_useSystemPython
              ? _systemPythonController.text.trim()
              : (_pythonRuntime == PythonRuntimeKind.pypy
                    ? managedPypyTag(_managedPypy)
                    : managedPythonTag(_managedPython)));
    if (!isRelease && pythonSelection.isEmpty) {
      setState(() => _error = l10n.localSystemPythonPath);
      return;
    }

    final cancellation = LocalOperationCancellation();
    setState(() {
      _creating = true;
      _cancelling = false;
      _cancellation = cancellation;
      _error = null;
      _deploymentProgress = null;
    });
    try {
      final creation = await ref
          .read(localInstanceStatesProvider.notifier)
          .createAndSave(
            instanceId: _instanceId,
            name: _nameController.text,
            tag: tag,
            pythonSelection: pythonSelection,
            runtimeMode: _runtimeMode,
            port: port,
            instanceDir: _instanceDirController.text.trim().isEmpty
                ? null
                : _instanceDirController.text.trim(),
            cancellation: cancellation,
            onProgress: (progress) {
              if (mounted) {
                setState(() => _deploymentProgress = progress);
              }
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
        _creating = false;
        _cancelling = false;
        _cancellation = null;
        _error = l10n.localCreateFailed('$error');
      });
    }
  }

  void _cancelCreate() {
    if (_cancelling) return;
    _cancellation?.cancel();
    setState(() => _cancelling = true);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return AlertDialog(
      title: Text(l10n.localCreateTitle),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                _runtimeMode == LocalRuntimeMode.release
                    ? l10n.localCreateReleaseDescription
                    : l10n.localCreateDescription,
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _nameController,
                decoration: InputDecoration(labelText: l10n.localNameLabel),
                textInputAction: TextInputAction.next,
              ),
              const SizedBox(height: 12),
              _buildTagField(l10n),
              const SizedBox(height: 12),
              if (localReleaseAssetsSupported && !_usesAndroidLocalRuntime) ...[
                DropdownButtonFormField<LocalRuntimeMode>(
                  key: const Key('local-runtime-mode-dropdown'),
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
                  onChanged: _creating
                      ? null
                      : (value) {
                          if (value != null) {
                            setState(() {
                              _runtimeMode = value;
                              if (value == LocalRuntimeMode.release &&
                                  isRollingSelectionValue(_selectedTag ?? '')) {
                                _selectedTag = _defaultSelectionFor(
                                  _catalog,
                                  SourceChannel.stable,
                                  LocalRuntimeMode.release,
                                );
                                _versionFieldGeneration++;
                              }
                            });
                          }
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
                )
              else ...[
                DropdownButtonFormField<PythonRuntimeKind>(
                  key: const Key('local-python-runtime-dropdown'),
                  initialValue: _pythonRuntime,
                  isExpanded: true,
                  style: theme.textTheme.bodyLarge,
                  decoration: InputDecoration(labelText: l10n.localPythonLabel),
                  items: [
                    DropdownMenuItem(
                      value: PythonRuntimeKind.cpython,
                      child: Text(l10n.localPythonRuntimeCpython),
                    ),
                    if (localPypySupported)
                      DropdownMenuItem(
                        value: PythonRuntimeKind.pypy,
                        child: Text(l10n.localPythonRuntimePypy),
                      ),
                  ],
                  onChanged: _creating || _useSystemPython
                      ? null
                      : (value) {
                          if (value == null) return;
                          setState(() => _pythonRuntime = value);
                        },
                ),
                const SizedBox(height: 8),
                KeyedSubtree(
                  key: const Key('local-python-dropdown'),
                  child: DropdownButtonFormField<String>(
                    key: ValueKey(
                      'local-python-version-${_pythonRuntime.name}',
                    ),
                    initialValue: _pythonRuntime == PythonRuntimeKind.pypy
                        ? _managedPypy
                        : _managedPython,
                    isExpanded: true,
                    style: theme.textTheme.bodyLarge,
                    decoration: InputDecoration(
                      labelText: l10n.localRuntimeVersionLabel,
                    ),
                    items: [
                      if (_pythonRuntime == PythonRuntimeKind.pypy)
                        for (final version in managedPypyVersions)
                          DropdownMenuItem(
                            value: version,
                            child: Text(l10n.localManagedPypy(version)),
                          )
                      else
                        for (final version in managedPythonVersions)
                          DropdownMenuItem(
                            value: version,
                            child: Text(l10n.localManagedPython(version)),
                          ),
                    ],
                    onChanged: _creating || _useSystemPython
                        ? null
                        : (value) {
                            if (value == null) return;
                            setState(() {
                              if (_pythonRuntime == PythonRuntimeKind.pypy) {
                                _managedPypy = value;
                              } else {
                                _managedPython = value;
                              }
                            });
                          },
                  ),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(l10n.localUseSystemPython),
                  value: _useSystemPython,
                  onChanged: _creating
                      ? null
                      : (value) => setState(() => _useSystemPython = value),
                ),
                if (_useSystemPython) ...[
                  const SizedBox(height: 4),
                  TextField(
                    controller: _systemPythonController,
                    decoration: InputDecoration(
                      labelText: l10n.localSystemPythonPath,
                    ),
                  ),
                ],
              ],
              const SizedBox(height: 12),
              TextField(
                controller: _portController,
                decoration: InputDecoration(labelText: l10n.localPortLabel),
                keyboardType: TextInputType.number,
              ),
              const SizedBox(height: 12),
              _buildInstanceDirField(l10n),
              if (_existingAuthDetected) ...[
                const SizedBox(height: 6),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.info_outline,
                      size: 16,
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        l10n.localTakeoverResetHint,
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                  ],
                ),
              ],
              if (_creating) ...[
                const SizedBox(height: 12),
                if (_cancelling) const LocalDeploymentCancellingIndicator(),
                LocalDeploymentProgressView(progress: _deploymentProgress),
              ],
              if (_error != null) ...[
                const SizedBox(height: 8),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.error_outline, size: 16, color: scheme.error),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        _error!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.error,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const Key('local-create-cancel'),
          onPressed: _creating
              ? (_cancelling ? null : _cancelCreate)
              : () => Navigator.of(context).pop(),
          child: _creating && _cancelling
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
          onPressed: _creating || _loadingTags || _selectedTag == null
              ? null
              : _create,
          child: _creating
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(l10n.localCreateAction),
        ),
      ],
    );
  }

  Widget _buildInstanceDirField(AppLocalizations l10n) {
    if (_usesAndroidLocalRuntime) {
      return TextField(
        key: const Key('local-instance-dir'),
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
      key: const Key('local-instance-dir'),
      controller: _instanceDirController,
      readOnly: true,
      onTap: _creating ? null : _pickInstanceDir,
      decoration: InputDecoration(
        labelText: l10n.localInstanceDirLabel,
        suffixIcon: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (canReset)
              IconButton(
                key: const Key('local-instance-dir-reset'),
                tooltip: l10n.resetToDefaultDirectory,
                icon: const Icon(Icons.restore, size: 18),
                onPressed: _creating
                    ? null
                    : () => setState(() {
                        _instanceDirController.text = defaultPath;
                        _existingAuthDetected = _directoryHasExistingAuth(
                          defaultPath,
                        );
                      }),
              ),
            IconButton(
              key: const Key('local-instance-dir-pick'),
              tooltip: l10n.chooseDirectory,
              icon: const Icon(Icons.folder_open_outlined, size: 20),
              onPressed: _creating ? null : _pickInstanceDir,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTagField(AppLocalizations l10n) {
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
              l10n.localTagsFailed(_tagsError!),
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: Theme.of(context).colorScheme.error),
            ),
          ),
          TextButton(
            onPressed: _creating ? null : _loadTags,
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
              onRetry: _creating ? null : _loadTags,
            ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        KeyedSubtree(
          key: const Key('local-create-tag-dropdown'),
          child: DropdownButtonFormField<String>(
            key: ValueKey('local-create-version-$_versionFieldGeneration'),
            initialValue: _selectedTag,
            isExpanded: true,
            style: Theme.of(context).textTheme.bodyLarge,
            decoration: InputDecoration(labelText: l10n.localTagLabel),
            items: items,
            onChanged: _creating
                ? null
                : (value) => setState(() => _selectedTag = value),
          ),
        ),
        if (_catalog.rollingError != null)
          buildRollingErrorRow(
            context,
            detail: _catalog.rollingError!,
            onRetry: _creating ? null : _loadTags,
          ),
        if (_selectedTag == rollingVersionId &&
            _catalog.rolling != null &&
            _runtimeMode == LocalRuntimeMode.source)
          buildRollingHint(context, l10n.localRollingVersionHint),
      ],
    );
  }

  List<DropdownMenuItem<String>> _buildVersionItems(AppLocalizations l10n) {
    final items = <DropdownMenuItem<String>>[];
    final rolling = _catalog.rolling;
    if (_runtimeMode == LocalRuntimeMode.source && rolling != null) {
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
}
