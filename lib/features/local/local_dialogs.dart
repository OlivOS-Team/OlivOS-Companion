import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../core/app_paths.dart';
import '../../data/source_repository.dart';
import '../../l10n/app_localizations.dart';
import '../../models/local_storage_settings.dart';
import '../../models/network_settings.dart';
import '../../state/local_instances_provider.dart';
import '../../state/local_settings_provider.dart';
import '../../state/theme_mode_provider.dart';

const _managedPythonVersions = ['3.10', '3.11', '3.12', '3.13'];

class LocalInstanceCreateDialog extends ConsumerStatefulWidget {
  const LocalInstanceCreateDialog({super.key});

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

  List<SourceTagInfo> _tags = const [];
  bool _loadingTags = true;
  String? _tagsError;
  String? _selectedTag;
  String _managedPython = '3.11';
  bool _useSystemPython = false;

  bool _creating = false;
  String? _progress;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadTags();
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
      final tags = await ref.read(sourceRepositoryProvider).listTags();
      if (!mounted) return;
      final stable = tags.where((tag) => !tag.isPrerelease).toList();
      setState(() {
        _tags = tags;
        _loadingTags = false;
        _selectedTag =
            _selectedTag ??
            (stable.isNotEmpty
                ? stable.first.name
                : (tags.isNotEmpty ? tags.first.name : null));
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loadingTags = false;
        _tagsError = '$error';
      });
    }
  }

  Future<void> _create() async {
    final l10n = AppLocalizations.of(context);
    final tag = _selectedTag;
    if (tag == null) {
      setState(() => _error = l10n.localTagsLoading);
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
    final pythonSelection = _useSystemPython
        ? _systemPythonController.text.trim()
        : 'managed:$_managedPython';
    if (pythonSelection.isEmpty) {
      setState(() => _error = l10n.localSystemPythonPath);
      return;
    }

    setState(() {
      _creating = true;
      _error = null;
      _progress = l10n.localPreparingInstance;
    });
    try {
      final creation = await ref
          .read(localInstanceStatesProvider.notifier)
          .createAndSave(
            name: _nameController.text,
            tag: tag,
            pythonSelection: pythonSelection,
            port: port,
            instanceDir: _instanceDirController.text.trim().isEmpty
                ? null
                : _instanceDirController.text.trim(),
            onProgress: (message) {
              if (mounted) setState(() => _progress = message);
            },
          );
      if (mounted) Navigator.of(context).pop(creation.profile);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _creating = false;
        _error = l10n.localCreateFailed('$error');
      });
    }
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
                l10n.localCreateDescription,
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
              DropdownButtonFormField<String>(
                initialValue: _managedPython,
                decoration: InputDecoration(labelText: l10n.localPythonLabel),
                items: [
                  for (final version in _managedPythonVersions)
                    DropdownMenuItem(
                      value: version,
                      child: Text(l10n.localManagedPython(version)),
                    ),
                ],
                onChanged: _creating || _useSystemPython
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
              const SizedBox(height: 12),
              TextField(
                controller: _portController,
                decoration: InputDecoration(labelText: l10n.localPortLabel),
                keyboardType: TextInputType.number,
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _instanceDirController,
                decoration: InputDecoration(
                  labelText: l10n.localInstanceDirLabel,
                  hintText: l10n.localLeaveEmptyForDefault,
                ),
              ),
              if (_progress != null && _creating) ...[
                const SizedBox(height: 12),
                Row(
                  children: [
                    const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(_progress!, style: theme.textTheme.bodySmall),
                    ),
                  ],
                ),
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
          onPressed: _creating ? null : () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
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
    return DropdownButtonFormField<String>(
      initialValue: _selectedTag,
      decoration: InputDecoration(labelText: l10n.localTagLabel),
      items: [
        for (final tag in _tags)
          DropdownMenuItem(value: tag.name, child: Text(tag.name)),
      ],
      onChanged: _creating
          ? null
          : (value) => setState(() => _selectedTag = value),
    );
  }
}

class LocalSettingsDialog extends ConsumerStatefulWidget {
  const LocalSettingsDialog({super.key});

  @override
  ConsumerState<LocalSettingsDialog> createState() =>
      _LocalSettingsDialogState();
}

class _LocalSettingsDialogState extends ConsumerState<LocalSettingsDialog> {
  final _sourcesController = TextEditingController();
  final _instancesController = TextEditingController();
  final _runtimeController = TextEditingController();
  final _cacheController = TextEditingController();
  final _proxyUrlController = TextEditingController();
  final _bypassController = TextEditingController();

