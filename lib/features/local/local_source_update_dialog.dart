import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/local_instance_paths.dart';
import '../../core/platform_capabilities.dart';
import '../../core/source_channel.dart';
import '../../core/source_version.dart';
import '../../data/local_environment.dart';
import '../../data/local_operation_cancellation.dart';
import '../../data/pypy_runtime.dart';
import '../../data/source_repository.dart';
import '../../l10n/app_localizations.dart';
import '../../models/instance_profile.dart';
import '../../models/local_deployment_progress.dart';
import '../../models/local_storage_settings.dart';
import '../../state/local_instances_provider.dart';
import '../../state/theme_mode_provider.dart';
import '../../widgets/local_deployment_progress_view.dart';
import 'local_version_support.dart';

class LocalSourceUpdateDialog extends ConsumerStatefulWidget {
  const LocalSourceUpdateDialog({
    super.key,
    required this.profile,
    this.initialCatalog,
    this.initialChannel,
  });

  final InstanceProfile profile;

  /// Catalog already fetched by the background update check, shown
  /// immediately while the dialog refreshes it in the background.
  final SourceVersionCatalog? initialCatalog;

  /// Update channel captured together with [initialCatalog].
  final SourceChannel? initialChannel;

  @override
  ConsumerState<LocalSourceUpdateDialog> createState() =>
      _LocalSourceUpdateDialogState();
}

