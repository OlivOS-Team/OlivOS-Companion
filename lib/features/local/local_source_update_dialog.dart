import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/platform_capabilities.dart';
import '../../core/source_channel.dart';
import '../../data/local_environment.dart';
import '../../data/local_operation_cancellation.dart';
import '../../data/source_repository.dart';
import '../../l10n/app_localizations.dart';
import '../../models/instance_profile.dart';
import '../../models/local_deployment_progress.dart';
import '../../models/local_storage_settings.dart';
import '../../state/local_instances_provider.dart';
import '../../state/theme_mode_provider.dart';
import '../../widgets/local_deployment_progress_view.dart';

class LocalSourceUpdateDialog extends ConsumerStatefulWidget {
  const LocalSourceUpdateDialog({super.key, required this.profile});

  final InstanceProfile profile;

  @override
  ConsumerState<LocalSourceUpdateDialog> createState() =>
      _LocalSourceUpdateDialogState();
}

class _LocalSourceUpdateDialogState
    extends ConsumerState<LocalSourceUpdateDialog> {
  final _systemPythonController = TextEditingController();
  List<SourceTagInfo> _tags = const [];
  SourceChannel _channel = SourceChannel.stable;
  bool _loading = true;
  bool _updating = false;
  bool _cancelling = false;
  String? _error;
  LocalDeploymentProgress? _deploymentProgress;
  LocalOperationCancellation? _cancellation;
  String? _selectedTag;
  String _managedPython = defaultManagedPythonVersion;
  bool _useSystemPython = false;
  LocalRuntimeMode _runtimeMode = LocalRuntimeMode.source;

  @override
  void initState() {
    super.initState();
    _runtimeMode = widget.profile.local?.runtimeMode ?? LocalRuntimeMode.source;
    final pythonSelection = widget.profile.local?.python.trim() ?? '';
    final managedVersion = managedPythonVersion(pythonSelection);
    if (pythonSelection.isNotEmpty && managedVersion == null) {
      _useSystemPython = true;
      _systemPythonController.text = pythonSelection;
    } else if (managedVersion != null &&
        managedPythonVersions.contains(managedVersion)) {
      _managedPython = managedVersion;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load();
    });
  }

  @override
  void dispose() {
    _systemPythonController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final store = ref.read(settingsStoreProvider);
      final localSettings = await store.loadLocalStorageSettings();
      final network = await store.loadNetworkSettings();
      final allTags = await ref
          .read(sourceRepositoryProvider)
          .listTags(network: network);
      if (!mounted) return;
      final preferred = preferredTagForChannel(
        allTags,
        localSettings.sourceChannel,
      );
      setState(() {
        _loading = false;
        _channel = localSettings.sourceChannel;
        _tags = allTags;
        _selectedTag =
            preferred?.name ?? (allTags.isNotEmpty ? allTags.first.name : null);
      });
    } catch (error) {
      if (!mounted) return;
      final l10n = AppLocalizations.of(context);
      setState(() {
        _loading = false;
        _error = l10n.localUpdateFailed('$error');
      });
    }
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
              : managedPythonTag(_managedPython));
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
      _error = null;
      _deploymentProgress = null;
    });
    try {
      await ref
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
      if (mounted) Navigator.of(context).pop(tag);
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

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final currentTag = widget.profile.local?.tag ?? '';
    final currentMode =
        widget.profile.local?.runtimeMode ?? LocalRuntimeMode.source;
    final description = usesAndroidLocalRuntime
        ? l10n.localUpdateAndroidDescription
        : _runtimeMode != currentMode
        ? l10n.localUpdateModeSwitchDescription
        : _runtimeMode == LocalRuntimeMode.release
        ? l10n.localUpdateReleaseDescription
        : l10n.localUpdateSourceDescription;
    return AlertDialog(
      title: Text(l10n.localUpdateSourceTitle(widget.profile.name)),
      content: SizedBox(
        width: 480,
        child: _loading
            ? const SizedBox(
                height: 100,
                child: Center(child: CircularProgressIndicator()),
              )
            : SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(description, style: theme.textTheme.bodySmall),
                    const SizedBox(height: 8),
                    Text(
                      l10n.localCurrentTag(currentTag),
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      _channel == SourceChannel.beta
                          ? l10n.sourceChannelBeta
                          : l10n.sourceChannelStable,
                      style: theme.textTheme.labelSmall,
                    ),
                    const SizedBox(height: 12),
                    if (_tags.isEmpty && _error == null)
                      Text(l10n.localUpdateNoTags)
                    else if (_tags.isNotEmpty)
                      DropdownButtonFormField<String>(
                        key: const Key('local-update-tag-dropdown'),
                        initialValue: _selectedTag,
                        isExpanded: true,
                        style: theme.textTheme.bodyLarge,
                        decoration: InputDecoration(
                          labelText: l10n.localTagLabel,
                        ),
                        items: [
                          for (final tag in _tags)
                            DropdownMenuItem(
                              value: tag.name,
                              child: Text(
                                tag.isPrerelease
                                    ? '${tag.name} · ${l10n.localBetaTagBadge}'
                                    : tag.name,
                              ),
                            ),
                        ],
                        onChanged: _updating
                            ? null
                            : (value) => setState(() => _selectedTag = value),
                      ),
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
                                if (value != null) {
                                  setState(() => _runtimeMode = value);
                                }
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
                      DropdownButtonFormField<String>(
                        key: const Key('local-update-python-dropdown'),
                        initialValue: _managedPython,
                        isExpanded: true,
                        style: theme.textTheme.bodyLarge,
                        decoration: InputDecoration(
                          labelText: l10n.localPythonLabel,
                        ),
                        items: [
                          for (final version in managedPythonVersions)
                            DropdownMenuItem(
                              value: version,
                              child: Text(l10n.localManagedPython(version)),
                            ),
                        ],
                        onChanged: _updating || _useSystemPython
                            ? null
                            : (value) {
                                if (value != null) {
                                  setState(() => _managedPython = value);
                                }
                              },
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
                      Text(
                        _error!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.error,
                        ),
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
          onPressed: _loading || _updating || _selectedTag == null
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