  bool _loading = true;
  bool _saving = false;
  String? _error;
  String? _defaultRoot;
  ProxyMode _proxyMode = ProxyMode.system;
  String _downloadSourceId = NetworkSettings.directSourceId;
  List<ProxyStation> _stations = builtinProxyStations;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _sourcesController.dispose();
    _instancesController.dispose();
    _runtimeController.dispose();
    _cacheController.dispose();
    _proxyUrlController.dispose();
    _bypassController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final store = ref.read(settingsStoreProvider);
    final localStorage = await store.loadLocalStorageSettings();
    final network = await store.loadNetworkSettings();
    String? defaultRoot;
    try {
      defaultRoot = (await AppPaths.defaultLocalRootDirectory()).path;
    } catch (_) {
      defaultRoot = null;
    }
    if (!mounted) return;
    setState(() {
      _loading = false;
      _defaultRoot = defaultRoot;
      _sourcesController.text = localStorage.sourcesDir ?? '';
      _instancesController.text = localStorage.instancesDir ?? '';
      _runtimeController.text = localStorage.runtimeDir ?? '';
      _cacheController.text = localStorage.cacheDir ?? '';
      _proxyUrlController.text = network.proxyUrl;
      _bypassController.text = network.proxyBypass;
      _proxyMode = network.proxyMode;
      _downloadSourceId = network.downloadSourceId;
      _stations = network.proxyStations;
    });
  }

  String _hint(String subdirectory) {
    final root = _defaultRoot;
    if (root == null) return '';
    return LocalSettingsDialogPathHint.hint(root, subdirectory);
  }

  Future<void> _save() async {
    final l10n = AppLocalizations.of(context);
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final store = ref.read(settingsStoreProvider);
      await store.saveLocalStorageSettings(
        LocalStorageSettings(
          sourcesDir: _sourcesController.text.trim(),
          instancesDir: _instancesController.text.trim(),
          runtimeDir: _runtimeController.text.trim(),
          cacheDir: _cacheController.text.trim(),
        ),
      );
      await store.saveNetworkSettings(
        NetworkSettings(
          proxyMode: _proxyMode,
          proxyUrl: _proxyUrlController.text.trim(),
          proxyBypass: _bypassController.text.trim(),
          downloadSourceId: _downloadSourceId,
          proxyStations: _stations,
        ),
      );
      ref.invalidate(localStorageSettingsProvider);
      ref.invalidate(networkSettingsProvider);
      if (mounted) Navigator.of(context).pop(true);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = l10n.saveFailed('$error');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text(l10n.localSettingsTitle),
      content: SizedBox(
        width: 520,
        child: _loading
            ? const SizedBox(
                height: 120,
                child: Center(child: CircularProgressIndicator()),
              )
            : SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      l10n.localPathsSection,
                      style: theme.textTheme.titleSmall,
                    ),
                    const SizedBox(height: 8),
                    _pathField(
                      controller: _sourcesController,
                      label: l10n.localSourcesDirLabel,
                      hint: _hint('sources'),
                    ),
                    const SizedBox(height: 10),
                    _pathField(
                      controller: _instancesController,
                      label: l10n.localInstancesDirLabel,
                      hint: _hint('instances'),
                    ),
                    const SizedBox(height: 10),
                    _pathField(
                      controller: _runtimeController,
                      label: l10n.localRuntimeDirLabel,
                      hint: _hint('runtimes'),
                    ),
                    const SizedBox(height: 10),
                    _pathField(
                      controller: _cacheController,
                      label: l10n.localCacheDirLabel,
                      hint: _hint('cache'),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      l10n.networkSection,
                      style: theme.textTheme.titleSmall,
                    ),
                    const SizedBox(height: 8),
                    DropdownButtonFormField<ProxyMode>(
                      initialValue: _proxyMode,
                      decoration: InputDecoration(
                        labelText: l10n.proxyModeLabel,
                      ),
                      items: [
                        DropdownMenuItem(
                          value: ProxyMode.system,
                          child: Text(l10n.proxyFollowSystem),
                        ),
                        DropdownMenuItem(
                          value: ProxyMode.direct,
                          child: Text(l10n.proxyDirect),
                        ),
                        DropdownMenuItem(
                          value: ProxyMode.manual,
                          child: Text(l10n.proxyManual),
                        ),
                      ],
                      onChanged: _saving
                          ? null
                          : (value) {
                              if (value != null) {
                                setState(() => _proxyMode = value);
                              }
                            },
                    ),
                    if (_proxyMode == ProxyMode.manual) ...[
                      const SizedBox(height: 10),
                      TextField(
                        controller: _proxyUrlController,
                        decoration: InputDecoration(
                          labelText: l10n.proxyUrlLabel,
                          hintText: 'http://127.0.0.1:7890',
                        ),
                      ),
                    ],
                    const SizedBox(height: 10),
                    TextField(
                      controller: _bypassController,
                      decoration: InputDecoration(
                        labelText: l10n.proxyBypassLabel,
                      ),
                    ),
                    const SizedBox(height: 10),
                    DropdownButtonFormField<String>(
                      initialValue:
                          _stations.any((s) => s.id == _downloadSourceId) ||
                              _downloadSourceId ==
                                  NetworkSettings.directSourceId
                          ? _downloadSourceId
                          : NetworkSettings.directSourceId,
                      decoration: InputDecoration(
                        labelText: l10n.downloadSourceLabel,
                      ),
                      items: [
                        DropdownMenuItem(
                          value: NetworkSettings.directSourceId,
                          child: Text(l10n.downloadDirectLabel),
                        ),
                        for (final station in _stations)
                          DropdownMenuItem(
                            value: station.id,
                            child: Text(station.name),
                          ),
                      ],
                      onChanged: _saving
                          ? null
                          : (value) {
                              if (value != null) {
                                setState(() => _downloadSourceId = value);
                              }
                            },
                    ),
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
          onPressed: _saving ? null : () => Navigator.of(context).pop(false),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: _loading || _saving ? null : _save,
          child: _saving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(l10n.save),
        ),
      ],
    );
  }

  Widget _pathField({
    required TextEditingController controller,
    required String label,
    required String hint,
  }) {
    final l10n = AppLocalizations.of(context);
    return TextField(
      controller: controller,
      decoration: InputDecoration(
        labelText: label,
        helperText: hint.isEmpty ? null : l10n.localDefaultPathHint(hint),
        hintText: l10n.localLeaveEmptyForDefault,
      ),
    );
  }
}

class LocalSettingsDialogPathHint {
  static String hint(String root, String subdirectory) =>
      p.join(root, subdirectory);
}