class _LocalSourceUpdateDialogState
    extends ConsumerState<LocalSourceUpdateDialog> {
  static const _loadTimeout = Duration(seconds: 30);

  final _systemPythonController = TextEditingController();
  SourceVersionCatalog _catalog = const SourceVersionCatalog(tags: []);
  int _versionFieldGeneration = 0;
  SourceChannel _channel = SourceChannel.stable;
  bool _loading = true;
  bool _loadingError = false;
  bool _updating = false;
  bool _cancelling = false;
  String? _error;
  LocalDeploymentProgress? _deploymentProgress;
  LocalOperationCancellation? _cancellation;
  LocalOperationCancellation? _loadCancellation;
  String? _selectedTag;
  String _managedPython = defaultManagedPythonVersion;
  String _managedPypy = defaultManagedPypyVersion;
  PythonRuntimeKind _pythonRuntime = PythonRuntimeKind.cpython;
  bool _useSystemPython = false;
  LocalRuntimeMode _runtimeMode = LocalRuntimeMode.source;

  @override
  void initState() {
    super.initState();
    _runtimeMode = widget.profile.local?.runtimeMode ?? LocalRuntimeMode.source;
    final pythonSelection = widget.profile.local?.python.trim() ?? '';
    final managedVersion = managedPythonVersion(pythonSelection);
    final managedPypy = managedPypyVersion(pythonSelection);
    if (pythonSelection.isNotEmpty &&
        managedVersion == null &&
        managedPypy == null) {
      _useSystemPython = true;
      _systemPythonController.text = pythonSelection;
      final config = widget.profile.local;
      if (config != null && venvUsesPypySync(LocalInstancePaths(config))) {
        _pythonRuntime = PythonRuntimeKind.pypy;
      }
    } else if (managedVersion != null &&
        managedPythonVersions.contains(managedVersion)) {
      _managedPython = managedVersion;
    } else if (managedPypy != null &&
        managedPypyVersions.contains(managedPypy)) {
      _pythonRuntime = PythonRuntimeKind.pypy;
      _managedPypy = managedPypy;
    }
    final initialCatalog = widget.initialCatalog;
    if (initialCatalog != null) {
      _catalog = initialCatalog;
      _channel = widget.initialChannel ?? SourceChannel.stable;
      _loading = false;
      _selectedTag = _defaultSelectionFor(
        initialCatalog,
        _channel,
        _runtimeMode,
      );
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load(silent: initialCatalog != null);
    });
  }

  @override
  void dispose() {
    _loadCancellation?.cancel();
    _loadCancellation = null;
    _systemPythonController.dispose();
    super.dispose();
  }

  Future<void> _load({bool silent = false}) async {
    _loadCancellation?.cancel();
    final cancellation = LocalOperationCancellation();
    _loadCancellation = cancellation;
    setState(() {
      if (!silent) _loading = true;
      _loadingError = false;
      _error = null;
    });
    try {
      final store = ref.read(settingsStoreProvider);
      final localSettings = await store.loadLocalStorageSettings();
      final network = await store.loadNetworkSettings();
      final catalog = await ref
          .read(sourceRepositoryProvider)
          .listVersions(network: network, cancellation: cancellation)
          .timeout(_loadTimeout);
      if (!mounted || cancellation.isCancelled) return;
      final current = _selectedTag;
      final selected =
          current != null &&
              _selectionAvailableFor(catalog, _runtimeMode, current)
          ? current
          : _defaultSelectionFor(
              catalog,
              localSettings.sourceChannel,
              _runtimeMode,
            );
      setState(() {
        _loading = false;
        _loadingError = false;
        _channel = localSettings.sourceChannel;
        _catalog = catalog;
        _selectedTag = selected;
      });
    } on TimeoutException {
      cancellation.cancel();
      if (!mounted || _loadCancellation != cancellation) return;
      final l10n = AppLocalizations.of(context);
      setState(() {
        _loading = false;
        _loadingError = true;
        _error = l10n.localUpdateLoadTimeout;
      });
    } on LocalInstanceCancelledException {
      // Superseded by a newer load or dismissed dialog.
    } catch (error) {
      if (!mounted || _loadCancellation != cancellation) return;
      final l10n = AppLocalizations.of(context);
      setState(() {
        _loading = false;
        _loadingError = true;
        _error = l10n.localTagsFailed('$error');
      });
    }
  }

  bool get _currentIsRolling => widget.profile.local?.isRollingVersion == true;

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
    var selected = _currentIsRolling && catalog.rolling != null
        ? rollingVersionId
        : preferredVersionOrFallback(catalog, channel);
    if (mode == LocalRuntimeMode.release &&
        isRollingSelectionValue(selected ?? '')) {
      selected =
          preferredTagForChannel(catalog.tags, SourceChannel.stable)?.name ??
          (catalog.tags.isNotEmpty ? catalog.tags.first.name : null);
    }
    return selected;
  }

  String get _managedPythonSelection => _pythonRuntime == PythonRuntimeKind.pypy
      ? managedPypyTag(_managedPypy)
      : managedPythonTag(_managedPython);

  bool get _pythonChanged {
    if (_runtimeMode == LocalRuntimeMode.release || usesAndroidLocalRuntime) {
      return false;
    }
    final current = widget.profile.local?.python.trim() ?? '';
    final selection = _useSystemPython
        ? _systemPythonController.text.trim()
        : _managedPythonSelection;
    return selection != current;
  }

  bool get _isNoOpSelection {
    final config = widget.profile.local;
    if (config == null || !config.isRollingVersion) return false;
    final head = _catalog.rolling;
    if (_selectedTag != rollingVersionId || head == null) return false;
    if (config.commitSha != head.commitSha) return false;
    final currentMode =
        widget.profile.local?.runtimeMode ?? LocalRuntimeMode.source;
    return !_pythonChanged && _runtimeMode == currentMode;
  }

  Future<void> _update() async {
    final tag = _selectedTag;
    if (tag == null) return;
    final l10n = AppLocalizations.of(context);
    final isRelease = _runtimeMode == LocalRuntimeMode.release;
    final pythonSelection = isRelease || usesAndroidLocalRuntime
        ? null
        : (_useSystemPython
              ? _systemPythonController.text.trim()
              : _managedPythonSelection);
    if (!isRelease &&
        !usesAndroidLocalRuntime &&
        _useSystemPython &&
        (pythonSelection == null || pythonSelection.isEmpty)) {
      setState(() => _error = l10n.localSystemPythonPath);
      return;
    }
    final cancellation = LocalOperationCancellation();
    setState(() {
      _updating = true;
      _cancelling = false;
      _cancellation = cancellation;
      _loadingError = false;
      _error = null;
      _deploymentProgress = null;
    });
    try {
      final result = await ref
          .read(localInstanceStatesProvider.notifier)
          .updateSource(
            profile: widget.profile,
            tag: tag,
            pythonSelection: pythonSelection,
            runtimeMode: _runtimeMode,
            cancellation: cancellation,
            onProgress: (progress) {
              if (mounted) {
                setState(() => _deploymentProgress = progress);
              }
            },
          );
      if (mounted) Navigator.of(context).pop(result);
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
        _updating = false;
        _cancelling = false;
        _cancellation = null;
        _error = l10n.localUpdateFailed('$error');
      });
    }
  }

  void _cancelUpdate() {
    if (_cancelling) return;
    _cancellation?.cancel();
    setState(() => _cancelling = true);
  }

  String _channelLabel(AppLocalizations l10n) {
    return switch (_channel) {
      SourceChannel.stable => l10n.sourceChannelStable,
      SourceChannel.beta => l10n.sourceChannelBeta,
      SourceChannel.rolling => l10n.sourceChannelRolling,
    };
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

  List<Widget> _buildVersionNotices(
    BuildContext context,
    AppLocalizations l10n,
  ) {
    final widgets = <Widget>[];
    if (_catalog.rollingError != null) {
      widgets.add(
        buildRollingErrorRow(
          context,
          detail: _catalog.rollingError!,
          onRetry: _updating ? null : _load,
        ),
      );
    }
    final head = _catalog.rolling;
    if (_selectedTag == rollingVersionId &&
        head != null &&
        _runtimeMode == LocalRuntimeMode.source) {
      final currentCommit = widget.profile.local?.commitSha?.trim() ?? '';
      if (_currentIsRolling && currentCommit.isNotEmpty) {
        if (currentCommit == head.commitSha) {
          widgets.add(buildRollingHint(context, l10n.localRollingUpToDate));
        } else {
          widgets.add(
            buildRollingHint(
              context,
              l10n.localRollingUpdateAvailable(
                shortCommitSha(currentCommit),
                head.shortSha,
              ),
            ),
          );
        }
      } else {
        widgets.add(buildRollingHint(context, l10n.localRollingVersionHint));
      }
    }
    return widgets;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final currentTag = widget.profile.local?.tag ?? '';
    final currentCommitSha = widget.profile.local?.commitSha;
    final currentLabel = localVersionDisplayLabel(
      l10n,
      tag: currentTag,
      commitSha: currentCommitSha,
    );
    final currentMode =
        widget.profile.local?.runtimeMode ?? LocalRuntimeMode.source;
    final description = usesAndroidLocalRuntime
        ? l10n.localUpdateAndroidDescription
        : _runtimeMode != currentMode
        ? l10n.localUpdateModeSwitchDescription
        : _runtimeMode == LocalRuntimeMode.release
        ? l10n.localUpdateReleaseDescription
        : l10n.localUpdateSourceDescription;
    final versionItems = _buildVersionItems(l10n);
    return AlertDialog(
      title: Text(l10n.localUpdateSourceTitle(widget.profile.name)),
      content: SizedBox(
        width: 480,
        child: _loading
            ? SizedBox(
                height: 100,
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const CircularProgressIndicator(),
                      const SizedBox(height: 12),
                      Text(
                        l10n.localTagsLoading,
                        style: theme.textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
              )
            : SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(description, style: theme.textTheme.bodySmall),
                    const SizedBox(height: 8),
                    Text(
                      l10n.localCurrentTag(currentLabel),
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      _channelLabel(l10n),
                      style: theme.textTheme.labelSmall,
                    ),
                    const SizedBox(height: 12),
                    if (versionItems.isEmpty && _catalog.rollingError == null)
                      Text(l10n.localUpdateNoTags)
                    else if (versionItems.isNotEmpty)
                      KeyedSubtree(
                        key: const Key('local-update-tag-dropdown'),
                        child: DropdownButtonFormField<String>(
                          key: ValueKey(
                            'local-update-version-$_versionFieldGeneration',
                          ),
                          initialValue: _selectedTag,
                          isExpanded: true,
                          style: theme.textTheme.bodyLarge,
                          decoration: InputDecoration(
                            labelText: l10n.localTagLabel,
                          ),
                          items: versionItems,
                          onChanged: _updating
                              ? null
                              : (value) => setState(() => _selectedTag = value),
                        ),
                      ),
                    ..._buildVersionNotices(context, l10n),
                    const SizedBox(height: 12),
                    if (localReleaseAssetsSupported &&
                        !usesAndroidLocalRuntime) ...[
                      DropdownButtonFormField<LocalRuntimeMode>(
                        key: const Key('local-update-runtime-mode-dropdown'),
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
                        onChanged: _updating
                            ? null
                            : (value) {
                                if (value == null) return;
                                setState(() {
                                  _runtimeMode = value;
                                  if (value == LocalRuntimeMode.release &&
                                      isRollingSelectionValue(
                                        _selectedTag ?? '',
                                      )) {
                                    _selectedTag = _defaultSelectionFor(
                                      _catalog,
                                      SourceChannel.stable,
                                      LocalRuntimeMode.release,
                                    );
                                    _versionFieldGeneration++;
                                  }
                                });
                              },
                      ),
                      const SizedBox(height: 8),
                    ],
                    if (usesAndroidLocalRuntime)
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
                        key: const Key('local-update-python-runtime-dropdown'),
                        initialValue: _pythonRuntime,
                        isExpanded: true,
                        style: theme.textTheme.bodyLarge,
                        decoration: InputDecoration(
                          labelText: l10n.localPythonLabel,
                        ),
                        items: [
                          DropdownMenuItem(
                            value: PythonRuntimeKind.cpython,
                            child: Text(l10n.localPythonRuntimeCpython),
                          ),
                          if (localPypySupported ||
                              _pythonRuntime == PythonRuntimeKind.pypy)
                            DropdownMenuItem(
                              value: PythonRuntimeKind.pypy,
                              child: Text(l10n.localPythonRuntimePypy),
                            ),
                        ],
                        onChanged: _updating || _useSystemPython
                            ? null
                            : (value) {
                                if (value == null) return;
                                setState(() => _pythonRuntime = value);
                              },
                      ),
                      const SizedBox(height: 8),
                      KeyedSubtree(
                        key: const Key('local-update-python-dropdown'),
                        child: DropdownButtonFormField<String>(
                          key: ValueKey(
                            'local-update-python-version-${_pythonRuntime.name}',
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
                          onChanged: _updating || _useSystemPython
                              ? null
                              : (value) {
                                  if (value == null) return;
                                  setState(() {
                                    if (_pythonRuntime ==
                                        PythonRuntimeKind.pypy) {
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
                        onChanged: _updating
                            ? null
                            : (value) =>
                                  setState(() => _useSystemPython = value),
                      ),
                      if (_useSystemPython)
                        TextField(
                          key: const Key('local-update-system-python'),
                          controller: _systemPythonController,
                          decoration: InputDecoration(
                            labelText: l10n.localSystemPythonPath,
                          ),
                        ),
                    ],
                    if (_updating) ...[
                      const SizedBox(height: 12),
                      if (_cancelling)
                        const LocalDeploymentCancellingIndicator(),
                      LocalDeploymentProgressView(
                        progress: _deploymentProgress,
                      ),
                    ],
                    if (_error != null) ...[
                      const SizedBox(height: 8),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          Expanded(
                            child: Text(
                              _error!,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.error,
                              ),
                            ),
                          ),
                          if (_loadingError && !_updating)
                            TextButton(
                              key: const Key('local-update-load-retry'),
                              onPressed: _load,
                              child: Text(l10n.localRetry),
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
          key: const Key('local-update-cancel'),
          onPressed: _updating
              ? (_cancelling ? null : _cancelUpdate)
              : () => Navigator.of(context).pop(),
          child: _updating && _cancelling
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
          onPressed:
              _loading || _updating || _selectedTag == null || _isNoOpSelection
              ? null
              : _update,
          child: _updating
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(l10n.localUpdateAction),
        ),
      ],
    );
  }
}
